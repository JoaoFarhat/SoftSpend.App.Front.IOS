# Sync do iOS em partes (revisão de 11/12)

Data: 14/12/2026. Só o app iOS; servidor e Android não mudam.

## 1. Por quê

`Services/SyncManager.swift` tinha 1532 linhas: fila de pedidos, espera crescente,
classificação de erro, recuperação de `backendId`, deleções, envio de comprovante e
limpeza no mesmo arquivo. E a fila era `isSyncing` + `pedidoPendente`: o `userId` era
lido antes do envio e a troca de conta só era vista depois. Um logout no meio deixava
a contagem (`contarPendentes`) da conta que saiu ser publicada, e um sync de outra
conta podia entrar no actor durante o `await` do anterior (as travas "deste sync" eram
do actor, não da execução).

## 2. Fronteira (a mesma do Android)

| iOS | Android | O que faz |
|---|---|---|
| `Services/SyncManager.swift` | `SyncManager.kt` | fila de pedidos, sessão, `pendentesRestantes` |
| `Services/Sync/SyncActor.swift` | `SyncEngine.kt` | o motor: etapas, chamadas à API, gravações |
| `Services/Sync/PoliticaDeReenvio.swift` | `PoliticaDeReenvio.kt` | classificar erro, espera, estado do item, conta do freio "servidor fora" |
| `Services/Sync/EnvioDeComprovante.swift` | `EnvioDeComprovante.kt` | ordem dos ramos da nota e como a resposta é gravada |
| `Services/Sync/SessaoDeSync.swift` | — | token de sessão (`userId` + época) |
| `Services/Sync/FotosDoEnvio.swift` | — | fotos do T2 (mudança durante o envio) |
| `Services/Sync/LimpezaDeDadosMortos.swift` | — | apagados há mais de 7 dias |

O motor só decide qual desfecho vale em cada etapa (404 da API descarta a viagem
no PUT dela, os dias no POST em lote e o gasto no POST dele; no PUT do gasto vira
falha comum com `erroGastoNaoEncontrado`; no DELETE conta
como feito; 403 sem assinatura só no POST da viagem) e chama
`PoliticaDeReenvio.aplicar`. Nenhuma regra de espera ou de contagem de tentativa
fica no motor. O marcador do PUT não é falha final: como o 404 pode ser só do dia
de destino, a leitura completa da viagem confirma se o gasto sumiu do servidor.

## 3. Tabela de casos da política

Testes: `SoftSpendTests/PoliticaDeReenvioTests.swift`. O Android precisa ter a mesma
tabela (`PoliticaDeReenvioTest.kt`); diferença entre as duas é defeito de um dos lados.

### 3.1 Classificar o erro

| Erro | Classe | Para o sync inteiro |
|---|---|---|
| token trancado (`chaveIndisponivel`) | `tokenTrancado` | sim |
| 429 (com ou sem `request_id`) | `limitePorMinuto` | sim |
| 429 `daily_ai_limit` | `falha` | não |
| 403 `subscription_required` | `assinaturaNecessaria` | não |
| 403 outro com `request_id` ("Só quem criou a viagem pode fazer isso") | `semPermissao` | não |
| 403 outro sem `request_id` (proxy) | `falha` | não |
| 404 com `request_id` | `naoEncontrado` | não |
| 404 sem `request_id` (rota inexistente) | `falha` | não |
| 500 | `falha` | não |
| sem rede | `falha` | não |

500 e erro de transporte não param o sync por si só: a política também conta a sequência
da rodada. Três falhas seguidas dessas, em itens diferentes, ligam o freio "servidor fora"
do motor (`docs/tratamento-erros-rede.md` §4); sucesso zera, `4xx` não conta nem zera e o
lote de dias inteiro conta 1.

O texto da `falha` vem de `textoDaFalha`, nunca do texto cru do sistema: erro de
transporte (`URLError`) vira "Sem conexão com o servidor. O app tenta de novo sozinho.";
`APIError` com frase não vazia mantém a própria frase; qualquer outro erro vira
"Não foi possível enviar. O app tenta de novo sozinho.". As duas frases são constantes,
letra por letra iguais às do Android, e não podem coincidir com os marcadores fixos
(`erroApagadoEmOutroAparelho`, `erroGastoNaoEncontrado`,
`erroAssinaturaNecessaria`, `erroNotaNaoAbre`). O tipo,
o domínio e o código do erro original vão só ao log.

### 3.2 Estado do item

Item de partida: `tentativas` 2, `.failed`, `syncError` "antigo".

| Desfecho | Status | Tentativas | `syncError` | Próxima tentativa | Conta tentativa |
|---|---|---|---|---|---|
| sucesso | `synced` | 0 | nenhum | nenhuma | não |
| mudou durante o envio | `pending` | 0 | nenhum | nenhuma | não |
| falha | `failed` | 3 | a mensagem | relógio + 480 s | sim |
| aguardando limite (429, token trancado) | `pending` | 2 | nenhum | início do sync + 60 s | não |
| aguardando desbloqueio (nota trancada) | `pending` | 2 | nenhum | início do sync + 60 s | não |
| aguardando assinatura | `pending` | 2 | `erroAssinaturaNecessaria` | nenhuma | não |
| desfeito (viagem compartilhada, só o dono pode) | `synced` | 2 | nenhum | nenhuma | não |

`semPermissao` (iOS, 22/12/2026; o Android ainda não tem a linha): o motor desfaz a
alteração (relê a viagem, tira o dia novo, devolve o dia ou a viagem apagados) e aplica
`desfeito`. No `POST` de viagem nova não há convidado, e o 403 segue como `falha`.

### 3.3 Espera crescente

60 s × 2^tentativas, até 1 h: 0 → 60, 1 → 120, 2 → 240, 3 → 480, 5 → 1920, 6 ou mais → 3600.
`forcar` ignora qualquer espera.

## 4. Sessão e fila

- `SessaoDeSync` = `userId` + época de um `ControleDeSessao` (thread-safe, síncrono).
  O `SyncManager` abre a sessão no início de cada pedido.
- O motor confere a sessão antes de cada chamada à API, depois de cada `await` dela e em
  **toda gravação** (`salvar` roda com a trava da sessão presa: um logout no meio espera a
  gravação; um que chegou antes a impede).
- `AuthService.logout` chama `SyncManager.encerrarSessao()` primeiro: muda a época,
  cancela a tarefa, apaga os pedidos guardados e zera a faixa de pendentes. A exclusão de
  conta encerra antes de apagar os dados locais.
- Outra conta sem logout (`abrir` com outro `userId`) também muda a época.
- Pedido com a tarefa da mesma sessão rodando vira uma volta a mais dela (T9). Sessão
  nova cancela a tarefa antiga e só começa depois que ela termina.
- O motor também tem fila própria (`entrarNaFila`): dois `sync` chamados direto nunca
  rodam juntos. A entrada é uma só, `sync(agora:sessao:forcar:)`; quem chama o motor
  direto num teste abre a sessão com `ControleDeSessao().abrir(userId:)`.
- Sem conexão, a contagem só é publicada se a sessão ainda vale depois do `await`.

Testes: `SoftSpendTests/SessaoDoSyncTests.swift` (logout no meio não grava nada no
usuário seguinte; mesma conta de volta; pedidos seguidos; dois syncs no motor; época;
ordem do logout) e `SoftSpendTests/EnvioDeComprovanteTests.swift` (ordem dos ramos).
