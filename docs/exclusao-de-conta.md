# Exclusão de conta sem deixar dado no aparelho (iOS)

Revisão de 11/12/2026 ("dados que se perdem"). O Android segue o mesmo desenho
(`JoaoFarhat/SoftSpend.App.Android`, `AuthService.kt`).

## Problema

- Depois do `DELETE /auth/conta` dar certo, uma falha em `apagarDadosLocais`
  (banco ocupado pelo envio, arquivo da fila travado) só ia para o log e o app
  deslogava. A conta sumia do servidor e as notas e fotos ficavam no aparelho,
  sem ninguém para apagar — o que as lojas não aceitam.
- Se o DELETE era aplicado mas a resposta se perdia, o app seguia logado; o
  próximo pedido dava 401, o refresh era recusado e o logout que vinha dele
  não apagava nada.

## Desenho

Marcador por `userId` em `LimpezasDeContaPendentes` (`UserDefaults`, chave
`limpezas_de_conta_pendentes`), com dois estados:

| Estado | Quando entra | Quando sai |
|---|---|---|
| `aguardandoServidor` | antes do DELETE (se não grava, o DELETE não sai) | vira `confirmada` (abaixo); **sai sem apagar** no 4xx do DELETE (exceto 404/408), no login da mesma conta, num refresh aceito que começou depois do fim do DELETE, ou em qualquer logout comum |
| `confirmada` | DELETE com 2xx; ou `logoutPorSessaoRecusada` da conta (o servidor recusou o refresh com 401/403) com o marcador `aguardandoServidor` | quando a limpeza termina sem erro |

- Só duas coisas provam que a conta sumiu: o 2xx do DELETE e a recusa do
  refresh pelo servidor (`refreshRecusadoPeloServidor`: `serverError` 401 ou
  403). O `NetworkManager.shared` manda essa recusa para o
  `aoRecusarSessao` (`AuthService.logoutPorSessaoRecusada`); refresh que
  falha por rede, 5xx ou outro 4xx vai para o `aoDeslogar` de sempre
  (`logout(revogandoNoServidor: false)`).
- Logout comum ("Sair da conta" no Perfil, no Início e na cortina do
  bloqueio; refresh esgotado por rede; login ilegível) tira o marcador
  `aguardandoServidor` **sem apagar** — revisão de 14/12: confirmar ali
  apagava o que ainda não tinha subido de uma conta viva.
- Refresh aceito (`aoRenovarSessao` → `AuthService.sessaoRenovada`) prova
  que a conta existe: os refresh tokens saem do banco com ela. Só conta se a
  renovação começou depois do fim da última tentativa de DELETE (nunca com o
  DELETE em voo — o servidor pode ter renovado e só depois apagado). Um 2xx
  comum não serve de prova: o access token é um JWT que o servidor pode
  aceitar sem olhar se a conta ainda existe.
- `AuthService.retomarLimpezasPendentes()` apaga as contas `confirmada`, uma a
  uma, e só tira o marcador da que terminou. Roda em todo `logout` e sempre que
  a cena fica `.active` (`SoftexVamoApp`). Nunca apaga a conta logada agora.
- `ApagarDadosLocais.apagar` é idempotente e **lança** em qualquer falha:
  `fetch`/`save` do SwiftData, sobra do usuário no banco depois do `save`
  (`conferirQueNadaSobrou`), fila/cartões do Apple Pay que não leem ou não
  gravam (`removerTodos` agora lança), relatório exportado (`relatorio_*` na
  pasta temporária) que não sai.
- Cópias de quarentena (decisão de 14/12/2026): a limpeza também apaga as
  pastas `softspend-backup-*` do banco (em `Application Support`) e os
  `*.corrompido-*` da fila e dos cartões. Elas misturam todas as contas do
  aparelho e saem inteiras: o app nunca as lê, o que as outras contas
  sincronizaram continua no servidor e a exigência das lojas pesa mais que
  um backup manual. É a única exceção ao "a quarentena nunca apaga" e só
  vale com a exclusão `confirmada`. Cópia que não sai faz a limpeza falhar
  (o marcador fica). O banco ativo e as listas ativas não são tocados.
- Banco aberto só em memória (sem espaço no iPhone): a limpeza lança
  `bancoSoEmMemoria` — apagar ali não tiraria nada do arquivo.
- Tokens: o logout apaga o Keychain e o par pendente em memória, como antes.

## Erros do DELETE

- 2xx: confirma, desloga, apaga.
- `APIError.authentication` (a sessão acabou no meio): o `NetworkManager` já
  pediu o logout. Se o servidor recusou o refresh, é o
  `logoutPorSessaoRecusada`, que confirma e apaga (a segunda tentativa
  depois de uma resposta perdida); se foi rede, o logout comum tira o
  marcador. Sem alerta de erro.
- 4xx com resposta (exceto 404 e 408): o servidor não apagou; o marcador sai.
- Rede (`URLError`), 5xx, 404, 408, cofre trancado: não se sabe; o marcador
  fica `aguardandoServidor` e a tela diz "Não deu para confirmar a exclusão da
  conta…".

## Limites conhecidos

- O servidor não diz "conta não existe" no `/auth/refresh` (os refresh tokens
  saem em cascata com a conta e o refresh volta 401 comum). O app usa o
  marcador como prova: refresh recusado pelo servidor **com** exclusão
  pendente = conta excluída. Sem exclusão pendente, nada muda.
- Se a pessoa sai da conta (ou a sessão cai por rede) depois de um DELETE
  sem resposta que **foi** aplicado, o marcador sai e os dados ficam no
  aparelho — o app não tem como provar a exclusão. Para fechar esse caso o
  servidor precisaria dizer "conta não existe" numa rota sem login (PR do
  servidor primeiro).
- Um logout comum com o DELETE ainda em voo tira o marcador; se a resposta
  do DELETE depois se perde, o caso acima se repete. Se o DELETE responde
  2xx, o marcador volta como `confirmada` e a limpeza roda.
- Apagar as cópias de quarentena leva junto a parte das outras contas do
  aparelho; só se perde o que elas nunca tinham sincronizado e já tinha ido
  para a quarentena (o app não recuperava isso de qualquer jeito).

## Testes

`SoftSpendTests/ExclusaoDeContaPendenteTests.swift` e
`SoftSpendTests/ApagarDadosLocaisTests.swift`.
