# Tratamento de erros de rede e retransmissão da fila (sync offline)

Data: 12/12/2026. Vale para o app iOS (este repositório) e para o app Android
(`SoftSpend.App.Android`, mesma tarefa): o Android deve se comportar igual, para o mesmo
usuário ter o mesmo resultado nos dois aparelhos.

**Como foi feito:** leitura de código (`SyncManager.swift`: `SyncActor`, `marcarFalha`,
`calcularBackoff`, `deveEsperarSemFalhar`, `isNotFoundError`; `NetworkManager.swift`:
`execute`, `deveRenovarToken`; `APIError.swift`) e dos docs `assinatura.md`,
`keychain-login.md` e `revisao-sync-offline-ios.md`. Nada foi executado. Cada regra diz se é
**HOJE** (já está no iOS) ou **PROPOSTA** (ainda não existe; vira tarefa).

## 1. Princípios

1. **O banco local manda.** Toda escrita vai primeiro para o banco do aparelho; a rede só
   descarrega a fila. Erro de rede nunca apaga nem desfaz o que o usuário fez.
2. **Reenviar nunca duplica.** Todo item tem um `client_id` gerado no aparelho; o servidor
   devolve o item existente quando o `POST` repete (é isso que torna seguro reenviar depois de
   uma resposta perdida). O `PUT`/`DELETE` são idempotentes por natureza.
3. **Só falha de verdade conta tentativa.** Esperar (sem internet, limite por minuto, iPhone
   trancado, assinatura pendente) deixa o item `pending`, sem somar tentativa e sem mensagem de
   erro na tela.
4. **Erro que repetir não resolve não deve ser repetido para sempre.** Ver §5 (P4: o gasto
   recusado pelo conteúdo para na 3ª falha).
5. **Nunca mexer na sessão por erro que não é de sessão.** Só `401` renova token ou desloga.

## 2. A fila

- Cada item (viagem, dia, gasto, nota) tem `syncStatus` (`pending`, `syncing`, `synced`,
  `failed`), `syncError`, `tentativas` e `proximaTentativaEm`.
- Ordem de envio e dependência: viagem → dias (em lote por viagem, máx. 60) → gastos → notas
  → exclusões. Item cujo pai ainda não tem `backendId` espera (`continue`), sem tentativa.
- Uma rodada (`sync`) faz até **5 passadas**; cada passada destrava a etapa seguinte da
  cascata. Item alterado pelo usuário durante o envio fica `pending` e entra na próxima
  passada, sem backoff.
- `proximaTentativaEm` guarda a espera final calculada no momento da falha, já com o sorteio
  da §3. `deveTentar` só compara esse instante com `agora` — não sorteia de novo. É isso que
  espalha as retomadas dos aparelhos depois de uma queda do servidor.
- Gatilhos de uma rodada (HOJE no iOS), todos com `forcar: true`: **depois de cada alteração
  local** (criar, editar ou apagar viagem, gasto ou nota: `CiclosViewModel.pedirEnvio`), abrir o
  app (`SyncManager.configure`), internet voltando (`SyncManager` observa o `NetworkMonitor`), puxar
  a lista para atualizar, gasto do atalho do Apple Pay ou da fila "sem viagem", antes de exportar ou
  importar fatura e fim de compra de assinatura. `forcar: true` ignora `proximaTentativaEm` (então
  qualquer edição retenta na hora os itens em backoff), mas **não** ignora o freio do 429, o do
  token trancado nem o do servidor fora na mesma rodada.
- **Sem internet** (`NetworkMonitor`): a rodada não chama a API; só publica quantos itens
  estão aguardando ("N alterações aguardando envio"). Não é falha e não gasta tentativa.

## 3. Backoff exponencial com sorteio (HOJE)

Só para **falha real** (`marcarFalha`):

```
tentativas += 1
base = 60 s × 2^tentativas
espera = min(base × (1 + s), 3600 s)      // s sorteado entre 0 e 0,2 a cada falha
proximaTentativaEm = agora + espera
```

| Falha nº | 1 | 2 | 3 | 4 | 5 | 6 em diante |
|---|---|---|---|---|---|---|
| Espera | 120–144 s | 240–288 s | 480–576 s | 960–1152 s | 1920–2304 s | 3600 s |

Observações:

- "Base 60 s" é a unidade, mas a **primeira** base já é 120 s (o expoente é aplicado depois
  de somar a tentativa). O Android deve reproduzir a tabela, não só a fórmula.
- O sorteio é feito **uma vez por falha**, no momento em que ela é marcada, e vale só para
  aquele item. O teto de 3600 s é aplicado depois do acréscimo; como a base da 6ª falha já é
  3840 s, da 6ª em diante a espera é sempre 3600 s.
- `deveTentar` só libera o item quando `proximaTentativaEm <= agora`.
- Sucesso zera `tentativas` e `proximaTentativaEm`. Mudança durante o envio também zera.
- O backoff é **por item**: um gasto falhando não segura os outros.

**Esperas fixas, sem backoff nem sorteio (HOJE):**

| Situação | Item fica | Tentativa | Espera |
|---|---|---|---|
| `429` do limite por minuto | `pending`, `syncError = nil` | não soma | 60 s e a rodada inteira para |
| Token trancado (iPhone bloqueado, `chaveIndisponivel`) | `pending`, `syncError = nil` | não soma | 60 s e a rodada para |
| Chave das notas indisponível (iPhone trancado) | `pending` | não soma | 60 s (só a nota) |
| `403 subscription_required` na viagem nova | `pending`, `syncError` = "Assinatura necessária…" | não soma | sem relógio: sobe na compra (`forcar`) |
| Sem internet | como estava | não soma | até a rede voltar |

**Freio por rodada quando o servidor/rede está fora (HOJE, P3 feita):** três falhas
seguidas de transporte (`URLError`, inclusive timeout) ou `5xx`, na mesma rodada e em itens
diferentes, param a rodada como o 429. Sucesso de qualquer item zera a sequência; outro erro
(`4xx`, inclusive 404, 403 e 422) não conta nem zera; um lote de dias que falha inteiro conta 1.
Os itens que falharam ficam com o backoff normal; os ainda não tentados ficam como estavam, sem
`tentativas` nem `proximaTentativaEm` novos. Detalhes na §4.

**PROPOSTAS de ajuste do backoff (valem para iOS e Android):**

- **P2 — respeitar `Retry-After`:** se o `429`/`503` trouxer o cabeçalho, usar o maior entre ele
  e a espera da tabela (hoje o `429` é fixo em 60 s e o cabeçalho é ignorado). Depende de
  conferir se o slowapi/nginx do servidor manda o cabeçalho; sem ele, vale o fixo.

## 4. Códigos HTTP e erros de transporte — o que fazer

Legenda da ação: **Esperar** = `pending` sem tentativa; **Falha** = `marcarFalha` (backoff);
**Descartar** = apagar o item no aparelho; **Parar** = interromper a rodada.

| Resposta | O que significa | Ação | Estado |
|---|---|---|---|
| Sem rede / `URLError` offline | sem conexão | Esperar (rodada nem sai) | HOJE |
| Timeout (8 s comum, 90 s/300 s upload) | rede lenta ou servidor preso; **não se sabe se o servidor gravou** | Falha. Reenviar é seguro (`client_id`). Conta para o freio P3 | HOJE |
| `2xx` | ok | `marcarSucesso` (se o item não mudou durante o envio) | HOJE |
| `400` / `422` | o servidor recusou o conteúdo; repetir igual dá o mesmo erro | Gasto: falha nas 2 primeiras e **para** na 3ª (P4, §5). Viagem e dia: falha comum | HOJE |
| `401` | token vencido | Renovar uma vez e reenviar; se o refresh falha de vez, deslogar. Token de outra conta: `sessaoTrocada`, sem renovar nem deslogar | HOJE |
| `403 subscription_required` | sem assinatura | Esperar (viagem nova); sem logout; sem descarte | HOJE |
| Outro `403` | recusa de permissão | Falha | HOJE |
| `404` com `request_id` | pai ou item apagado em outro aparelho | **Descartar** (viagem no PUT; gasto/dia no POST); **falha** com `erroGastoNaoEncontrado` no PUT do gasto (pode ser só o dia de destino que sumiu; a leitura completa da viagem confirma); exclusão já feita no DELETE | HOJE |
| `404` sem `request_id` (`"-"`) | rota inexistente: servidor velho ou deploy quebrado, não prova que o item sumiu | Falha, nunca descartar | HOJE |
| `409` | conflito (ex.: `email_in_use` no cadastro) | Como o `422` (P4) | HOJE |
| `413` | arquivo grande demais (nota/foto) | Como o `422` (P4); vale também no envio da nota | HOJE |
| `415` | tipo de arquivo não aceito | Falha comum (fora da P4, como no Android) | HOJE |
| `429` limite por minuto | excesso de pedidos | Esperar 60 s e **Parar** a rodada | HOJE |
| `429 daily_ai_limit` | cota diária de IA (só libera amanhã) | Falha (não é de sync de fila; aparece na leitura por IA) | HOJE |
| `500` / `502` / `503` / `504` | servidor ou nginx com problema | Falha com backoff. Conta para o freio P3 | HOJE |
| Resposta ilegível / `unknown` | corpo inesperado | Falha | HOJE |
| Keychain/Keystore recusa leitura de token (`chaveIndisponivel`) | aparelho trancado | Esperar 60 s e Parar; **nunca** deslogar | HOJE |
| Login ilegível (`loginIlegivel`) | token corrompido, desbloqueio não resolve | Logout local, tela de entrada com mensagem | HOJE |

Regras que valem para todas as linhas:

- O **resultado** de uma chamada só vale se a conta continua a mesma (`mesmoUsuario()` antes e
  depois de cada chamada). Troca de conta no meio: ignora a resposta, não marca nada.
- A resposta que chega com o item já alterado pelo usuário grava o que o servidor devolveu
  (ids, URLs), mas **não** marca `synced`.
- Mensagem ao usuário: `syncError` guarda o texto; a tela mostra só para `failed`. Os estados
  de espera (limite, trancado, assinatura) têm texto próprio ou nenhum — nunca "Erro". Na
  falha comum o texto é pronto: `URLError` vira "Sem conexão com o servidor. O app tenta de
  novo sozinho."; `APIError` com frase não vazia mantém a própria frase; qualquer outro erro
  vira "Não foi possível enviar. O app tenta de novo sozinho.". O texto cru do sistema não
  aparece na tela: tipo, domínio e código vão só ao log.

**Freio de servidor/rede fora (P3, HOJE):** a rodada conta falhas seguidas de transporte
(`URLError`, inclusive timeout) ou `5xx`. A sequência é de itens diferentes — repetir o mesmo
item na mesma sequência não soma de novo — e vale atravessar etapas (viagem, dias, gastos,
notas e exclusões). Sucesso de qualquer pedido zera; `4xx` e erros locais não contam nem zera.
Um `POST /dias/lote` que falha inteiro conta **1**, por mais dias que leve. Na 3ª seguida, a
rodada para como no 429 e o log é apenas "servidor fora (3 falhas seguidas)", sem conteúdo do
item. Os três itens que falharam seguem o backoff normal; os não alcançados não recebem
`tentativas` nem `proximaTentativaEm`. Não é uma espera fixa de 60 s: o próximo gatilho decide
de novo conforme o backoff de cada item (ou `forcar`).

## 5. Erro de conteúdo: o gasto para e pede ajuda (P4, HOJE)

Decidido em 24/12, igual nos dois apps (desenho no §6 do `docs/tratamento-erros-rede.md` do
Android). Antes, **todo** erro que não era 401, 404 de descarte, 429 por minuto ou 403 de
assinatura caía em `marcarFalha` e era retentado para sempre, de hora em hora, sem aviso.

- **Quem para:** só o **gasto** (POST e PUT do gasto e o envio da nota dele). Viagem e dia
  seguem a falha comum.
- **Quando:** `APIError.serverError` com `400`, `409`, `413` ou `422`
  (`PoliticaDeReenvio.ehErroDeConteudo`). Na falha que leva `tentativas` a **3** o gasto fica
  `failed`, `proximaTentativaEm = nil` e `syncError = PoliticaDeReenvio.erroParouDeEnviar`
  ("Não foi possível enviar este gasto"). As falhas 1 e 2 são backoff comum. Rede, `5xx`, `403`,
  `404` (com ou sem `request_id`), `429` e `daily_ai_limit` **nunca** param. Gasto que já tinha
  3 ou mais falhas antes da versão para no próximo erro de conteúdo (aceito).
- **Mudança durante o envio:** recusa de conteúdo com o gasto mexido no meio foi da versão
  antiga — vira "mudou durante o envio" (`pending`, `tentativas = 0`) e a versão nova sobe na
  passada seguinte.
- **Sem migração:** o marcador é o `syncError` (`Syncavel.parouDeEnviar` = `failed` com esse
  texto). Como "sem prazo" quer dizer "tentar já", o `PoliticaDeReenvio.deveTentar` devolve
  `false` para o parado **inclusive com `forcar`**: ele fica fora de `syncGastos`,
  `syncComprovantes` e `syncDeletions` (abrir o app, rede voltar e compra não o reativam).
- **Saídas:** "Tentar de novo" (`CiclosViewModel.tentarDeNovoGasto`): `pending`, sem erro,
  `tentativas = 0`, sem prazo, e pede `sync(forcar: true)`. Editar o gasto, mexer na nota ou
  apagar (`deleteGasto`, com a confirmação de sempre) zeram do mesmo jeito
  (`PoliticaDeReenvio.recomecar`). Apagado sem `backendId` sai sem requisição; com `backendId`,
  o DELETE sobe.
- **Tela:** `EstadoEnvio.parouDeEnviar` (triângulo, rótulo "Não foi possível enviar este
  gasto", sem detalhe) na linha "Envio" do `DetalheGastoView`, com `BotoesGastoParado`
  ("Tentar de novo" e "Apagar"; com letra de acessibilidade um embaixo do outro, texto
  quebrando em linhas). A lista usa o mesmo triângulo (`IconeEstadoEnvio`).
- O gasto parado continua na contagem "N alterações aguardando envio" (não há aviso próprio).
- Erros **transitórios** (timeout, rede, `5xx`): sem teto de tentativas, mantém a espera de 1 h.

## 6. Como o Android deve implementar

(O Android usa Room; a fase 3 está em `docs/sync-android.md` do repositório dele.)

- Os campos da fila são os mesmos (`syncStatus`, `syncError`, `tentativas`,
  `proximaTentativaEm`, `clientId`) e a regra de backoff é **a tabela da §3, com o mesmo
  sorteio por falha**, calculada no código do app, **não** pelo backoff do WorkManager (o do
  WorkManager é por trabalho, não por item, e não conhece esperas sem tentativa). O `s` é
  sorteado uma única vez ao marcar a falha, o teto de 3600 s é aplicado depois do acréscimo e
  o resultado é gravado em `proximaTentativaEm`; o `deveTentar` não sorteia de novo. Usar o
  WorkManager só como gatilho (rede disponível, periódico, app aberto) que chama uma `sync()`
  única e serializada (um só trabalho em andamento por vez).
- Os mesmos 5 estados de espera da §3 existem no Android: sem rede (`ConnectivityManager`),
  429 por minuto, aparelho sem credencial legível (Keystore com o aparelho trancado), nota sem
  chave, assinatura necessária. Nenhum soma tentativa.
- O cliente HTTP deve devolver o **status** e o `request_id` ao `SyncActor` equivalente (para
  `404` com `request_id` ≠ `404` sem), o texto do código do corpo (`subscription_required`,
  `daily_ai_limit`, `total_da_viagem_acima_do_limite`) e o `Retry-After`, se vier. Timeouts
  iguais aos do iOS: 8 s para JSON comum, 90 s por pedido e 300 s no total para upload.
- `401`: renovar uma vez, com trava para só uma renovação em voo; comparar o token enviado com
  o atual antes de renovar (troca de conta). Detalhe no AGENTS.md do iOS, seção "Troca de conta".
- O freio P3 é igual ao do iOS e mora na política de reenvio: por rodada, contar só falhas de
  transporte (inclusive timeout) e `5xx`; contar uma vez por item; sucesso zera; `4xx` não conta
  nem zera; lote de dias inteiro conta 1; na 3ª seguida parar a rodada sem marcar os itens não
  tentados. Os que falharam recebem o backoff normal da tabela.

## 7. Casos de teste (iguais nos dois apps)

Com um servidor falso que devolve o status configurado e uma hora controlada:

1. Falha 1 a 7 seguidas: com sorteio 0, `proximaTentativaEm` = +120, +240, +480, +960,
   +1920, +3600, +3600 s; com sorteio 0,2, +144, +288, +576, +1152, +2304, +3600, +3600 s.
   Com o sorteio real, cada falha fica dentro da faixa da tabela da §3.
2. Sucesso depois de falhas zera `tentativas` e `proximaTentativaEm`.
3. Item com `proximaTentativaEm` no futuro não é enviado; com `forcar` é.
4. `429` por minuto: item `pending`, `tentativas` igual, `syncError` nulo, +60 s, e nenhum
   outro pedido na mesma rodada, nem com `forcar`.
5. `429 daily_ai_limit`: segue como falha.
6. `404` com `request_id`: gasto/dia criados por POST descartados sem pedido extra; PUT de
   gasto falha com backoff e `erroGastoNaoEncontrado`, sem descarte na hora; ausente da
   leitura completa da viagem, sai do aparelho com o valor descontado do total. `404` sem
   `request_id`: falha, item preservado.
7. `403 subscription_required` na viagem nova: `pending`, sem tentativa, sem logout; dias e
   gastos esperam; `forcar` depois da compra sobe tudo.
8. `5xx` e timeout: falha com backoff; reenviar o `POST` com o mesmo `client_id` não duplica.
9. Resposta de `POST` perdida (timeout depois de o servidor gravar): a rodada seguinte não
   cria segundo item.
10. Editar um item já em backoff: a edição não zera `tentativas` nem `proximaTentativaEm` por
    si só, mas como dispara `sync(forcar: true)` o item é tentado na hora; sem `forcar`, a espera
    continua valendo; sucesso zera os dois.
11. Sem internet: nenhuma chamada, contador de pendentes publicado.
12. `401`: renova uma vez e reenvia; refresh recusado desloga; token de outra conta não renova
    nem desloga.
13. Troca de conta durante o envio: resposta ignorada, item intacto.
14. Item editado durante o envio: grava ids do servidor, fica `pending` sem backoff, sobe na
    passada seguinte.
15. P3: três falhas de transporte/`5xx` seguidas em itens diferentes param a rodada e o quarto
    item não é tentado nem marcado; falha → sucesso → falha → falha não para; três `422` seguidos
    não param; um lote de dias inteiro conta 1.
16. Texto do `syncError`: timeout vira "Sem conexão com o servidor. O app tenta de novo
    sozinho."; `APIError` com frase mantém a frase; erro de sistema/decodificação vira
    "Não foi possível enviar. O app tenta de novo sozinho." — nunca o texto cru em inglês.
17. P4 (casos 15 a 23 do §7 do Android, em `SoftSpendTests/GastoParadoSyncTests.swift`,
    `GastoParadoTelaTests.swift` e `PoliticaDeReenvioTests.swift`): `400`/`409`/`413`/`422`
    no POST, `422` no PUT e `413` na nota — falhas 1 e 2 com backoff, a 3ª para; `500`, `503`,
    rede, `403`, `404` sem `request_id` e `daily_ai_limit` dez vezes nunca param; parado não é
    tentado nem com `forcar` e os outros sobem; "Tentar de novo", editar e apagar (com e sem
    `backendId`); falha, falha, sucesso, falha, falha não para; troca de conta na 3ª falha não
    grava; os botões inteiros com a maior letra.

## 8. Decisões que não são só técnicas

- **P4** decidida em 24/12 (sim, nos dois apps) e feita no iOS (§5).
- **P2** é só técnica e barata; pode entrar nos dois apps na mesma rodada. **P3** já
  vale no iOS e o Android deve acompanhar (§6).
