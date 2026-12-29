# SoftSpend — app iOS

App iOS do SoftSpend em SwiftUI (`SoftexVamo/`, projeto Xcode `SoftSpend.xcodeproj`, scheme `SoftSpend`).

O servidor saiu deste repositório em 07/12/2026: está em `JoaoFarhat/SoftSpend.App.Backend` (FastAPI + MySQL, com o deploy na EC2), e o app Android em `JoaoFarhat/SoftSpend.App.Android`. Mudança que precisa do servidor: o PR do servidor entra primeiro, sem quebrar o app que já está na loja.

## Build e verificação

O Xcode não está no `xcode-select` ativo, use o caminho completo:

```bash
cd SoftexVamo
/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild   -project SoftSpend.xcodeproj -scheme SoftSpend   -destination 'generic/platform=iOS Simulator'   -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

## Arquitetura iOS — SwiftData e offline-first

O app usa **SwiftData** como banco local (`CicloSoftex`, `DiaSoftex`, `GastosDia`, `UserModel`).

- O `ModelContainer` é criado uma vez em `BancoLocal.container`
  (`Models/BancoLocal.swift`) — container único usado pelo app e pelo App
  Intent "Registrar gasto" — com o schema versionado (ver "Schema versionado e
  quarentena" abaixo) e registrado via `.modelContainer(_:)`. O erro cosmético
  `Failed to create file; code = 2` do Core Data na primeira execução é
  esperado — o recovery automático cria o diretório e abre o store com
  sucesso.
- O `ModelContext` é acessado pelas views via `@Environment(\.modelContext)` e
  repassado para os ViewModels.
- Toda ação de escrita (criar, editar, excluir) altera o SwiftData primeiro e
  sincroniza com o backend em segundo plano.
- Cada model tem `syncStatus` (`pending`, `syncing`, `synced`, `failed`),
  `syncError`, `tentativas` e `proximaTentativaEm` para backoff.
- Deduplicação é feita pelo `clientId`, gerado no app e enviado nas requisições.

### Schema versionado e quarentena do banco local

Spec completa: `docs/migracao-banco-local-ios.md`.

- `Models/SoftSpendSchema.swift` define `SoftSpendSchemaV1` (1.0.0),
  `SoftSpendSchemaV2` (2.0.0), `SoftSpendSchemaV3` (3.0.0),
  `SoftSpendSchemaV4` (4.0.0), `SoftSpendSchemaV5` (5.0.0),
  `SoftSpendSchemaV6` (6.0.0) e `SoftSpendMigrationPlan`
  (`schemas = [V1 … V6]`, stages `.lightweight` V1 → V2, V2 → V3, V3 → V4,
  V4 → V5 e V5 → V6), todos `nonisolated`. O `BancoLocal` abre com o V6.
- O V1 ao V5 estão **congelados** em 7 classes aninhadas cada
  (só propriedades armazenadas, nome de entidade curto, igual ao do banco).
  Não mexer nelas. O V2 tem a moeda (`CicloSoftex.moeda`,
  `GastosDia.moedaOriginal`/`valorOriginal`/`cotacao`); o V3 acrescenta
  `DiaSoftex.dataLocal` (`"yyyy-MM-dd"`, default `""`; ver "Dia da viagem"
  abaixo); o V4, a divisão da viagem (`CicloSoftex.participantesJSON` e
  `GastosDia.divisaoJSON`, texto opcional; ver "Divisão da viagem" abaixo);
  o V5, quem pagou o gasto (`GastosDia.pagoPor`, `String?`, e
  `GastosDia.pagoPorMexido`, `Bool` default `false`; ver "Quem pagou"
  abaixo). Logo depois de abrir, `BancoLocal.migrarDias` →
  `DiaSoftex.preencherDataLocal` preenche os dias antigos (idempotente, não
  mexe em `syncStatus`).
- O V6 aponta para as classes vivas e acrescenta a viagem compartilhada:
  `CicloSoftex.papel` (`String`, default `"dono"`),
  `CicloSoftex.membrosJSON` (`String?`) e `GastosDia.lancadoPor`
  (`String?`; ver "Viagem compartilhada" abaixo). **Qualquer mudança em um
  `@Model` exige, antes, congelar o V6** em cópias aninhadas e criar o V7
  (seção 5 da spec). Testes em `SoftSpendTests/MigracaoV2Tests.swift` a
  `MigracaoV6Tests.swift` (este compara o V5 congelado com as classes vivas).
- O store continua com o nome `"softspend"` e o arquivo `softspend_v1.sqlite`
  (renomear deixaria os dados atuais órfãos).
- Não existe mais fallback destrutivo. Se o container não abrir, o erro é logado
  completo (com `userInfo`) e `.sqlite`, `-wal` e `-shm` são **movidos** para
  `Application Support/softspend-backup-<yyyyMMdd-HHmmss>/`; depois um banco
  novo é criado. Nunca `removeItem` — a única exceção é a exclusão de conta
  confirmada, que apaga todas as `softspend-backup-*` (ver "Exclusão de
  conta" abaixo). Abertura normal não loga "backup" nem "quarentena".
- **Exclusão de conta apaga as quarentenas** (`ApagarDadosLocais.apagar`):
  além dos dados do `userId`, saem **todas** as pastas `softspend-backup-*`
  (`BancoLocal.apagarBackups`) e todas as `.corrompido-*` da fila e dos
  cartões (`QuarentenaArquivo.apagarTodas`, depois do `removerTodos`, que
  pode criar mais uma). Não dá para separar por usuário. Cada etapa roda
  mesmo se outra falhar; dentro de cada etapa de quarentena, uma cópia ou
  backup que não sai não impede os próximos — todas são tentadas e o primeiro
  erro delas é lançado ao terminar a etapa. Qualquer falha (inclusive
  leitura/gravação da fila ou dos cartões, e sobra no banco depois do `save`)
  vira `FalhaNaLimpeza` com as `etapas`; o marcador de limpeza pendente fica
  e a próxima abertura tenta de novo. Testes em
  `SoftSpendTests/ApagarDadosLocaisTests.swift`.
- **Exceção à quarentena — falta de espaço no iPhone**: se o erro for
  `NSCocoaErrorDomain` 640 (`NSFileWriteOutOfSpaceError`),
  `NSSQLiteErrorDomain` 13 (`SQLITE_FULL`) ou `NSPOSIXErrorDomain` 28
  (`ENOSPC`), também via `NSUnderlyingErrorKey` — ver
  `BancoLocal.acaoAposFalhaDeAbertura` — **nenhum arquivo é movido**. O app
  abre um `ModelContainer` só em memória (`BancoLocal.motivoSoEmMemoria ==
  .semEspaco`, `soEmMemoria`; nada é gravado) e uma faixa fixa no topo do
  `SoftexVamoApp.raiz` avisa "Sem espaço no iPhone; libere espaço e abra de
  novo" (`BancoLocal.avisoSemEspaco`). Reabrindo com espaço, o banco real
  volta com o que ainda não tinha subido. Testes em
  `SoftSpendTests/FaltaDeEspacoBancoTests.swift`.
- **Exceção à quarentena — erro passageiro** (spec §3.1): com o `.sqlite`
  existindo, `NSCocoaErrorDomain` 257/513 (sem permissão; o arquivo
  protegido antes do primeiro desbloqueio), `NSSQLiteErrorDomain` 5/6/23
  (banco ocupado) e `NSPOSIXErrorDomain` 1/13/35, também via
  `NSUnderlyingErrorKey`, dão `.emMemoriaPassageiro`: nada é movido, o banco
  abre só em memória (`motivoSoEmMemoria == .erroPassageiro`) e a faixa e
  as recusas dizem "Não foi possível abrir seus dados agora. Feche e abra o
  app de novo." (`BancoLocal.avisoErroPassageiro`). O contador
  `aberturasPassageirasSeguidas` (`UserDefaults`) soma a cada uma e sai na
  abertura boa; na 3ª seguida, quarentena. Sem o arquivo, quarentena como
  sempre. Fallback testável em `BancoLocal.abrirComFallback`; testes em
  `SoftSpendTests/ErroPassageiroBancoTests.swift`.
- Nos dois modos, a gravação é recusada em todas as entradas (com a frase
  do motivo, `MotivoSoEmMemoria`): o atalho do
  Apple Pay (`RegistrarGastoIntent.respostaSoEmMemoria`), o "Lançar" da fila
  de compras (`RegistroApplePay.lancar`, `ErroRegistro.semEspaco`) e as
  escritas manuais do `CiclosViewModel` (`createNewCiclo`, `editCiclo`,
  `createNewGasto`, `editGasto`, `anexarComprovante`; apagar gasto, viagem
  ou nota fica de fora — no pior caso o item reaparece, nada se perde).
  As manuais só recusam quando também não há internet — com
  internet o envio sobe o item e ele não se perde — e lançam
  `ErroSemEspaco(motivo:)` antes de mexer no `modelContext`; a tela mostra o
  `localizedDescription` sem fechar o formulário. O `soEmMemoria` (o
  motivo, `nil` no normal) entra pelo `init` do ViewModel, como o
  `estaConectado`. Testes em
  `SoftSpendTests/SemEspacoSemInternetTests.swift`.

### Isolamento de actor (Swift 6 / `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`)

O projeto usa `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, que faz todo tipo
não-anotado ser implicitamente `@MainActor`. Como a sincronização roda em um
`actor` próprio (`SyncActor`), os modelos e o protocolo `Syncavel` precisam ser
**explicitamente `nonisolated`** para serem acessíveis de dentro do `SyncActor`:

```swift
@Model
nonisolated final class CicloSoftex { ... }

nonisolated protocol Syncavel: AnyObject { ... }
nonisolated extension CicloSoftex: Syncavel {}
```

`ComprovanteCrypto` também é `nonisolated` porque é acessado de propriedades
`@Transient` do `GastosDia` (que é `nonisolated`).

`ArquivoDeLista` fica `nonisolated` mesmo quando todas as chamadas de hoje
nascem no MainActor: o estado já é protegido pela trava própria e a anotação
evita o `deinit` isolado da classe genérica, que quebra o compilador do Xcode
26.3 no build Release para iOS 17 (`EarlyPerfInliner`, bug do Swift).

`NetworkManager` e `APIConfig` são `Sendable` com membros `nonisolated` para
que as chamadas de rede feitas a partir do `SyncActor` (background) não façam
hop para o MainActor e bloqueiem a UI. Sem isso, todo `await
NetworkManager.shared.postCiclo(...)` executado pelo `SyncActor` era
serializado no MainActor, congelando a UI durante a sincronização.

**`NetworkManager` testável**: o `init(session:uploadSession:tokens:aoDeslogar:)`
recebe as duas `URLSession`, o `CofreDeTokens` (protocolo `nonisolated` +
`Sendable` que lê/grava/apaga access e refresh token; o padrão
`CofreDeTokensKeychain` delega para o `KeychainManager`) e a closure
`aoDeslogar` (padrão: `AuthService.shared.logout(revogandoNoServidor: false)`
num `Task` no MainActor). O `TokenRefresher` usa esse cofre e o próprio
`NetworkManager` (recebido no `refresh(atravesDe:)`, não no `init`, porque o
refresher nasce junto com o manager). `shared` segue com os padrões de sempre.
O `execute` está coberto em `SoftSpendTests/NetworkManagerExecuteTests.swift`:
`URLSession` de `URLProtocol` falso (`URLProtocolDeTeste`, estado estático —
suíte `.serialized`) + cofre em memória (`CofreEmMemoria`), incluindo o 404
sem `request_id` que vira `requestId "-"` (o que protege o descarte por 404,
ver T4 abaixo). O `DELETE /auth/conta` vai pela `uploadSession` (90 s), não
pelos 8 s comuns — o pedido sai com `timeoutInterval` 90.

### Componentes

- `CiclosViewModel` — operações de ciclo/dia/gasto com persistência local.
  As leituras das listas (`fetchCicloResumo`, `fetchDias`) passam pelo
  protocolo injetável `ListasAPI` (`Network/ListasAPI.swift`, `nonisolated`),
  recebido no `init(api:)` com padrão `NetworkManager.shared` — como o
  `SyncAPI` do `SyncActor`. Nos testes, `SoftSpendTests/FakeListasAPI.swift`
  devolve as páginas configuradas e grava o `antes_de` de cada chamada
  (o cursor da lista de viagens é testado em `ExclusaoNoServidorTests`).
  A conectividade também é injetável (`init(estaConectado:)`, padrão
  `{ NetworkMonitor.shared.isConnected }`), para os testes não caírem no
  ramo offline quando o CI roda sem rede. Os dias da viagem aberta são
  pedidos com `limit` 100 (`diasLimit`, teto do `GET /ciclos/{id}/dias`):
  viagem de até 100 dias sobe em uma leitura só, sem a janela em que um
  dia apagado em outro aparelho entre páginas era tirado daqui pela
  limpeza (T5). O upsert de cada página é em lote: um fetch de
  `DiaSoftex` e um de `GastosDia` por `backendId`/`clientId`, com o
  `IndiceDiasGastos` em memória fazendo o casamento e a deduplicação.
  `AtualizacaoDiasRapidaTests` cobre uma página de 100 dias/300 gastos
  com teto de 5 fetches na atualização inteira.
- `SyncManager` — sincronização sob demanda com backoff exponencial.

### Relacionamentos SwiftData

- `CicloSoftex.dias` → `@Relationship(deleteRule: .cascade, inverse: \DiaSoftex.ciclo)`
- `DiaSoftex.gastos` → `@Relationship(deleteRule: .cascade, inverse: \GastosDia.dia)`
- `GastosDia.diaId` é `@Transient` e deriva de `dia?.backendId` — **não é
  persistido**, eliminando a denormalização. O `syncGastos` resolve o `diaId`
  via relação `gasto.dia?.backendId`.
- Propriedades computadas (`syncStatus`, `comprovanteData`, `temComprovante`,
  `diaId`) são marcadas `@Transient` para não serem persistidas pelo SwiftData.

### Fluxo de sync

1. A operação atualiza o model local e marca `syncStatus = .pending`.
2. A UI reflete a mudança imediatamente.
3. Uma `Task` em background envia a requisição.
4. Em caso de sucesso, preenche `backendId`, `clientId` retornado e `syncStatus = .synced`.
5. Em caso de falha, `syncStatus = .failed`, mensagem em `syncError` e `proximaTentativaEm` calculado por backoff.
6. O `SyncManager` (chamado no `onAppear` do `MainView`) retenta itens pendentes/falhados que já podem ser sincronizados.

### SyncManager e SyncActor

Spec: `docs/sync-em-partes.md`. Mesma fronteira do Android:
`Services/SyncManager.swift` (fila e sessão; `SyncManager.kt`),
`Services/Sync/SyncActor.swift` (motor; `SyncEngine.kt`),
`Services/Sync/PoliticaDeReenvio.swift` (classificar erro, espera, estado
do item; `PoliticaDeReenvio.kt`) e `Services/Sync/EnvioDeComprovante.swift`
(ordem dos ramos da nota; `EnvioDeComprovante.kt`). Regra de espera ou de
contagem de tentativa nova entra na `PoliticaDeReenvio` (com a linha na
tabela de `PoliticaDeReenvioTests` e no Android), nunca no motor.

**Sessão**: cada pedido abre uma `SessaoDeSync` (`userId` + época,
`Services/Sync/SessaoDeSync.swift`). O motor a confere antes de cada chamada
à API, depois de cada `await` e em toda gravação (`salvar`, com a trava do
`ControleDeSessao` presa). `AuthService.logout` chama
`SyncManager.encerrarSessao()` primeiro (costura `encerrarSync`): muda a
época, cancela a tarefa, apaga pedidos guardados e zera a faixa. Pedido na
mesma sessão vira volta a mais da tarefa (T9); sessão nova espera a antiga
terminar. O motor tem fila própria (`entrarNaFila`): nunca dois `sync` ao
mesmo tempo. A entrada do motor é uma só, `sync(agora:sessao:forcar:)`;
quem o chama direto num teste abre a sessão com
`ControleDeSessao().abrir(userId:)`. Testes em `SoftSpendTests/SessaoDoSyncTests.swift`.

O `SyncManager` é `@MainActor` apenas para publicar `isSyncing` e
`pendentesRestantes` na UI. O trabalho pesado roda no `SyncActor`, um
`@ModelActor` (background) com seu próprio `ModelContext`:

```
SyncManager (@MainActor, ObservableObject)
  └─ configure(container:) → SyncActor (@ModelActor, background)
       └─ sync(agora:sessao:) → até 5 passadas
            ├─ syncCiclos    (cria/edita ciclos)
            ├─ syncDias      (cria dias em lote por viagem, reconcilia saldo)
            ├─ syncGastos    (cria/edita gastos, respeita dependência dia)
            ├─ syncComprovantes (upload/delete de comprovantes)
            └─ syncDeletions (delete em cascata: gasto → dia → ciclo)
```

**Cascata automática**: O usuário pode criar ciclo → dias → gastos totalmente
offline (todos com `backendId == nil`). Quando a conexão restabelece, o loop de
passadas destrava cada etapa na mesma invocação de `sync()`:

1. `syncCiclos` sobe o ciclo → ciclo recebe `backendId`.
2. `syncDias` vê `dia.ciclo?.backendId` → sobe os dias → dias recebem `backendId`.
3. `syncGastos` vê `gasto.dia?.backendId` → sobe os gastos → gastos recebem `backendId`.
4. `syncComprovantes` vê `gasto.backendId` → sobe os comprovantes.

**Rede injetável (testes)**: o `SyncActor` não chama `NetworkManager.shared`
direto; usa o protocolo `SyncAPI` (`Network/SyncAPI.swift`, `nonisolated`),
recebido no `init(modelContainer:api:)` com padrão `NetworkManager.shared`. Por
isso a conformidade com `ModelActor` é escrita à mão (o `@ModelActor` não
deixa acrescentar parâmetro ao `init`). Nos testes, `SoftSpendTests/FakeSyncAPI.swift`
é um servidor em memória que pode segurar a resposta (`segurar` → `Portao`) e
falhar sob comando (`falhar`); ver `SyncActorTests.swift`.

A conectividade do `SyncManager` também é injetável
(`init(estaConectado:)`, padrão `{ NetworkMonitor.shared.isConnected }`),
como no `CiclosViewModel`. Sem conexão, `sync()` não roda nenhuma etapa nem
chama a API, mas publica `pendentesRestantes = await syncActor.pendentes(userId:)`
antes de sair — a faixa "N alterações aguardando envio" do `MainView` aparece
(e cresce) mesmo offline; `userId` vazio publica 0. `SyncActor.pendentes` só
expõe o `contarPendentes` que o `sync` já usa. Testes em
`SoftSpendTests/SyncManagerPedidoTests.swift`.

**Troca de conta no meio do envio**: o `NetworkManager` lê o token a cada
pedido, então um `sync` de A que seguisse depois de A sair e B entrar mandaria
os dados de A com o login de B (viagem de A criada na conta de B; 404 de B
descartando gasto de A). O `SyncActor` recebe no
`init(modelContainer:api:crypto:usuarioAtual:)` a consulta do usuário logado;
o `SyncManager.configure` passa `SyncActor.usuarioLogado`
(`AuthService.shared.currentUser?.id` no MainActor). O padrão `nil` não
confere nada (é o que os testes antigos usam). `mesmoUsuario()` roda
**antes** de cada chamada à `api` (todas as etapas, `recuperarBackendId`,
upload/DELETE de comprovante) e **depois** de cada `await` dela, com sucesso ou
erro: se o usuário não é mais o `userId` do `sync`, liga
`usuarioTrocouNesteSync` (zerado no começo do `sync`). Daí em diante nenhuma etapa
chama a API (`deveParar`, junto com o `limiteAtingidoNesteSync` e o
`tokenIndisponivelNesteSync` do iPhone trancado), as passadas
restantes não rodam e a resposta em voo é ignorada — nada é marcado (sem
`marcarFalha`, sem sucesso, sem descarte). O item fica como estava e sobe
quando A entrar de novo. O `SyncManager.sync` relê o usuário no começo de cada
volta do `repeat` (sai do laço sem ninguém logado) e só publica
`pendentesRestantes` da conta que está logada. Testes em
`SoftSpendTests/TrocaDeContaSyncTests.swift` (`UsuarioFalso`).

A mesma regra vale **dentro** da chamada, no `NetworkManager`: um pedido de
uma conta nunca é reenviado com o login de outra nem derruba o login dela.

- O `execute` guarda o token do `Authorization` enviado. No 401, compara com
  o access token do cofre (`decidirApos401`): igual → renova e reenvia como
  antes; diferente com o mesmo `sub` no JWT (`subDoJWT` lê só o payload
  base64url, sem conferir assinatura) → reenvia uma vez com o token atual,
  sem renovar; outro `sub`, ilegível ou sem token → `APIError.sessaoTrocada`
  ("Sua conta mudou durante o envio. Tente de novo."), sem renovar, sem
  reenviar e sem deslogar.
- O `TokenRefresher` recebe do `execute` o refresh token da sessão (lido
  junto com o access) e só grava a resposta se o cofre ainda tem esse
  refresh token; senão lança `.sessaoTrocada` sem gravar. Falha com o cofre
  trocado também vira `.sessaoTrocada`. Pedido de outra sessão não pega
  carona na renovação em voo (`.sessaoTrocada`).
- Grava o refresh token **antes** do access: app fechado entre as duas
  gravações deixaria o refresh antigo, já trocado, e reenviá-lo depois de
  1 minuto é reuso (derruba todas as sessões).
- `deveDeslogarAposFalhaDeRefresh(.sessaoTrocada)` é `false`. Nenhum caminho
  desloga se o refresh token do cofre não é mais o da sessão que falhou —
  nem o 401 do reenvio (`refreshDaSessao`; com o cofre trocado, lança
  `.sessaoTrocada`).
- Testes em `SoftSpendTests/SessaoTrocadaRedeTests.swift` (JWTs falsos com
  `sub` "A"/"B", `URLProtocol` e cofre próprios do arquivo).

**Sair no meio da renovação** (mesma tarefa no Android): tudo o que lê ou
mexe no par de tokens passa pela trava `gravacaoDoPar` do `NetworkManager`.

- A conferência da sessão e a gravação do par renovado são uma região só
  (`gravarParRenovado(_:seSessaoFor:)`): um "Sair" entre as duas não existe
  mais. O `tentarGravarParPendente` relê o pendente dentro da mesma trava.
- `NetworkManager.encerrarTokens()` lê o refresh atual (pendente primeiro),
  descarta o pendente e apaga access e refresh do cofre sob a trava, e
  devolve o refresh para a revogação. É a costura `encerrarTokens` do
  `AuthService`, usada em toda saída de sessão (substitui
  `lerRefreshTokenParaRevogar` + `descartarTokensEmMemoria` +
  `apagarTokensDoKeychain`, que ficou só no fail-closed da entrada).
- Se, dentro da região, o cofre não tem mais o refresh enviado
  (`.sessaoTrocada`), o par novo é descartado e o refresh dele revogado no
  servidor (`POST /auth/logout` em segundo plano; injetável por
  `revogarRefreshDescartado`). Exceção: cofre com access da **mesma** conta
  (`sub`) — outra renovação ou réplica da janela do servidor na mesma
  sessão; revogar derrubaria a sessão em uso. Token nunca vai para log.
- O 401 lê access e refresh juntos sob a trava (`lerParDaSessao`): nunca o
  access velho com o refresh novo. O `TokenRefresher` guarda a última
  renovação (`ultima`): pedido que leu o par logo antes da gravação recebe a
  mesma resposta (só se o cofre ainda tem o refresh dela), sem renovar de
  novo com o refresh trocado.
- Costura de teste `antesDeGravarParRenovado` (no `init`), entre a chegada
  da resposta e a gravação. Testes em
  `SoftSpendTests/LogoutDuranteRenovacaoTests.swift`.

Cada stage só processa itens cujo pai já tem `backendId`. Itens órfãos aguardam
na fila (`continue`) para a próxima passada.

**Dias em lote**: `syncDias` agrupa os dias pendentes por `ciclo.backendId` e
chama `postDiasLote` uma vez por viagem, em partes de
`SyncActor.maxDiasPorLote` (60) — antes cada dia era um pedido, e uma viagem de
30 dias criada sem internet subia em 30 pedidos seguidos. Cada dia da resposta
casa pelo `client_id` (não pela posição) e segue o mesmo caminho de antes
(`FotoDia`, `saldoEnviado`, mudança durante o envio); o dia que não volta na
resposta recebe `marcarFalha` sozinho ("Falha ao sincronizar dia"). 404
descarta os dias do lote; 429 marca o lote aguardando o limite e para o sync.
Testes em `SoftSpendTests/DiasEmLoteTests.swift`.

**Dia da viagem (spec `docs/fuso-horario.md`, igual ao Android)**: o dia é
uma data de calendário pura em todo o app — `DiaCivil`
(`Compartilhado/DiaCivil.swift`), nunca um instante.

- Banco: `DiaSoftex.dataLocal` (`"yyyy-MM-dd"`, `SoftSpendSchemaV3`), lido e
  gravado pelo `@Transient diaCivil`. A coluna antiga `data` é `private` e só
  a migração a lê. Ordenar por `SortDescriptor(\.dataLocal)`.
- Fuso só para converter instante (agora, hora do gasto, `criadoEm`,
  `recebidaEm`, `DatePicker`): `DiaCivil(instante:fuso:)`. **Nenhuma função de
  domínio tem fuso padrão**: `ResumoViagem`, `cicloDoInicio`,
  `intervaloViagem`, `viagemDoInicio`, `gruposViagens`, `PainelHoje.situacao`,
  `PainelHojeApp`, `RespostaQuantoPosso.texto`,
  `RegistroApplePay.registrar`/`viagemEDia`,
  `AvisoDiaria.verificar`, `ComparacaoViagens.comparar`, `FormularioViagem`,
  `horaCurta`, `diaPorExtenso(Date)`, `dataCurta(Date)` pedem o
  `calendario`/`fuso`. As telas passam `DiaDoCalendario.calendarioDoAparelho()`
  / `fusoDoAparelho()` (`Services/DiaDoCalendario.swift`), lido na hora e
  nunca guardado.
- Fio: `DiaLoteRequest(clientId:dia:)` manda `data_local` e `data` =
  `…T00:00:00Z` da mesma data. Resposta: `DiaSoftexResponse.diaCivil` usa
  `data_local`; sem ele (servidor antigo), `DiaCivil.doInstanteDoServidor`
  (hora UTC ≥ 11 → dia seguinte). No `enviarDiasEmLote`, a foto (`FotoDia.dia`)
  compara datas de calendário: outra meia-noite do mesmo dia não é mudança.
- Criar/editar viagem recebe datas de calendário
  (`createNewCiclo(inicio:fim:…)`, `createAllDiasLoteRequest(de:ate:)`); o
  `editCiclo` compara `diaCivil`, então trocar de fuso não apaga dia nem gasto.
- Editar uma viagem que não está mais no aparelho (apagada em outro e tirada
  pela leitura da lista) ou que tem `deletadoEm` lança `ViagemApagada` antes
  de gravar; o `NewCicloView` mostra "Esta viagem foi apagada. A edição não
  foi salva." e o formulário não fecha. Testes em `CiclosViewModelTests`.
- A edição acha a viagem pelo id local: `editCiclo(id: UUID, …)`
  (`editCiclo(cicloId: Int, …)` só acha o `UUID` pelo `backendId` e
  delega). Viagem que ainda não subiu (criada sem internet ou parada em
  "Assinatura necessária") edita como as outras: fica `.pending` e o
  `syncCiclos` a sobe num `POST` só, já com os campos novos; dia tirado que
  nunca subiu sai sem pedido (T7). O `NewCicloView` só segura a edição sem
  os dias locais. Se a resposta do `POST` (deduplicada pelo `client_id`,
  resposta anterior perdida) não bate com o enviado em título, total,
  diária, período ou moeda (`SyncActor.respostaDiferenteDoEnviado`), o
  `backendId` é gravado e a viagem fica `.pending` (`mudouDuranteEnvio`):
  a passada seguinte manda o `PUT`. Testes em
  `SoftSpendTests/EditarViagemNaoEnviadaTests.swift`.
- Datas da fatura (`CompraLida.data`, `fechamento`, `vencimento`) continuam
  `Date` (início do dia no fuso do aparelho, por causa do `DatePicker`), mas o
  texto `"yyyy-MM-dd"` passa pelo `DiaCivil` (`DiaFatura.data(de:fuso:)`/
  `texto(de:fuso:)`): uma regra só, gregoriana. A data impressa no comprovante
  (`InterpretadorComprovante.encontrarData`) também é conferida no gregoriano.
- `DiaCivil.inicio(no:)` parte do meio-dia: no dia sem meia-noite (horário de
  verão começando à 00:00) o dia começa à 01:00.
- Testes em `SoftSpendTests/DiaDoCalendarioTests.swift`, `MigracaoV3Tests.swift`
  e `CalendarioGregorianoTests.swift`. A paridade com o Android é conferida em
  `VetoresFusoHorarioTests.swift`, que lê
  `Fixtures/FusoHorario/vetores-fuso-horario.json` — cópia fiel da tabela da
  §6 do `docs/fuso-horario.md` do Android (mudou lá, muda aqui). Nos testes,
  `SoftSpendTests/DiaDeTeste.swift` tem ajudantes `DiaSoftex(data:saldo:)`/
  `DiaLoteRequest(clientId:data:)`/`createNewCiclo(startDate:…)` que convertem
  com o fuso do aparelho de teste (só testes; teste com calendário de fuso
  fixo usa `DiaSoftex(data:fuso:saldo:)`).

**Backoff exponencial com sorteio**: base 60 s, teto 3600 s (1 h) aplicado
depois do acréscimo. `marcarFalha` incrementa `tentativas`, sorteia `s` entre
0 e 0,2 pela fonte injetável do `SyncActor` (`sorteio`, padrão
`Double.random(in: 0...0.2)`) e seta `proximaTentativaEm` a partir do relógio
injetável (`relogio`, padrão `Date()`): `min(60 × 2^tentativas × (1 + s),
3600)`. Cada falha sorteia de novo, então aparelhos e itens que falharam
juntos não voltam no mesmo instante. `deveTentar` só retorna `true` se
`proximaTentativaEm <= agora`. Exceção: `429` do limite por minuto
(`isLimitePorMinuto`; o `429` `daily_ai_limit`, do teto diário de IA, segue
como falha) não é falha — `marcarAguardandoLimite` deixa `.pending`, sem
contar tentativa e com `syncError = nil`, e `proximaTentativaEm = agora + 60
s`, sem sorteio. O primeiro 429 também liga `limiteAtingidoNesteSync` (zerado
no começo de `sync`): todas as etapas param de chamar a API e as passadas
restantes não rodam, mesmo com `forcar: true`. Testes em
`SoftSpendTests/BackoffComSorteioTests.swift` e
`SoftSpendTests/LimitePorMinutoTests.swift`.

**Gasto parado por erro de conteúdo (P4, `docs/tratamento-erros-rede.md` §5, igual ao
Android)**: só o gasto (POST, PUT e nota). `400`/`409`/`413`/`422`
(`PoliticaDeReenvio.ehErroDeConteudo`) na falha que leva `tentativas` a 3 →
`desfechoDaFalhaDoGasto` devolve `.parouDeEnviar`: `.failed`, sem prazo,
`syncError = erroParouDeEnviar` ("Não foi possível enviar este gasto"; é o marcador, sem
V5). Falhas 1 e 2 são backoff comum; recusa de conteúdo com o gasto mexido no meio é
`.mudouDuranteEnvio`. Viagem e dia nunca param. `deveTentar` devolve `false` para o
parado (`Syncavel.parouDeEnviar`) **mesmo com `forcar`**, então ele fica fora de todas as
etapas e das exclusões. Saídas zeram com `PoliticaDeReenvio.recomecar`:
`CiclosViewModel.tentarDeNovoGasto` (pede o envio), `editGasto`, `anexarComprovante`,
`removerComprovante` e `deleteGasto`. Tela: `EstadoEnvio.parouDeEnviar` e
`BotoesGastoParado` ("Tentar de novo"/"Apagar", empilhados com letra de acessibilidade)
no `DetalheGastoView`; "Apagar" abre a confirmação de sempre. Testes em
`SoftSpendTests/GastoParadoSyncTests.swift` e `GastoParadoTelaTests.swift`.

**Token trancado (iPhone bloqueado no meio do envio)**: os tokens ficam no
Keychain com `WhenUnlockedThisDeviceOnly`. Além do `lerAccessToken`/
`lerRefreshToken` (`String?`), o `CofreDeTokens` tem `buscarAccessToken`/
`buscarRefreshToken`, que devolvem `ResultadoLeituraToken`
(`Network/KeychainManager.swift`), no mesmo contrato do `ArmazemDeChave`:
`.achou`, `.naoExiste` (`errSecItemNotFound` ou bytes que não viram texto),
`.indisponivel(OSStatus)` (só os status que esperam o desbloqueio — a tabela
é `statusEsperaDesbloqueio`) e `.ilegivel(OSStatus)` (os demais, que o
desbloqueio não resolve). O padrão da extensão converte o `String?`
(`nil` = `.naoExiste`), então cofre de teste antigo não muda; o
`CofreDeTokensKeychain` lê o status de verdade e rebaixa `.indisponivel`
para `.ilegivel` quando o iPhone está claramente destrancado (closure
injetável `iPhoneProvavelmenteTrancado`).

**Keychain recusando gravação e leitura ilegível** (`docs/keychain-login.md`):
a gravação de token devolve `ResultadoGravacaoToken` (`.gravou`/
`.recusou(OSStatus)`). Na renovação, a recusa guarda o par novo num
`ParDeTokensPendente` em memória no `NetworkManager` — o pedido segue com o
token novo, as leituras olham o pendente antes do Keychain e a gravação é
retentada no começo de cada pedido, na volta ao primeiro plano e antes de
uma nova renovação (`gravarParRenovado` e `tentarGravarParPendente`, sob a
mesma trava `gravacaoDoPar`); renovação que grava os dois descarta o
pendente velho (senão o refresh dele, já trocado, voltaria por cima do novo:
reuso); logout/troca/`deleteAccount` o descartam — e a revogação
do logout lê o refresh do pendente (o atual) antes de descartar, nunca o
antigo já trocado do Keychain. Na entrada (`saveUser`), a recusa fecha o
acesso: apaga o que gravou, revoga a sessão nova em segundo plano e mostra a
mensagem própria. `.ilegivel` na leitura lança `APIError.loginIlegivel` e
chama `logoutPorLoginIlegivel` (logout local sem revogar + mensagem na tela
de entrada) uma vez só. Testes em `SoftSpendTests/FalhaDoKeychainLoginTests.swift`.

- Access token `.indisponivel`: o `makeRequest` (agora `throws`) lança
  `APIError.chaveIndisponivel` ("Desbloqueie o iPhone para continuar.") e o
  pedido não sai — sem rede, sem 401, sem logout. `.naoExiste` segue como
  antes (pedido sem token → 401 → refresh → logout).
- No 401: access ou refresh `.indisponivel` lança `.chaveIndisponivel` antes
  do `decidirApos401` e sem chamar `/auth/refresh`. No 401 do reenvio, o mesmo
  antes de comparar a sessão. Dentro do `TokenRefresher`, a conferência de
  sessão depois da rede (`conferirMesmaSessao`) lança `.chaveIndisponivel` se o
  cofre trancou no meio. O `deslogar` só roda se o `buscarRefreshToken` ainda
  é igual ao da sessão (`.indisponivel` nunca é).
  `deveDeslogarAposFalhaDeRefresh` devolve `false` para `.chaveIndisponivel`.
- Gravar token é `SecItemUpdate`; `SecItemAdd` só quando o update dá
  `errSecItemNotFound`. Nunca apagar antes de gravar (o add pode falhar com o
  iPhone trancado e o token sumia).
- No `SyncActor`, `.chaveIndisponivel` em qualquer etapa (inclusive
  `recuperarBackendId` e comprovantes) segue o caminho do 429 por minuto pelo
  mesmo `deveEsperarSemFalhar`: `marcarAguardandoLimite` (`.pending`, sem
  tentativa, sem `syncError`, `proximaTentativaEm = agora + 60 s`) e liga
  `tokenIndisponivelNesteSync` (zerado no começo do `sync`, entra no
  `deveParar`): nenhuma outra chamada à API e as passadas restantes não rodam.
- `AuthService.checkAuthentication` continua só lendo: sem token legível não
  entra, nunca apaga.

Testes em `SoftSpendTests/TokenComIPhoneTrancadoTests.swift`
(`CofreDeTokensFalso`; `ProtocoloFalso`, `URLProtocol` próprio do arquivo com
estado estático, por isso a suíte é `.serialized`).

**Logging**: `SyncActor` usa `os.Logger` (subsystem `br.com.softspend`,
category `SyncActor`) para logar falhas de save.
O helper `salvar(_:etapa:)` substitui `try? modelContext.save()` — erros de
save aparecem no Console.app em vez de serem silenciados.

**Mudança durante o envio (T2)**: o `SyncActor` não usa o próprio
`modelContext`. Cada etapa lista os itens num `ModelContext(modelContainer)`
novo, tira uma foto (`FotoCiclo`, `FotoDia`, `FotoGasto`) dos campos enviados e,
depois do `await`, `gravar(...)` relê o item (por `id`) em outro contexto novo:
grava sempre o que o servidor devolveu (`backendId`, URL), mas só chama
`marcarSucesso` se a releitura bate com a foto. Se o usuário mudou o item no
meio, `marcarMudancaDuranteEnvio` deixa `.pending` sem backoff e o `sync` roda
mais uma passada. Uma nota anexada durante o upload não é apagada. Testes em
`SoftSpendTests/MudancaDuranteEnvioTests.swift`.

**Delete em cascata e centralizado**: Em `syncDeletions`, filho apagado
(`deletadoEm`) debaixo de pai também apagado não manda `DELETE` próprio — o
servidor já o remove em cascata (`dia_service.remover_dia` apaga os gastos do
dia; o `DELETE` do ciclo remove tudo). Gasto cujo dia (ou cuja viagem) tem
`deletadoEm`, e dia cuja viagem tem `deletadoEm`, esperam o `DELETE` do pai:
quando ele dá certo ou volta 404 da API (ou o pai nunca existiu lá), os filhos
marcados concluem junto (`marcarSucesso`, no encerramento da etapa); se o
`DELETE` do pai falha, ficam como estão e saem junto na próxima vez. Sem a
cascata, encurtar uma viagem com 100 gastos nos dias removidos fazia mais de
100 pedidos e esbarrava no limite por minuto (429). Em sucesso ou 404 da API,
o item fica `.synced` com `deletadoEm` e sai do aparelho no
`limparDadosMortos` (7 dias). Em falha real, `marcarFalha` + `continue`.
Testes em `SoftSpendTests/ApagarEmCascataTests.swift`.

**Descarte por 404 (T4, decisão de 12/11)**: 404 no POST de `syncGastos`,
no POST de `syncDias` ou no PUT da edição da viagem (o pai ou o item foi
apagado em outro aparelho) descarta o item no aparelho, sem nenhuma
requisição a mais. No PUT de `syncGastos` — gasto que já tem `backendId` — o
404 vira falha comum, com backoff e
`syncError = PoliticaDeReenvio.erroGastoNaoEncontrado`: quando só o dia de
destino foi apagado, o gasto continua no servidor no dia antigo; a leitura
completa da viagem decide se ele ainda existe. Em todos os casos o descarte só
vale para o 404 **vindo da API**: `PoliticaDeReenvio.classificar` exige
`APIError.serverError` com status 404 **e `requestId != "-"`**. Os "não
encontrado" da API saem pelo handler de `middlewares.py`
(`build_error_response`), sempre com `request_id` no corpo; o 404 de rota
inexistente do FastAPI vem só com `{"detail": "Not Found"}` e o
`NetworkManager.execute` monta `serverError` com `requestId "-"`. Esse 404 sem
`request_id` (deploy quebrado, app novo contra servidor velho) não prova que
o item sumiu: segue a falha comum (`marcarFalha`, backoff), sem descarte e sem
apagar no `syncDeletions`. `descartarGasto`,
`descartarDia` e `descartarCiclo` releem por `id` num contexto novo (via
`gravar`): o gasto sai do `dia.ciclo.gasto_total` e é apagado; o dia tira do
total os gastos vivos dele (`deletadoEm == nil`) e é apagado (a cascata leva
os gastos); a viagem é apagada inteira, com a cascata levando dias e gastos.
Versões anteriores guardavam esses itens com
`syncError = PoliticaDeReenvio.erroApagadoEmOutroAparelho`;
o começo de `sync(agora:sessao:)` os descarta do mesmo jeito
(`descartarAntigosApagadosEmOutroAparelho`, gastos antes dos dias). A
constante existe só para isso (e para `EstadoEnvio`/`podeTerSidoCriadoNoServidor`
tratarem esses itens antigos até o descarte). Testes em
`SoftSpendTests/FalhaFinal404Tests.swift`.

**Apagar sem `backendId` (T7)**: item apagado sem `backendId`, mas com
`podeTerSidoCriadoNoServidor` (`tentativas > 0`, `.failed` ou `syncError`, exceto
a falha final do T4), pode existir no servidor (resposta do POST perdida). O
`deleteCiclo` o marca com `deletadoEm` em vez de apagar só no aparelho, e o
`syncDeletions` repete o POST com o mesmo `client_id` só para obter o id e mandar
o `DELETE`. Nunca enviado: nenhuma requisição. Testes em
`SoftSpendTests/ApagarSemBackendIdTests.swift` (`FakeSyncAPI.perderResposta`).

**Viagem nova sem assinatura (I2a, `docs/assinatura.md` §3.4)**: `403` com
`error == "subscription_required"` no `POST` de ciclo (`APIError.assinaturaNecessaria`,
lido no erro tipado) chama `marcarAguardandoAssinatura`: `.pending`,
`tentativas` inalterado, `proximaTentativaEm = nil`,
`syncError = PoliticaDeReenvio.erroAssinaturaNecessaria`,
sem `mudouDuranteEnvio`, sem descarte e sem logout (`deveRenovarToken` só
aceita `401`). A viagem não é
reenviada nas outras passadas do mesmo `sync` (`aguardandoAssinaturaNesteSync`);
dias e gastos esperam o `backendId` e sobem juntos no `sync(forcar: true)` da
compra. Outro `403` segue para `marcarFalha`. Com o servidor corrigido (AS2), o
403 garante que o `client_id` não está lá: o marcador sai de
`podeTerSidoCriadoNoServidor` e `classificar` devolve `.naoExiste` (apagar a
viagem bloqueada não faz requisição). Na tela, `EstadoEnvio.aguardandoAssinatura`
("Assinatura necessária", cadeado, sem cor de falha). Testes em
`SoftSpendTests/AssinaturaSyncTests.swift`.

**Comprovantes**: `syncComprovantes` filtra por `syncStatusRaw != synced` no
predicado. Chama `marcarFalha` em falha (backoff) e `marcarSucesso` apenas se
`temComprovantePendente` é falso (`comprovanteParaRemover` ou qualquer nota
guardada contam como pendente, abra ela ou não; olhar o campo cifrado basta). `syncGastos` também só marca `.synced` se não
há comprovante pendente — o gasto permanece `.pending` até o comprovante ser
processado. Nota guardada que a chave atual não abre (`sincronizarComprovante`,
ramo sem bytes legíveis): `syncError = PoliticaDeReenvio.erroNotaNaoAbre` +
`marcarFalha` — a tela mostra o motivo e o backoff impede insistir a cada
passada, com os bytes preservados. A saída é o "Descartar nota" do
`DetalheGastoView` (mostrado quando `comprovanteDataCriptografado != nil`, a
nota não abre e a chave **não** está só indisponível): chama
`removerComprovante`, que limpa os bytes e sobe a remoção — o gasto destrava
na passada seguinte. Testes em `SoftSpendTests/DescartarNotaIlegivelTests.swift`.

**Chave indisponível ≠ nota que não abre**: o `SyncActor` recebe o crypto no
`init(modelContainer:api:crypto:)` (padrão `ComprovanteCrypto.shared`) e lê a
nota por `GastosDia.lerComprovante(crypto:)`. Ordem dos ramos de
`sincronizarComprovante` (não reordenar):

1. nota que abre: upload;
2. `comprovanteParaRemover`: DELETE — não precisa dos bytes nem da chave, sobe
   mesmo com o iPhone trancado;
3. `keyNotAvailable` (Keychain `WhenUnlockedThisDeviceOnly` com o iPhone
   trancado, típico do sync em segundo plano): `marcarAguardandoDesbloqueio` —
   `.pending`, sem contar tentativa, sem `syncError`,
   `proximaTentativaEm = agora + 60 s`, bytes intactos. Nunca `.synced` nem
   `erroNotaNaoAbre`;
4. `invalidKeySize` (chave guardada com tamanho errado, não volta sozinha):
   lança, e o `syncComprovantes` faz `marcarFalha` com o motivo;
5. bytes que a chave atual não abre: `erroNotaNaoAbre` + `marcarFalha`.

O `DetalheGastoView` separa do mesmo jeito: com `keyNotAvailable` não mostra
"não abre" nem "Descartar nota". A tela nunca decifra nem decodifica a nota no
`body`: a leitura acontece uma vez por abertura em `.task(id: gasto.id)`, pelo
`CarregadorComprovante` (actor fora do MainActor, com cache da abertura e sem
cachear `keyNotAvailable`, que é passageiro), e o resultado fica em `@State`.
O trabalho usa `GastosDia.lerComprovante(dadosCriptografados:crypto:)`, que
recebe só os bytes cifrados em vez de atravessar actors com o `@Model`.
Testes em `SoftSpendTests/ChaveInacessivelTests.swift`
(espera, desbloqueio e a remoção com bytes guardados e a chave fora),
`ChaveIndisponivelSyncTests.swift` (gasto já enviado e chave inválida) e
`CarregadorComprovanteTests.swift` (uma decifragem em várias renderizações),
com `ArmazemDeChaveFalso`.

**Exclusão vinda do servidor (T5)**: no `CiclosViewModel`, com a lista completa
de dias (`listaCompleta`), `removerSumidos` apaga gasto `.synced` com `backendId`
que não veio em nenhum dia da lista e dia ausente cujos gastos todos saíram. O
gasto que já era candidato na largada por estar `.failed` com
`PoliticaDeReenvio.erroGastoNaoEncontrado` também sai quando não veio na lista —
mas só se continuar `.failed` com o mesmo marcador na hora da remoção; o valor
dele sai do `gasto_total`, como no `descartarGasto`. Se a retentativa subir ou
o usuário editar o gasto durante a busca, ele fica. Com a lista de ciclos lida
até a última página sem buraco (`LeituraDeCiclos`), sai o ciclo `.synced`
ausente sem nenhuma alteração local na viagem. Candidatos são tirados antes da
busca; nada `pending`/`failed`/`deletadoEm` sai, com a única exceção desse 404
do PUT confirmado pela lista completa. Testes em
`SoftSpendTests/ExclusaoNoServidorTests.swift`.

**Resposta atrasada da leitura (igual ao Android)**: no mesmo ponto em que
os candidatos do T5 são tirados (inclusive na leitura antecipada do
`loadCiclos`), a leitura guarda em memória uma `FotosDaLargada`
(`ViewModels/FotosDaLargada.swift`): de cada viagem (`FotoCiclo` +
`gasto_total`), dia (`FotoDia` + `saldo`) e gasto (`FotoGasto`). Ao aplicar a
resposta, `aplicarUpsertCicloLocal`, `salvarOuAtualizarDiaLocal` e
`salvarOuAtualizarGastoLocal` tratam o item cuja foto mudou como alteração
local (T1), mesmo `.synced`: a edição já subiu e a resposta é de antes dela;
a próxima leitura traz a versão nova. Item sem foto (novo ou de outra viagem)
segue como antes. O que a própria leitura grava atualiza a foto
(`registrar`/`acompanhar`), para a página seguinte não confundir com edição.
Sem banco novo (sem V5) e sem log de título ou valor. Testes em
`SoftSpendTests/RespostaAtrasadaTests.swift`.

**Total da viagem**: a regra de alteração local mora em `CicloSoftex`
(`nonisolated`): `temAlteracaoLocal(_:deletadoEm:)`, `alteracoesNaoEnviadas`
(quantos dias/gastos têm alteração não enviada — a mesma conta do
`.pendencias(n)` do `exportarCiclo`) e `temAlteracaoNaViagem`
(`alteracoesNaoEnviadas > 0`). O `gasto_total` do servidor só
entra por `receberGastoTotalDoServidor(_:)`, que o ignora quando
`temAlteracaoNaViagem` — vale na leitura da lista (`salvarOuAtualizarCicloLocal`)
e na resposta do `PUT` da viagem (`sincronizarEdicaoCiclo`); o `POST` nunca
copia. Testes em `SoftSpendTests/TotalDaViagemTests.swift`.

Apagar gasto é idempotente diante da exclusão local: se o id não aparece nos
dias da viagem aberta ou o gasto já tem `deletadoEm`, `deleteGasto` termina
sem gravar nada — o segundo toque não desconta o valor de novo, não troca a
data da exclusão nem faz um gasto `.synced` voltar a `.pending`. Editar o
gasto ou mexer na nota dele avisa sem gravar nada: `editGasto` lança
`GastoApagado` ("Este gasto foi apagado. A edição não foi salva.") quando o id
não aparece nos dias da viagem aberta ou o gasto já tem `deletadoEm`;
`anexarComprovante` e `removerComprovante` lançam o mesmo erro quando o gasto
não está no aparelho ou já tem `deletadoEm`. Dia ou viagem de destino fora da
viagem é outro erro: `createNewGasto` lança `DiaApagado` ("Este dia não faz
mais parte da viagem. O gasto não foi salvo.") antes de inserir o gasto ou
cifrar a nota quando o dia não está mais nos dias do ciclo atual, quando o dia
tem `deletadoEm` ou quando a viagem tem `deletadoEm`; `editGasto` lança o mesmo
erro quando o dia de destino não está mais nos dias do ciclo atual ou tem
`deletadoEm`, ou quando a viagem tem `deletadoEm`.
`LancamentoGasto.salvar` relança esses erros sem embrulhar em
`FalhaComprovante`, e `ConfirmarGastoView` mostra a frase no formulário sem
fechar a tela. Testes em
`SoftSpendTests/ApagarGastoDuasVezesTests.swift`, `CiclosViewModelTests.swift`,
`LancamentoGastoTests.swift` e `DiaApagadoTests.swift`.

**Falha ao gravar gasto (só iOS; no Android o Room desfaz)**:
um save que falha deixa as alterações pendentes no `ModelContext`, e o
próximo save de qualquer coisa as gravaria. Por isso o `createNewGasto`, em
qualquer falha depois de criar o `GastosDia` (cifra da nota ou save), tira o
valor do `gasto_total` (só se já somou), faz `novoGasto.dia = nil`, o
`delete` quando ele está no contexto (a relação com o dia já o põe lá) e
relança o mesmo erro — molde do `RegistroApplePay.gravarGasto`. O
`deleteGasto` guarda `deletadoEm`, `syncStatus`, `syncError`, `tentativas` e
`proximaTentativaEm` antes (o `recomecar` mexe neles) e, se o save falha,
volta os cinco e o total e relança. `editGasto`, `anexarComprovante`,
`removerComprovante` e `tentarDeNovoGasto` também desfazem: guardam antes
o gasto inteiro que eles mexem (`EstadoDoGastoAntes`: título, valor,
categoria, moeda, divisão, quem pagou, nota, os quatro de envio e o
`dia`) e, no `editGasto`, o `gasto_total` e o `saldo` dos dois dias; se o
save falha, voltam tudo e relançam. O `encontrarGasto` lança o erro do
fetch como `FrasesDeErroLocal.leitura` (nunca `GastoApagado`). Nunca
`modelContext.rollback()` (apagaria alterações de outras telas). Testes em
`SoftSpendTests/FalhaAoGravarGastoTests.swift`. Viagem: `createNewCiclo` e
`editCiclo` gravam por `salvarLocalOuLancar` (o `salvarLocal` no sucesso;
na falha só loga e relança, sem `errorManager`, e o `NewCicloView` avisa e
fica aberto). Na falha, o criar tira do contexto a viagem e os dias
inseridos sem mexer em `allCiclos`/`atualCiclo`/`index`; o editar volta
os campos da viagem (`EstadoDaViagemAntes`, com `gasto_total`), o
`deletadoEm`/`syncStatus` de cada dia e gasto marcado e tira os dias
inseridos; nenhum dos dois pede envio. Apagar viagem e as leituras seguem
no `salvarLocal`. Testes em `SoftSpendTests/FalhaAoGravarViagemTests.swift`.

**Moeda do gasto e da viagem (envio e leitura)**: `GastoCreateRequest`/
`GastoUpdateRequest` levam `moeda_original`, `valor_original` e `cotacao`
(do `GastosDia` do V2) e `CicloCreateRequest`/`CicloUpdateRequest` levam
`moeda`. O `encode(to:)` dos pedidos de gasto manda as três chaves sempre,
com `null` explícito no gasto em reais — no `PUT`, chave ausente faria o
servidor manter a cotação antiga. `GastosDiaResponse` lê os três com
`decimalFlexivel` (número ou texto; a `cotacao` vem como texto; ausente,
nulo ou ilegível vira `nil`) e `CicloResponse.moeda` é opcional (sem ela, a
viagem fica `"BRL"`). `FotoGasto`/`FotoCiclo` incluem os campos: trocar a
cotação durante o envio é mudança (`.pending`). Na leitura do servidor
entram só sem alteração local, como o resto. `createNewGasto` recebe os
três com padrão `nil` (gasto em reais). `editGasto` recebe
`moeda: MoedaDoGasto` (`GastosDiaModel.swift`): `.manter` (padrão) deixa e
reenvia o que o gasto já tem — quem não conhece moeda não pode apagar a
cotação; o `RascunhoGasto` sempre manda `.definir` ou `.reais` —, `.reais` limpa os três (`null` no `PUT`) e
`.definir(moeda:valor:cotacao:)` troca. `createNewCiclo` recebe `moeda` com padrão `"BRL"` e `editCiclo` com padrão
`nil`, que mantém a moeda atual. Testes em `SoftSpendTests/MoedaSyncTests.swift`.

**Moeda nas telas** (plano "Lançar gasto em outra moeda", regras 1 a 6). A
conta é a do `Services/GastoEmMoeda.swift` (lista de moedas, `converter` em
`Decimal`, texto "€ 12,50 a 6,21", última cotação por moeda no
`UserDefaults`); os textos de tela ficam em `Services/MoedaNaTela.swift`
(`lerCotacao` com até 6 casas, `textoCotacao`, `textoApoioCotacao`,
`textoConversao`). A cotação lembrada é da pessoa logada, não do aparelho:
toda saída de sessão chama `apagarCotacoes` →
`GastoEmMoeda.apagarUltimasCotacoes`, que remove todas as chaves
`gastoEmMoeda.ultimaCotacao.` e nada mais.

- Viagem: "Moeda da viagem" no `NewCicloView` (padrão Real,
  `FormularioViagem.moeda`), enviada no `createNewCiclo`/`editCiclo`. Só
  escolhe a moeda que vem marcada ao lançar; total e diária ficam em reais.
- `RascunhoGasto`: `moeda` (padrão: a da viagem do dia), `valorTexto` na
  moeda escolhida (`valorDigitado`), `cotacaoTexto` e `valor` **em reais**
  (`valorDigitado × cotacao`, 0 sem cotação; na edição com moeda, valor
  original e cotação iguais aos guardados, fica o valor em reais guardado —
  o servidor aceita 1 centavo de diferença na conta). Sobra da diária e
  `valorAntesDaEdicao` usam sempre os reais. O teto confere o valor em reais
  (`LimiteValor.maximo`) e o valor digitado (`LimiteValor.maximoOriginal`,
  o `max_digits=12` do `valor_original`); fora do Real, o original acima do
  teto mostra a mensagem sem símbolo em `erroValor`. `podeSalvar`
  exige cotação válida fora do Real (`faltaCotacao`); o `salvar` lança
  `CotacaoFaltando` se chegar sem ela. Salvar manda os três campos
  (`createNewGasto`) ou `MoedaDoGasto` `.definir`/`.reais` (`editGasto`) e
  grava a cotação como última usada da moeda.
- Cotação sugerida: `Network/CotacaoAPI.swift` (`GET /cotacao/{moeda}`,
  injetada no `init` do rascunho, padrão `NetworkManager.shared`; o
  `NetworkManager` só aceita código de 3 letras maiúsculas no caminho). A
  busca começa em `prepararCotacao()` (o `.task` do `ConfirmarGastoView`,
  nunca no `init`, que roda várias vezes no `State(initialValue:)`) ou em
  `trocarMoeda`; a falha não dispara outra busca sozinha. Cotação digitada
  (`editarCotacao`) fica fixa: a sugestão que chega depois não a troca e a
  marca PTAX sai. Falha da busca (sem internet, 404, 429, 503): usa a última
  cotação usada da moeda ou deixa o campo vazio — **nunca** mostra erro nem
  trava o lançamento.
- Edição (`init(editando:)`): abre com a moeda, o valor original e a
  cotação guardados (`origemCotacao == .guardada`) e não busca de novo
  (regra 4); sem os três juntos, abre em reais. Trocar para Real limpa a
  cotação e o `editGasto(moeda: .reais)` manda `null` nas três chaves.
- Tela: símbolo da moeda com menu no campo do valor; linha "Cotação 6,21 ·
  = R$ 77,63" (toque edita). Na sugestão do servidor o apoio mostra "PTAX de
  DD/MM, sem IOF; ajuste se quiser." com o dia da resposta (sem fuso; data
  ausente ou ilegível sai sem o dia). `LinhaGasto` (início, via
  `GastoObservado.textoConversao`) e `DetalheGastoView` mostram o valor em
  reais e, menor, "€ 12,50 a 6,21".
- Testes em `SoftSpendTests/RascunhoMoedaTests.swift`, com
  `SoftSpendTests/FakeCotacaoAPI.swift` (`segurar` devolve um `Portao`).

**Divisão da viagem (envio e leitura, V4; telas logo abaixo)**: a conta do
acerto mora em `Services/DivisaoDoGasto.swift` (`Participante`,
`DivisaoDoGasto`, `AcertoDaViagem`); aqui só o dado e o fio.

- Banco: `CicloSoftex.participantesJSON` (`[{"id","nome"}]`, sem o dono, que
  é sempre `"eu"`) e `GastosDia.divisaoJSON` (`{pago_por, modo, entre,
  partes}`), texto opcional. Guardados **como vieram** do servidor
  (`JSONLivre`, `Models/DTOs/JSONLivre.swift`: qualquer JSON, chaves em
  ordem), mesmo com campo que esta versão não conhece — reenviar tipado
  apagaria no servidor o que veio de um aparelho mais novo. Leitura tipada
  pelos `@Transient` `participantes`/`divisao` (`nil` se a forma não
  couber); gravação por `definirParticipantes` e `MudancaNaDivisao`.
- Fio: `GastoCreateRequest`/`GastoUpdateRequest` mandam `divisao` sempre,
  com `null` explícito no gasto sem divisão (como as chaves de moeda) —
  exceto na "divisão a refazer" (abaixo), que não manda a chave
  (`omitirDivisao`).
  `CicloCreateRequest`/`CicloUpdateRequest` só mandam `participantes` quando
  há grupo: no `PUT`, chave ausente faz o servidor manter a lista, então
  viagem sem grupo no aparelho nunca apaga o de lá (para tirar o grupo,
  mandar `[]`).
- Resposta: os dois campos vêm em três estados
  (`CampoDaResposta<JSONLivre>`, `Models/DTOs/CampoDaResposta.swift`):
  `ausente` (a chave não veio: servidor que não conhece o campo ou deploy
  voltado para trás) **mantém** o que o aparelho tem; `nulo` apaga; `valor`
  troca. Nunca derruba a leitura. O modelo montado da resposta leva o
  "ausente" em `@Transient` (`GastosDia.divisaoAusenteNaResposta`,
  `CicloSoftex.participantesAusentesNaResposta`, nunca gravados), e toda
  cópia passa por `receberDivisaoDoServidor(de:)`/
  `receberParticipantesDoServidor(de:)`: leitura dos dias, da lista de
  viagens e resposta do `PUT` da viagem sem mudança no meio. Sem isso, o
  servidor que ignora a divisão apagaria a divisão e o grupo já enviados
  na leitura seguinte, sem aviso.
- `FotoCiclo`/`FotoGasto` incluem o texto: trocar a divisão ou o grupo
  durante o envio é mudança (`.pending`). A leitura do servidor
  (`salvarOuAtualizarCicloLocal`, `salvarOuAtualizarGastoLocal`) só copia
  sem alteração local, como o resto.
- `createNewGasto(divisao:)` recebe `DivisaoDoGasto?` (padrão `nil`, gasto
  só do dono); `editGasto(divisao:)` recebe `MudancaNaDivisao`
  (`GastosDiaModel.swift`): `.manter` (padrão; a tela de hoje não conhece
  divisão e o `PUT` reenvia a guardada), `.remover` (`null`) e
  `.definir(_:)`. Divisão nova por `valores` cujas partes não somam o valor
  (`DivisaoDoGasto.fecha(com:)`) lança `ErroDivisaoNaoFecha` antes de mexer
  no banco (regra 4 do plano: só salva quando a soma bate).
- "Divisão a refazer" (regra 4): mudar o valor de um gasto dividido por
  valores com `.manter` é aceito; a divisão guardada fica como está e
  `GastosDia.divisaoARefazer` liga. O `POST`/`PUT` sobe sem a chave
  `divisao` — o servidor só valida a divisão quando a chave vem, então
  aceita o valor novo e mantém as partes antigas (a refazer também lá); com
  a chave, recusaria com 422 e o gasto ficaria falhando. O acerto mostra a
  pendência (`AcertoDaViagem.aRefazer`). No modo `igual` o valor pode mudar
  à vontade.
- Diária com grupo (regra 7): o `ResumoViagem` soma em `DiaResumo.gasto` e
  `gastoHoje` só a parte de `"eu"` quando a viagem tem participantes —
  barras, estouro, `livreHoje` e previsão seguem essa conta; `AvisoDiaria`
  e `PainelHoje` saem do mesmo resumo. A conta do caminho `@Model` mora na
  `gastoNaDiariaPorDia` (`Tema/ResumoViagem.swift`), que o total das seções
  de "Todos os gastos" usa também — estouro, "+N" e rótulo acessível batem
  com o Início, enquanto cada linha de gasto segue com o valor inteiro. A
  parte usa a validação do `AcertoDaViagem` (sem divisão = gasto inteiro do
  dono; quem pagou não importa). Divisão ilegível ou a refazer conta o valor
  inteiro, leitura conservadora enquanto a pendência não é resolvida. O
  `gastoTotal` (total pago da viagem e relatório) continua integral. Para o
  caminho imutável do início bater com o `@Model`, `GastoObservado` carrega
  `divisao` e `ViagemObservada` carrega `participantes`. Testes em
  `SoftSpendTests/ResumoViagemTests.swift`, `PainelHojeTests.swift` e
  `TodosGastosGrupoTests.swift`.
- Testes em `SoftSpendTests/DivisaoSyncTests.swift` e
  `MigracaoV4Tests.swift`; o `FakeSyncAPI` guarda os dois campos (`PUT` da
  viagem sem a chave mantém o grupo; `PUT` do gasto com `null` apaga e sem
  a chave mantém). `responderSemDivisaoNemGrupo()` faz o servidor falso
  ignorar os dois campos e responder sem as chaves;
  `forcarParticipantesNaResposta(_:)` força o estado do grupo na resposta.

**Divisão nas telas** (plano "Dividir a viagem", tarefa das telas). Viagem
sem grupo fica igual: nenhuma seção nova no gasto, nenhum item novo no menu
e nada de `participantes` no envio.

- "Grupo" só na edição da viagem (`NewCicloView.secaoGrupo`), com o estado
  em `ViewModels/GrupoDaViagem.swift` (`EdicaoGrupo`): "Você" fixo + até 20
  nomes de até 40 letras, sem nome vazio ou repetido (nem "Você"). Nome
  novo ganha id `"p" + 8 hexadecimais`, que não muda ao renomear. Só sai
  quem não está em gasto vivo (`GrupoDaViagem.idsEmGasto`, relido na hora
  de tirar); um gasto vivo com divisão ilegível coloca o grupo inteiro
  nessa lista, porque não dá para saber quem ela cita. `paraSalvar` é
  `nil` sem mudança e `[]` quando todos saem.
  `editCiclo(participantes:)` grava pelo `definirParticipantes` e lança
  `ErroGrupoComGasto` antes de mexer no banco se alguém com gasto sairia.
  Grupo gravado numa forma que esta versão não lê
  (`GrupoDaViagem.grupoIlegivel`) não é editável.
- "Pagou" e "Dividir entre" (`ConfirmarGastoView.secaoDivisao`, também na
  edição) só com `GrupoDaViagem.participantes(ciclo) != nil`. Estado em
  `ViewModels/DivisaoNoLancamento.swift` (`EdicaoDivisao`), guardado em
  `RascunhoGasto.divisao`. Gasto novo: você pagou, partes iguais entre
  todos. Edição: abre a divisão guardada; sem divisão, "só seu". "Só seu"
  (você pagou e é o único marcado) salva sem divisão. Ir para "Valores"
  preenche as partes iguais. `podeSalvar` exige `divisaoConfere` (soma exata
  em reais, alguém marcado); o `salvar` também recusa com
  `ErroDivisaoNaoFecha`. Na edição, `mudancaNaDivisao` é `.manter` quando a
  divisão não mudou (o texto guardado não é reescrito), `.remover` ao virar
  "só seu" e `.definir` no resto. Divisão ilegível ou com alguém de fora do
  grupo: `divisaoIlegivel`, só um aviso, salva com `.manter`.
- "Dividir a viagem" (`Scenes/DividirViagemView.swift`, rota
  `.dividirViagem`) abre pelo menu "Ações da viagem" do
  `DetalheViagemView`, só em viagem com grupo; não pede assinatura (regra 8).
  `ModeloDividirViagem` (`ViewModels/DividirViagemViewModel.swift`) lê os
  gastos vivos de dias vivos no `.onAppear` e monta saldos, transferências e
  pendências como frases ("Ana recebe R$ 40,00", "Beto paga R$ 40,00 a
  você"); cada linha é um elemento do VoiceOver com a frase inteira. Gasto
  com divisão ilegível vira pendência (nunca "só do dono"). Com pendência, o
  acerto mostra só os outros gastos e o "Compartilhar" some; tocar na
  pendência abre o gasto.
- Testes em `SoftSpendTests/DivisaoNasTelasTests.swift` (estado puro) e
  `DividirViagemTelaTests.swift` (banco em memória, `RascunhoGasto` e
  `editCiclo`).

**Quem pagou (envio e leitura, V5; telas logo abaixo)**: a marca de pagamento
do gasto, chave `pago_por` do servidor (desde 21/12; contrato em
`docs/quem-pagou.md` do servidor). Não confundir com o `pago_por` de dentro
da `divisao`.

- `QuemPagou` (`Models/Enums/QuemPagouEnum.swift`): `proprio`, `empresa`,
  `adiantamento`, com o texto cru (`PROPRIO`, `EMPRESA`, `ADIANTAMENTO`) e
  os rótulos do relatório ("Do próprio bolso", "Cartão da empresa",
  "Adiantamento"). Sem marca = "Não informado". `QuemPagou(texto:)` devolve
  `nil` para valor desconhecido.
- Banco: `GastosDia.pagoPor` (texto, sempre um valor conhecido ou `nil`;
  leia pelo `@Transient quemPagou`) e `pagoPorMexido` (a pessoa mexeu e o
  envio ainda não levou a marca).
- Escrita: `createNewGasto(quemPagou:)`/`editGasto(quemPagou:)` recebem
  `MudancaNoQuemPagou`: `.manter` (padrão) não mexe em nada; `.definir(_:)`
  grava a marca (`nil` = "não informado") e liga `pagoPorMexido`, mesmo que
  a marca seja a mesma.
- Fio: o `POST` manda `pago_por` só com marca. O `PUT` só manda a chave com
  `pagoPorMexido` (`GastoUpdateRequest.enviarPagoPor`), com `null` quando a
  marca foi limpa; sem a chave o servidor mantém a dele (a posta em outro
  aparelho). Depois do `POST`/`PUT` aceito, `pagoPorMexido` volta a `false`
  se a `FotoGasto` (que inclui `pagoPor` e `pagoPorMexido`) ainda bate;
  marcar durante o envio deixa `.pending` e o próximo `PUT` leva a marca.
- Leitura: `GastosDiaResponse.pago_por` em três estados
  (`CampoDaResposta<String>`, `campoDeTexto`): sem a chave (ou com tipo
  errado) mantém a marca do aparelho (`pagoPorAusenteNaResposta`,
  `receberPagoPorDoServidor`), `null` tira, valor conhecido troca e valor
  desconhecido vira "não informado" — e não volta ao servidor, porque o
  `PUT` só manda a chave quando a pessoa mexe. Só entra sem alteração
  local, como o resto.
- "A reembolsar": `Services/ReembolsoDaViagem.swift` (`nonisolated`, só
  conta, `Decimal`) soma o `valor` em reais (nunca o `valorOriginal`) dos
  gastos `PROPRIO` vivos de dias vivos lançados pela conta logada. Calculado
  no aparelho, vale offline e com gasto não enviado; o `a_reembolsar` do
  servidor não é guardado. Sem log de título, valor ou marca.
- Testes em `SoftSpendTests/QuemPagouSyncTests.swift` (o `FakeSyncAPI`
  guarda o `pago_por`: `definirPagoPorNoServidor` põe a marca "de outro
  aparelho", `responderSemPagoPor` responde sem a chave),
  `ReembolsoDaViagemTests.swift` e `MigracaoV5Tests.swift`.

**Quem pagou nas telas** (textos iguais aos do Android, em
`Services/QuemPagouNaTela.swift`, sem log).

- `RascunhoGasto.quemPagou` (`nil` = "Não informado") e `quemPagouInicial`
  (a marca gravada na edição; `nil` no gasto novo e no "Lançar de novo", que
  não copia a marca). `mudancaNoQuemPagou` é `.manter` quando as duas são
  iguais (escolher a mesma opção não manda `pago_por`), senão
  `.definir(quemPagou)`; o `salvar` passa ao `createNewGasto`/`editGasto`.
- `ConfirmarGastoView.campoQuemPagou`: menu "Quem pagou" com "Não
  informado", "Do próprio bolso", "Cartão da empresa", "Adiantamento"
  (`QuemPagouNaTela.opcoes`), ajuda embaixo, VoiceOver "Quem pagou, OPÇÃO",
  alvo de 44 pt. Em todo gasto, com ou sem grupo. Apple Pay, "Lançar em …"
  da fila e "Importar fatura" seguem sem marca.
- `DetalheGastoView`: "Pago: RÓTULO" abaixo do valor; sem marca, nada. A
  linha do gasto nas listas não muda.
- Detalhe da viagem (`TodosGastosView(mostrarReembolso: true)`, só pelo
  `DetalheViagemView`): "A reembolsar: R$ X" no topo
  (`QuemPagouNaTela.textoReembolso`), só quando `ReembolsoDaViagem.temMarca`
  (algum gasto meu, vivo e de dia vivo, com marca); com marca e nenhum
  "próprio bolso" meu, R$ 0,00. Lê só as relações da viagem aberta, como as
  seções. Saldo, diária, teto e Início não mudam.
- Testes em `SoftSpendTests/QuemPagouTelaTests.swift`.

**Viagem compartilhada (dados, rede e sync; telas em outra tarefa)**.
Contrato do servidor: `docs/viagem-compartilhada.md` do
`SoftSpend.App.Backend` (depois da troca de `participantes` por `membros`
na resposta da viagem). Tipos em `Models/ViagemCompartilhada.swift`.

- Banco (V6): `CicloSoftex.papel` (`"dono"`/`"convidado"`, lido pelo
  `papelNaViagem`; texto desconhecido vira `dono`; `ehConvidado`),
  `CicloSoftex.membrosJSON` (lista `{id, username, papel, entrou_em}`, só
  leitura, lida pelo `membros` → `[MembroDaViagem]`) e
  `GastosDia.lancadoPor` (id da conta que lançou). **`membrosJSON` nunca é
  o `participantesJSON`** (o grupo "Dividir com amigos" do aparelho): um
  nunca mexe no outro. A viagem compartilhada fica no aparelho com o
  `userId` de quem está logado; o dono se distingue pelo `papel`.
- Leitura: `CicloResponse.papel` (`nil` = servidor antigo → `dono`) e
  `CicloResponse.membros` (`CampoDaResposta`; `null` e ausente querem dizer
  "não carregado" e mantêm o que o aparelho tem); `GastosDiaResponse.
  lancado_por` (ausente mantém, `null` tira). Papel, membros e quem lançou
  são só do servidor: entram pelo `receberCompartilhamentoDoServidor`/
  `receberLancadoPorDoServidor` mesmo com alteração local (o app nunca os
  envia). Gasto lançado por outra conta entra como qualquer outro.
- Lista: `fetchCicloResumo(…, compartilhadas: true)` (`ListasAPI`;
  `NetworkManager.urlResumoCiclos` monta a URL). O cursor `antes_de` e o
  `removerCiclosSumidos` não mudam: viagem de que a conta saiu (ou foi
  removida) some na leitura completa seguinte, se não tiver alteração
  local.
- Rede (`ViagemCompartilhadaAPI`, `NetworkManager`): `gerarConvite`
  (`POST /ciclos/{id}/convites` → `ConviteResponse`), `cancelarConvites`,
  `aceitarConvite(codigo:)` (devolve a viagem), `fetchMembros`
  (`GET /ciclos/{id}/participantes`) e `removerMembro`. O `SyncAPI` ganhou
  `fetchCicloById` (releitura da viagem).
- `PoliticaDeReenvio`: todo `403` da API (com `request_id`, como o 404 do
  T4) que não é `subscription_required` é `ClasseDoErro.semPermissao` ("Só quem criou a viagem pode fazer isso") e
  vira `Desfecho.desfeito` (`.synced`, sem `syncError`, sem prazo,
  `tentativas` como estava): não conta tentativa nem vira falha. Exceção:
  o `POST` de viagem nova segue como falha comum (não há convidado aí).
- `SyncActor`, convidado: o `PUT`/`DELETE` da viagem, o `POST` de dia e o
  `DELETE` de dia **nunca saem**. Edição da viagem: `desfazerEdicaoDaViagem`
  relê pelo `fetchCicloById` e volta os campos; dia novo sai do aparelho
  (`desfazerDiasDeConvidado`); dia ou viagem apagados voltam
  (`desfazerExclusao`, os gastos que saíram com o dia voltam ao total). O
  mesmo vale para o 403 vindo do servidor em qualquer dessas chamadas e
  no gasto (gasto novo sai; editado fica `.desfeito` até a próxima
  leitura). Fica o aviso "Só quem criou a viagem pode fazer isso." (uma vez
  por viagem e `sync`).
- 404 de gasto ou nota numa viagem de convidado: o `fetchCicloById`
  confirma (`saidaDaViagem`, uma pergunta por viagem e `sync`; sem
  resposta — rede, limite, troca de conta — o item espera 60 s, sem
  descarte e sem contar tentativa).
  404 da API = a conta saiu ou foi removida → a viagem inteira sai do
  aparelho (`descartarViagemDeQuemSaiu`) e fica "Você não participa mais
  desta viagem." com a contagem dos gastos que não tinham subido
  (`AvisoDaViagem.naoParticipaMais`); os outros itens dela na mesma etapa
  não são tocados (`viagensDescartadasNesteSync`). Viagem lida (só o dia foi
  apagado pelo dono) ou viagem do dono: a regra do T4 de sempre.
- Avisos para a tela: `CaixaDeAvisosDaViagem` (`AvisosDaViagem.shared`,
  `UserDefaults` por conta; `tirar(userId:)` mostra uma vez), injetável no
  `SyncActor` (`avisos:`) e no `CiclosViewModel` (`avisosDaViagem`). A
  exclusão de conta os apaga (`ApagarDadosLocais`).
- `CiclosViewModel`: `editCiclo`/`deleteCiclo` de convidado lançam
  `SoODonoPodeFazerIsso` antes de mexer no banco. `releerViagemAberta()`
  relê os dias da viagem aberta (o `MainView` chama ao voltar ao primeiro
  plano; a abertura já relê) — não há push. 404 da API nessa leitura numa
  viagem de convidado tira a viagem com o mesmo aviso
  (`sairDaViagemCompartilhada`).
- Testes: `SoftSpendTests/ViagemCompartilhadaSyncTests.swift` (extensão do
  `SyncActorTests`; `FakeSyncAPI.semearViagem`, `removerViagem`,
  `contaLogada`, 403 do convidado no servidor falso),
  `ViagemCompartilhadaListaTests.swift` (extensão do
  `CiclosViewModelTests`; `FakeListasAPI.compartilhadasChamados`) e
  `MigracaoV6Tests.swift`.

**Convidar e entrar com código (telas)**. Estado e frases em
`ViewModels/ConviteDaViagem.swift`; telas em `Scenes/ConviteView.swift`,
abertas por rota (`.convidar(UUID)`, `.entrarComCodigo`), não por folha — a
folha de planos do `MainView` precisa abrir por cima.

- "Convidar" (ícone na barra da `DetalheViagemView`) só com
  `ConviteDaViagem.podeConvidar` (papel `dono`, viagem não apagada). O
  convidado também não vê "Editar viagem"/"Excluir viagem" (nem o "Editar
  viagem" do Início).
- `ConvidarViewModel`: `abrir` só lê a viagem (a tela passa a busca local,
  `CiclosLocais.comIdOuErro`) e guarda o `backendId`; nunca chama o
  `POST /ciclos/{id}/convites` ao abrir — abrir de novo não pode cancelar
  sem aviso um código já enviado. Sem código, a tela mostra "Gerar um novo
  código cancela o anterior." acima do "Gerar código"; só esse botão (ou o
  "Gerar novo código" com código na tela) chama o `POST`. Convidado, viagem
  sem `backendId` e falha de leitura não chamam o servidor. "Gerar outro
  código" pede confirmação com a mesma frase; "Cancelar convite" é o
  `DELETE` (sem assinatura) e só aparece com código. O código só fica no
  `@Published` da tela: nunca é gravado nem vai para log.
- `EntrarComCodigoViewModel`: `editar` normaliza (`ConviteDaViagem.normalizar`:
  maiúsculas, sem espaço, até 8); `entrar(receber:)` chama o
  `POST /convites/aceitar` e passa a viagem a
  `CiclosViewModel.receberViagemDoConvite` (upsert de sempre, entra na
  lista, relê os dias antes de devolver). Quem já participa ou é dono
  recebe a viagem e ela abre sem erro. A viagem toma o lugar da tela do
  código na pilha (`MainView.abrir`).
- Erros (`ConviteDaViagem.classificar`, frases iguais às do Android): 400
  `invalid_invite_code` (e 422) → "Código inválido, vencido ou já usado.";
  409 `trip_full` → "Esta viagem já tem 5 convidados."; 403
  `subscription_required` → `tratarErroDeAcesso` (planos, sem frase); 429
  → a frase de `RedefinirSenhaViewModel.Texto.muitasTentativas`; sem
  internet (antes de chamar, ou `ErroDeConexao`) → "Sem conexão. Tente de
  novo quando voltar." Nada entra na fila de envio.
- Testes em `SoftSpendTests/ConviteDaViagemTests.swift`, com
  `SoftSpendTests/FakeConviteAPI.swift`.

**Participantes, sair e "lançado por" (telas)**. Regras e frases puras em
`Services/MembrosNaTela.swift`; rede em
`ViewModels/ParticipantesDaViagemViewModel.swift`. A lista sai dos `membros`
que já vêm na viagem; só o "Remover" relê a viagem depois do `DELETE`.
Viagem "compartilhada" = `membros` com pelo menos um convidado
(`MembrosNaTela.compartilhada`); a viagem só do dono (ou com `membros` não
carregado) não ganha nenhuma linha nem item de menu.

- "Quem está na viagem" (`Scenes/QuemEstaNaViagemView.swift`, rota
  `.quemEstaNaViagem(UUID)`, item do menu "Ações da viagem" só com
  `AcoesDaViagem.quemEsta`): `MembrosNaTela.linhas` põe o dono primeiro e
  os convidados por `entrou_em` (sem data por último; empate na ordem do
  servidor), com "Dono"/"Convidado" e o nome de usuário — o
  `MembroDaViagem` não tem e-mail. Para o dono, cada convidado tem
  "Remover", com a confirmação "Remover NOME da viagem?" + "Os gastos que
  a pessoa lançou ficam nela.". Quando o dono remove o último convidado com
  a tela aberta, `MembrosNaTela.lista` mantém o dono na lista e mostra "Só
  você está nesta viagem."; o cartão da lista de viagens volta a não mostrar
  "Compartilhada · N pessoas".
- Menu da viagem (`AcoesDaViagem`): o dono vê "Editar viagem"/"Excluir
  viagem" e nunca "Sair"; o convidado vê "Sair da viagem" no lugar (criar e
  apagar dia só existem pela edição das datas, então somem junto).
  Confirmação: "Você deixa de ver esta viagem. Os gastos que você lançou
  ficam nela.".
- "Remover" e "Sair" são o `DELETE /ciclos/{id}/participantes/{user_id}`
  (`ViagemCompartilhadaAPI.removerMembro`; sair = o próprio id). Sem fila:
  sem internet ficam desligados com "Precisa de conexão."
  (`AcoesDaViagem.ligada`/`motivoDesligada`, lido do `NetworkMonitor`) e o
  ViewModel recusa sem chamar nada. Sem `backendId` ou sem o id da conta
  logada (sessão sendo encerrada ou usuário ainda não lido), sair mostra
  "Não foi possível concluir agora. Tente de novo." sem chamar a rede e sem
  tirar a viagem do aparelho. 404 da API vale como feito (a pessoa já
  não estava). Remover tira a conta do `membrosJSON` guardado
  (`CicloSoftex.tirarMembro`, sem mexer no `syncStatus`) e depois relê a
  viagem pelo `GET /ciclos/{id}` (`ViagemCompartilhadaAPI.fetchCicloById`,
  aplicada por `CiclosViewModel.receberViagemRelida`): falha dessa
  releitura não vira erro na tela — só a falha do próprio `DELETE` mostra
  erro. Sair tira a viagem do aparelho (`CiclosViewModel.saiuDaViagem`:
  lista, viagem aberta, widget e lembretes pelo `salvarLocal`), sem o aviso
  "Você não participa mais".
- Sair com alteração da viagem ainda não enviada: o envio é tentado antes
  (`alteracoesAntesDeSair`, sync forçado com teto `tetoSyncAntesDeSair`, 20
  s; injetável em `sincronizarAntesDeSair`); se ainda sobrar, o
  `sair` devolve `.pendencias(n)` sem chamar o servidor e a tela pergunta
  "Sair assim mesmo?" (`mensagemPendenciasAoSair`).
- "Lançado por" (`MembrosNaTela.textoLancadoPor`, só no
  `DetalheGastoView`): "Lançado por você" quando `lancadoPor` é a conta
  logada (`CiclosViewModel.idDoUsuarioLogado`), "Lançado por NOME" pelo
  `membros`; nada sem `lancadoPor`, com conta que saiu (não está mais em
  `membros`) ou em viagem não compartilhada. A linha do gasto na lista não
  muda.
- Cartão da lista de viagens: "Compartilhada · N pessoas" (dono +
  convidados), pelo `ViagemObservada.pessoas`.
- "A reembolsar" soma só o que a conta logada lançou como "Do próprio
  bolso" (decisão de 29/12). `ReembolsoDaViagem.Item.deOutraPessoa` tira o
  gasto da soma e também impede que ele, sozinho, faça a linha aparecer.
  Com `lancadoPor` preenchido, o gasto é meu só quando o id é o
  `CicloSoftex.userId`; sem `lancadoPor` (ou com ele vazio), é meu quando
  ainda não tem `backendId` (só pode ter sido lançado neste aparelho) ou
  quando a viagem é da dona (`!ehConvidado`, gasto antigo). "Quem pagou" e
  o relatório do servidor não mudam.
- Testes em `SoftSpendTests/ParticipantesDaViagemTests.swift` e
  `SoftSpendTests/ReembolsoDaViagemTests.swift`.

### Hora do gasto vinda do servidor

Spec: `docs/hora-do-gasto.md` do `SoftSpend.App.Backend` (§2 e §5, decisões
3 e 6). O `criadoEm` do `GastosDia` e do `CicloSoftex` já era persistido:
**não há `@Model` novo nem V7** (só um `@Transient`, nunca gravado).

- Envio: `GastoCreateRequest.criado_em` e `CicloCreateRequest.criado_em`
  (`Date?`, ISO 8601 UTC sem fração pelo `DatasDaAPI.encoder()`) levam o
  `criadoEm` do aparelho em todo `POST` (inclusive o `recuperarBackendId`).
  No Apple Pay é o `recebidaEm` da compra. O `PUT` nunca leva a hora (os
  `UpdateRequest` não têm o campo).
- Leitura: `GastosDiaResponse.criado_em` e `CicloResponse.criado_em` lidos
  de texto por `KeyedDecodingContainer.dataFlexivel` (`DatasDaAPI.ler`):
  ausente, `null`, outro tipo ou ilegível viram `nil`, sem derrubar a lista.
  O modelo montado da resposta só troca o `criadoEm` quando a hora veio e a
  guarda em `criadoEmDoServidor` (`@Transient`).
- Upsert: `salvarOuAtualizarGastoLocal` e `aplicarUpsertCicloLocal` chamam
  `receberCriadoEmDoServidor(de:)` junto do `lancadoPor`/compartilhamento,
  **antes** da regra da alteração local: vale com `.pending`, sem mexer em
  `syncStatus`, título ou valor. Fica a mais antiga das duas horas
  (`HoraDoServidor.menor`, `Services/HoraDoServidor.swift`); sem hora do
  servidor fica a do aparelho. `FotoGasto`/`FotoCiclo` não olham a hora.
- A hora corrige o ano da viagem sem dias (`intervaloViagem` lê o
  `criadoEm`). Nenhum log leva hora, título ou valor.
- Testes em `SoftSpendTests/HoraDoServidorTests.swift`; o `FakeSyncAPI`
  guarda o `criado_em` do `POST` (`CicloRemoto`/`GastoRemoto.criadoEm`),
  devolve na resposta e registra os pedidos de viagem (`pedidosCiclo`).

### Comparar viagens e sugestão de diária

`Services/ComparacaoViagens.swift` resume só viagens encerradas, não apagadas,
próprias (a viagem de convidado mistura gastos de outras contas) e com gasto
vivo (máx. 10, da que terminou por último; desempate pelo
`cicloId`). Total, média e categorias seguem a regra 7: em viagem com grupo
entra só a parte de "eu" (`parteDoDonoPorGasto`, a mesma conta do
`DiaResumo.gasto`; sem grupo, sem divisão, divisão ilegível ou a refazer
conta o valor inteiro). `sugestaoDiaria` é a mediana da média por dia das até
5 mais recentes, para cima no múltiplo de R$ 5, e só existe com 2+ viagens.
Antes da conta, `ComparacaoViagens.viagemIncompletaParaComparacao` tira a
viagem encerrada cuja soma integral dos gastos vivos no aparelho não bate com
o `gasto_total` gravado — a leitura está incompleta e distorceria a média.
A soma é a mesma do `ResumoViagem` (gastos não apagados de dias não apagados);
gasto local ainda não enviado já entrou no `gasto_total`, então não vira
divergência. A tela "Comparar viagens" usa esta mesma função.

- Rota `.compararViagens` em `SubViews/Rota.swift`, montada no
  `DestinoRota` do `MainView`. O botão "Comparar" fica no topo de
  `ViagensView`. A ação é de assinante: o toque passa por `exigirAcesso()` e a rota também
  é barrada em `permiteAbrir` — sem acesso a tela não abre e os planos abrem.
- `Scenes/CompararViagensView.swift` usa Swift Charts: uma barra empilhada
  por viagem (máximo 10, da mais recente), segmentos por categoria nas cores
  `cat-*`, rolagem horizontal, tabela com dias/total/média/dias acima e toque
  na barra ou na linha destacando a viagem (as outras a 40%). O índice da
  barra tocada é a função pura `ModeloComparacaoViagens.indiceDaBarra`; a
  largura por barra e a altura usam `@ScaledMetric`. As porcentagens dividem
  pela soma das partes positivas, não pelo total líquido, para um estorno não
  inflar a pilha. Na tabela, o título quebra em até 2 linhas e a média quebra
  linha sem encolher; nos tamanhos de acessibilidade
  (`ModeloComparacaoViagens.empilharLinha`), o total vai para baixo do título
  e a média para baixo dos dias, tudo à esquerda. A frase única do VoiceOver
  (`descricaoAcessivel`) tem total e média; o gráfico fica escondido da
  acessibilidade para não ler segmento por segmento.
- A leitura é só local e acontece no `.task` da tela com
  `CiclosLocais.vivosOuErro` — nunca no `body` e nunca `allCiclos` (que é
  paginado). Erro do banco vira a mensagem "Não foi possível ler suas
  viagens agora. Tente de novo." com retry, não uma lista vazia.
- O modelo testável está em `ViewModels/ComparacaoViagensViewModel.swift`.
  `ModeloComparacaoViagens.montar` aplica a regra de gastos completos acima
  antes de `ComparacaoViagens.comparar` e mostra a contagem das viagens que
  ficaram de fora no topo.
- As porcentagens por categoria usam maior resto em inteiros
  (`ModeloComparacaoViagens.porcentagens`) e somam 100; o desempate é
  determinístico. Estado vazio: "Compare suas viagens" + "Encerre pelo
  menos 2 viagens com gastos para ver uma ao lado da outra." + "Ver viagens".
- Testes da tela em `SoftSpendTests/ComparacaoViagensTelaTests.swift`; o
  bloqueio entra em `BloqueiosAssinaturaTests.swift`.

Na Nova viagem (só criar), `ViewModels/SugestaoDiariaNovaViagem.swift` guarda
o estado da linha "Nas suas últimas viagens: R$ 175 por dia" + "Usar",
calculada uma vez no `.task` do `NewCicloView` com `CiclosLocais.vivosOuErro`
(sem recair no `vivos`, que engole erro). Erro de leitura ou menos de 2
viagens só escondem a linha. Ela também some com a diária preenchida e, depois
do "Usar", não volta. Nada é preenchido sozinho; "Usar" passa pela
`editarDiaria` (por isso mudar as datas refaz o total) e nunca sobrescreve
diária digitada. O botão tem alvo de 44 pt
(`SugestaoDiariaNovaViagem.alvoToqueBotaoUsar`). Testes em
`SoftSpendTests/SugestaoDiariaNovaViagemTests.swift`.


### ComprovanteCrypto

`GastosDia.comprovanteData` é uma propriedade `@Transient` de só leitura que
decripta sob demanda usando `ComprovanteCrypto` (CryptoKit AES-GCM). Os bytes
criptografados ficam em `comprovanteDataCriptografado`. A chave simétrica de
256 bits é armazenada no Keychain com
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.

A escrita passa por métodos, não por setter: `gravarComprovante(_:)` lança
`ComprovanteCryptoError` quando a chave não está acessível (quem chama avisa a
tela — o setter antigo apagava a nota guardada e só logava) e
`removerComprovante()` limpa o campo sem passar pela cifra.

`ComprovanteCrypto` é `nonisolated` porque é acessado de `GastosDia` (que é
`nonisolated`).

**A chave nunca é trocada por erro passageiro.** O acesso ao Keychain fica atrás
do protocolo `ArmazemDeChave` (`nonisolated`, `Sendable`): `buscar()` devolve
`.achou(Data)`, `.naoExiste` (`errSecItemNotFound`) ou `.indisponivel(OSStatus)`
(qualquer outro status, ex. `errSecInteractionNotAllowed` com o iPhone trancado),
e `adicionar(_:)` só faz `SecItemAdd`. `ComprovanteCrypto.init(armazem:)`;
`shared` usa `ArmazemDeChaveKeychain`.

- Chave nova só em `.naoExiste`. `.indisponivel` lança `keyNotAvailable` —
  criar outra deixaria todas as notas guardadas ilegíveis para sempre.
- Nunca `SecItemDelete`. `errSecDuplicateItem` no add (outra chamada criou
  antes) relê e usa a chave que está lá.
- `GastosDia.lerComprovante(crypto:)` lança só erro de chave
  (`keyNotAvailable`/`invalidKeySize`) e devolve `nil` (com log) quando os bytes
  não abrem com a chave atual. O getter `comprovanteData` continua devolvendo
  `nil` nos dois casos.
- O `concluirGasto` decide pelo campo cifrado
  (`comprovanteDataCriptografado != nil || comprovanteParaRemover` segura o
  gasto), sem decifrar.
- Testes em `SoftSpendTests/ComprovanteCryptoTests.swift`, com
  `ArmazemDeChaveFalso` (em memória; `indisponivel` simula o iPhone trancado).

### Apple Pay (atalho "Registrar gasto")

Spec: `docs/cartao-sem-open-finance.md` §1 (partes A e B implementadas).

- `Intents/RegistrarGastoIntent.swift` — App Intent com
  `openAppWhenRun = false`; roda `@MainActor` no `mainContext` do
  `BancoLocal.container` (o mesmo do app) e só chama a regra. Responde com um
  `IntentDialog` curto que o Atalhos mostra como confirmação.
- `Intents/SoftSpendAtalhos.swift` — `AppShortcutsProvider` com frases em
  português contendo `\(.applicationName)` (exigência da Apple).
- `Services/RegistroApplePay.swift` — regra pura (recebe `ModelContext`,
  `userId`, `agora`, `calendario`, fila, cartoes e `avisar`): filtro por cartão
  (`CartoesApplePay.registrarChegada` — todo nome que chega entra na lista,
  desligado devolve `.ignoradoCartaoDesligado` antes de gravar ou ir para a
  fila), parse do valor (`ValorDaCompra`), categoria por
  `InterpretadorComprovante.inferirCategoria`, dia de hoje da viagem aberta
  (em sobreposição, primeiro a que não é de convidado; no mesmo papel, a que
  começou antes), duplicata em janela
  deslizante de 60 s (mesmo valor + estabelecimento normalizado, em gasto
  vivo **ou** item da fila). Sem viagem/dia de hoje, vai para a fila.
  No `.gravado`, depois do `save`, chama `avisar` — o padrão é
  `AvisoDiaria.verificar(..., podePedirPermissao: false)`, que só notifica
  quando a permissão já foi concedida e nunca abre o pedido do sistema sem
  tela. A chave do aviso só é gravada quando ele teve caminho para sair
  (permissão válida e agendamento feito, ou permissão negada por escolha da
  pessoa); se ela ainda não foi perguntada, a chave não é gravada e o próximo
  lançamento com tela pode perguntar e avisar. `chavesEmAgendamento` evita
  duplicar o aviso entre o lançamento e a resposta assíncrona da permissão.
  A central de notificações entra pela porta injetável `CentralDeAvisos`
  (`Services/CentralDeAvisos.swift`; a real é `CentralDeAvisosDoSistema`),
  como a `CentralDeLembretes` do lembrete; os caminhos ponta a ponta estão em
  `SoftSpendTests/AvisoDiariaAgendaTests.swift`.
  Fila, duplicata, cartão desligado e recusas não avisam.
- `Services/UsuarioSalvo.swift` — `userId` lido do `user_data` do
  `UserDefaults` **sem Keychain**: a ação pode rodar com o iPhone trancado e o
  token é `WhenUnlockedThisDeviceOnly`. Sem `user_data`, recusa
  `.semUsuario`. Se o app acordou travado, o `AuthService` nasce sem token; o
  `SoftexVamoApp` repete `checkAuthentication()` quando a cena fica `.active`
  com `isAuthenticated == false` (só lê, nunca apaga).
- `Services/ArquivoDeLista.swift` — regras compartilhadas dos JSON pequenos
  fora do SwiftData (fila e cartões do Apple Pay): arquivo ausente lê vazio;
  corrompido vai para `.corrompido-<data>-<uuid>` (`QuarentenaArquivo`, nome
  único mesmo no mesmo segundo; a poda deixa só as 5 cópias mais novas) em vez
  de ser sobrescrito — e se o move falhar, lança para não gravar por cima;
  arquivo que existe mas não lê (permissão, I/O) também lança, porque ler como
  vazio deixaria a próxima gravação apagar os itens de todos. Gravação é
  atômica e ler+regravar é serializado por `comTrava` (`NSLock`). Os logs não
  levam valor, nome de loja ou de cartão.
- `Services/ComprasAguardandoViagem.swift` — fila "sem viagem" em JSON
  (`Application Support/compras-apple-pay.json`, teto de 50 por usuário, fora
  do SwiftData de propósito: nenhum `@Model` novo, sem V2), usando
  `ArquivoDeLista`. `adicionar` **lança** quando a leitura ou a gravação falha
  (o `registrar` propaga e a ação responde "lance no app"), enquanto `remover`
  só loga e deixa o item.
- `Services/CartoesApplePay.swift` — cartões que já chegaram pela ação, em
  JSON (`Application Support/cartoes-apple-pay.json`, por usuário), usando o
  mesmo `ArquivoDeLista`. O nome é o `cartao` do intent aparado; sem
  nome vira `"Cartão sem nome"` (`nomePadrao`). `registrarChegada` cria o
  cartão **ligado**, atualiza `vistoEm` e devolve `ligado`; **lança** em
  falha de leitura/gravação (sem a lista não dá para saber se está ligado).
  `definirLigado` devolve `true` só quando grava; falha de leitura ou de
  gravação, ou cartão fora da lista, devolve `false` e só loga. No Perfil, a
  seção "Cartões do Apple Pay" lista os cartões com uma chave cada
  (`recarregarCartoes` no `onAppear`); com `false`, o rodapé vira "Não foi
  possível salvar a escolha deste cartão. Tente de novo." em `Tema.estouro`,
  falado pelo VoiceOver, e a frase some no próximo toque que salvar e ao
  reabrir o Perfil. Desligar não apaga gastos já lançados.
- Aviso da fila no `InicioView` (`AlertaPendencia` com `textoComprasApplePay`,
  lido por `recarregarFila` no `task(id: hoje)`) e folha
  `Scenes/ComprasSemViagemView.swift`: cada item mostra estabelecimento,
  valor, cartão e data, com "Lançar em …" (destino por
  `RegistroApplePay.destinosDaFila` — função pura que recebe a busca; a folha
  passa `CiclosLocais.vivosOuErro` num fetch só por render e filtra em
  memória, porque `allCiclos` pode ainda não ter carregado) e "Descartar"
  (pede `.confirmationDialog` com `presenting:` — a compra some para sempre).
  Erro ao ler as viagens não vira lista vazia: a folha mostra no topo "Não
  foi possível ler suas viagens agora. Tente de novo." e nenhum cartão mostra
  "Lançar em …" nem "Crie a viagem desta data para lançar". Sem viagem para
  a data (leitura boa), só "Descartar" e o texto "Crie a viagem desta data
  para lançar". `lancar` só grava se o `id` ainda estiver na fila (toque
  duplo vira no-op). Dia ou viagem de destino com `deletadoEm` lança
  `DiaApagado` antes de tirar o item da fila — a compra continua lá e a folha
  mostra a frase. No caminho gravável, tira o item da fila **antes** do
  `save` e grava `criadoEm = recebidaEm`; se a remoção não regrava o arquivo,
  `ErroRegistro.filaIlegivel` sai antes de gravar, e a folha mostra "Não foi
  possível ler esta compra agora. Tente de novo." — sem recarregar a lista,
  para a compra não sumir como se tivesse sido lançada. Se o `save` falha, a
  compra volta para a fila antes de o erro subir, e o gasto que ficou
  pendente no contexto é descartado para não subir num `save` posterior.
  O `CiclosLocais.vivos` segue trocando falha por lista vazia para o
  registro do Apple Pay guardar a compra na fila.
- `Scenes/ComoLigarApplePayView.swift` — tela de ajuda na seção Preferências
  de `PerfilView` (linha "Apple Pay (atalho)"); a automação é criada pelo
  usuário no app Atalhos (a Apple não permite criar pelo app). O passo a
  passo ensina a marcar, em **Cartões**, só os cartões que devem entrar —
  com "Qualquer cartão", todas as compras entram.

### Painel do widget "quanto posso gastar hoje"

- `Compartilhado/PainelHoje.swift` (só Foundation, tipos `nonisolated`,
  compila também no widget): resumo `Codable` gravado no `UserDefaults` do
  App Group `group.br.com.softspend.app` (chave `painelHoje`) — o banco
  SwiftData fica fora do grupo, por isso o resumo vai por defaults.
  `gravar` devolve `true` só na mudança. `ViagemPainel` é a forma comum da
  viagem (cicloId, cidade, diária e dias); o painel guarda a atual nos campos
  de sempre e pode guardar `proxima` (opcional: JSON antigo sem a chave lê
  `nil`, sem subir a `versao`). `vigente(em:calendario:)` devolve a atual ou,
  depois do último dia dela, a próxima; `situacao(em:calendario:)` acha hoje
  pela data em que o instante cai no fuso do `calendario` (sem padrão;
  `DiaCivil`, que também compila no widget).
- `Services/PainelHojeApp.swift` (só app): `montar` usa `cicloDoInicio` +
  `ResumoViagem` e preenche `proxima` com a viagem viva do mesmo usuário mais
  próxima que começa depois do fim da atual, em até 2 dias; `atualizar` grava
  (ou apaga, sem viagem) e chama
  `WidgetCenter.reloadTimelines(ofKind: "SoftSpendHoje")` só na mudança.
- `atualizar` é chamado depois do save em `CiclosViewModel.salvarLocal` (e
  no de `createNewGasto`/`editGasto`/`deleteGasto`), no
  fim da leitura do servidor em `loadCiclos`, ao gravar o gasto do atalho
  (`RegistroApplePay.registrar`) e no `scenePhase == .background` do
  `MainView`. No background a leitura é feita de novo no banco
  (`PainelHojeApp.atualizar(contexto:)`, pela consulta compartilhada
  `CiclosLocais.vivosOuErro`) — nunca `viewModel.allCiclos`, que pode estar
  vazia ou ter só a primeira página. Se a leitura falha, o resumo gravado
  fica como estava: nada é gravado nem apagado, o widget não recarrega e o
  log leva só o tipo do erro; uma leitura boa e vazia continua apagando.
  Com o banco só em memória (`BancoLocal.semEspacoNoDisco`, parâmetro
  `soEmMemoria` das duas `atualizar`) e o bloqueio desligado, nada é lido,
  gravado nem apagado e o retorno é `false` — a lista vazia desse banco não
  significa "sem viagem", então o último resumo bom fica no widget. Com
  "Bloquear o app" ligado o resumo sai como sempre. A mesma regra de falha
  de leitura vale para a leitura única do painel e dos lembretes no
  `CiclosViewModel.atualizarDepoisDeGravar` e no `RegistroApplePay.registrar`.
  `ApagarDadosLocais.apagar` limpa a chave na exclusão de conta e
  `AuthService.logout` chama `PainelHojeApp.apagar` em toda saída de sessão
  (esse `apagar` não muda).
- O App Group ainda não existe no provisioning — sem ele,
  `UserDefaults(suiteName:)` cai no `.standard` (fallback já embutido).
  Testes em `SoftSpendTests/PainelHojeTests.swift`.

### Atalho da Siri "Quanto posso gastar hoje"

- `Services/RespostaQuantoPosso.swift` (só Foundation, `nonisolated`) monta a
  frase a partir do `ConteudoWidget` (`PainelHoje.conteudoDoWidget`, a única
  leitura permitida com o bloqueio ligado): `.bloqueado` cai em
  `RespostaQuantoPosso.bloqueado` ("Abra o SoftSpend para ver o saldo de
  hoje."), sem cidade, dia nem valor; `.semViagem` cai na neutra "Não achei
  uma viagem em andamento. Abra o SoftSpend." Com `.painel`, só responde se
  `painel.userId` for o usuário salvo; resumo de conta diferente também cai
  na neutra. Usa `painel.vigente(em:calendario:)` — depois do último dia da
  viagem atual, a `proxima` gravada — e dele tira cidade, diária e situação,
  com `nomeCidade` e `formatarBRL`.
- `Intents/QuantoPossoGastarIntent.swift` só lê
  `PainelHoje.conteudoDoWidget(de: PainelHojeApp.userDefaults)` e
  `UsuarioSalvo.id()`, passa `DiaDoCalendario.calendarioDoAparelho()` e
  devolve `.result(dialog:)`; não abre o app, o banco, o cofre nem chama rede
  ou sync. `SoftSpendAtalhos` expõe esse segundo atalho ("Quanto posso gastar
  hoje", "Quanto sobra da diária", "Saldo de hoje", ícone `banknote`) e o de
  "Registrar gasto" fica igual.
- Testes em `SoftSpendTests/RespostaQuantoPossoTests.swift` (calendário com
  fuso fixo).

### Lembrete de fim do dia (dia de viagem sem gasto)

- `Services/LembreteFimDoDia.swift`: só a conta (`planejar`), sem
  `UserNotifications`. Um lembrete às 20h por noite da viagem do início
  (`cicloDoInicio`, estado `.durante`), de hoje até 14 dias, só em dia sem
  gasto vivo; `id` = `"lembrete-<cicloId>-yyyy-MM-dd"`, sempre gregoriano.
  O `quando` é o instante das 20h convertido para os componentes do próprio
  `calendario` (com `era`, sem `timeZone`; no gregoriano sem `era`), para o
  gatilho ler o ano certo no calendário budista ou japonês. Testes em
  `LembreteFimDoDiaTests.swift`.
- `Services/CentralDeLembretes.swift`: protocolo `CentralDeLembretes`
  (`idsPendentes`, `adicionar`, `remover(ids:)`, `removerEntregues`,
  `permissao`, `pedirPermissao`) e a real `CentralDeLembretesDoSistema`
  (`UNCalendarNotificationTrigger` com `DateComponents` sem `timeZone`, sem
  `repeats`; mesmo `id` substitui — as 20h seguem o fuso do iPhone).
- `Services/LembreteFimDoDiaApp.swift`: `replanejar(ciclos:userId:agora:)`
  sai sem mexer com `BancoLocal.soEmMemoria`; com a chave
  `lembreteFimDoDiaAtivo` desligada, `userId` vazio ou permissão que não é
  `.permitida`, só remove; senão tira os `lembrete-` fora do plano e agenda
  os planejados. Só mexe em ids com o prefixo `lembrete-` — os avisos de
  diária (`80-`/`passou-`) nunca saem. `replanejar` **nunca pede** a
  permissão. Cada chamada entra numa fila (espera a anterior). Com
  "Bloquear o app" ligado, o título sai sem a cidade (`tituloBloqueado`).
- As viagens vêm **sempre do banco**: `replanejar(contexto:)` usa
  `CiclosLocais.vivosOuErro` e, se a leitura falha, não mexe (lista vazia
  por erro apagaria os lembretes certos); o log leva só o tipo do erro.
  Nunca `viewModel.allCiclos`.
- Quem chama: `CiclosViewModel.atualizarDepoisDeGravar` (no `salvarLocal`
  e depois do save de `createNewGasto`, `editGasto` e `deleteGasto`, numa
  leitura só junto com o `PainelHojeApp`; costura `replanejarLembretes`),
  `RegistroApplePay.registrar` (costura `replanejarLembretes`), `MainView`
  (`onAppear`, `.active`, `.background` e `NSSystemTimeZoneDidChange`, que
  também recalcula o "agora" da tela), a chave do Perfil e o
  `BloqueioDoApp.aoMudarAtivo`.
- Toda saída de sessão (`AuthService.encerrarSessao`: sair, login ilegível,
  sessão recusada e a exclusão de conta) chama `apagarLembretes`
  (`removerTodos`, sem olhar chave nem espaço), `apagarAvisosDeDiaria`
  (`AvisoDiaria.removerDaCentral(central:)`, com a central do sistema por
  padrão: `removeAllDeliveredNotifications` tira todos os entregues do app;
  entre os pendentes, só os ids de `AvisoDiaria.ehIdDeAviso`, prefixos
  `80-`/`passou-`; as chaves `avisosDiariaEnviados` não mudam) e
  `apagarRelatoriosExportados` (`relatorio_*` da pasta temporária; falha só
  vai ao log, sem nome de arquivo) e `apagarCotacoes`
  (`GastoEmMoeda.apagarUltimasCotacoes`). `AuthService.deTeste()` deixa as
  quatro vazias.
- Permissão (regra 7), só em dois momentos: ligar a chave "Lembrete de fim
  do dia" do Perfil (`pedirPermissaoAoLigar`) e salvar um gasto numa viagem
  `.durante` no `ConfirmarGastoView` (`pedirPermissaoDepoisDoGasto`, chave
  ligada); os dois só pedem com `.naoPerguntada` e replanejam depois.
- O Perfil relê `CentralDeLembretesDoSistema.compartilhada.permissao()` no
  `.task`, ao voltar para `.active` e depois de mexer em "Avisos de diária"
  ou na chave do lembrete. `AvisoNotificacoesDesligadas.mostrar` só é verdade
  com `.negada` e uma das duas ligada; então a tela mostra "As notificações
  estão desligadas nos Ajustes do iPhone." e "Abrir Ajustes"
  (`UIApplication.openNotificationSettingsURLString`, alvo de 44 pt).
  `.naoPerguntada` não mostra, porque os fluxos da regra 7 ainda perguntam.
  Testes em `SoftSpendTests/AvisoNotificacoesDesligadasTests.swift`.
- O `CiclosViewModel` lê o usuário por `lerUsuario` (padrão
  `AuthService.shared.currentUser`), injetável nos testes.
- Testes em `SoftSpendTests/LembreteFimDoDiaAgendaTests.swift`
  (`CentralDeLembretesFalsa`, `TarefasDeLembrete`) e em
  `SoftSpendTests/AvisoDiariaLimpezaTests.swift` (limpeza dos avisos na
  mesma central falsa).

### Bloqueio do app (Face ID, Touch ID ou código)

Spec: `docs/bloqueio-do-app.md` (a tabela de estados é a do Android, a mesma
linha a linha).

- `Services/EstadoDoBloqueio.swift`: máquina pura
  (`MaquinaDoBloqueio.transicao`, `nonisolated`), um ramo por linha.
  `Services/BloqueioDoApp.swift`: `BloqueioDoApp.shared` (`@MainActor`)
  traduz o `scenePhase` da raiz (`.active` = `comecou`, `.background` =
  `parou`; `.inactive` só mexe na cortina) e os pedidos ao `LAContext`
  (`Biometria`, `.deviceOwnerAuthentication`). Relógio `CLOCK_MONOTONIC`
  (conta com o iPhone dormindo) e consulta da trava do iPhone são injetados
  nos testes.
- Cortina: `CortinaNaCena` (`Scenes/BloqueioView.swift`) põe uma `UIWindow`
  em `.alert + 1` por cena — cobre folhas e alertas e a foto do seletor de
  apps. Não trocar por overlay na raiz (folhas ficariam por cima).
- A chave `bloqueioAtivo` mora no `UserDefaults` do App Group
  (`PainelHoje.chaveBloqueio`): ligada, o `PainelHojeApp.atualizar` apaga o
  resumo e o widget só pode ler `PainelHoje.conteudoDoWidget` (`.bloqueado`).
  O atalho da Siri lê o mesmo conteúdo e responde
  `RespostaQuantoPosso.bloqueado`.
  O atalho do Apple Pay grava mesmo assim, sem detalhes na resposta
  (`RegistrarGastoIntent.resposta`); avisos de diária sem valor nem cidade.
- Todo `logout` desliga (`AuthService.desligarBloqueio`). iPhone sem código
  não desliga a chave: `.semTrava` destranca só desta vez e, enquanto a
  consulta der `false`, nem a partida a frio nem a volta depois de 30 s
  trancam. Erro do pedido vai ao log só com tipo/domínio/código e não se
  confunde com cancelamento.
- Testes: `EstadoDoBloqueioTests` (um por linha) e `BloqueioDoAppTests`.

### Consentimento da leitura por IA

`Consentimento` (`Services/LancamentoGasto.swift`) guarda no `UserDefaults` a
escolha da leitura automática (`consentimentoLeituraAutomatica`, `nil` = ainda
não perguntado) e o aviso da primeira fatura (`consentimentoAvisoFatura`). Sem
`true`, foto ou PDF não sai para a IA. A escolha é por conta, não por
aparelho: toda saída de sessão (`AuthService.encerrarSessao`) chama
`apagarConsentimentosDeLeitura` → `Consentimento.apagar`, removendo só essas
duas chaves; as demais preferências ficam. O `init` do `AuthService` recebe
`defaultsDeConsentimento` (padrão `.standard`), para o teste usar uma suíte
isolada; o mesmo defaults monta a costura `apagarCotacoes` da saída de
sessão. `AuthService.deTeste` e o serviço dos testes de exclusão deixam as
duas costuras vazias; o caminho real é coberto em
`ConsentimentoTests.logoutApagaLeituraEAvisoSemTocarNoResto` e
`ConsentimentoTests.logoutApagaCotacoesSemTocarNoResto`.

### Assinatura no app (I1, StoreKit 2)

Spec: `docs/assinatura.md` §3.2. O servidor é a única autoridade sobre o
acesso (`tem_acesso` do `GET /api/assinatura`); o estado do StoreKit nunca
libera recurso.

- `Services/LojaAssinatura.swift` é o **único** arquivo que importa StoreKit.
  Define o `LojaAssinaturaProtocolo` (`@MainActor`) e os tipos simples
  (`PlanoLoja`, `OfertaGratis`, `TransacaoLoja`, `ResultadoCompraLoja`),
  `LojaAppStore` (implementação real) e `View.gerenciarAssinatura(isPresented:)`
  (folha da App Store, para as telas não importarem StoreKit). Produtos em
  `ProdutoAssinatura` (`br.com.softspend.app.assinatura.mensal`/`.anual`).
- `ViewModels/AssinaturaViewModel.swift` (`.shared`) tem a regra: compra com
  `appAccountToken` = `app_account_token` do servidor; `finish()` só depois de
  `POST /api/assinatura/transacoes` aceitar; servidor fora deixa a transação
  sem `finish()` ("confirmando com o servidor…"); `409` ou token de outra conta
  não finaliza nem repete na sessão. Depois de compra/restauração aceita:
  `GET /api/assinatura` de novo e `SyncManager.sync(forcar: true)`. Sem
  `isAuthenticated`, nada vai ao servidor. O ViewModel guarda o `userId` dono
  do `estado`: o corpo de uma resposta que voltou depois da troca de conta não
  é gravado, e `comprar` relê o estado quando o guardado não é da conta logada.
- A cena raiz (`SoftexVamoApp`) chama `iniciar()` (ouve `Transaction.updates`
  e reenvia `Transaction.unfinished`), `trocouUsuario()` na troca de conta e
  `voltouAoPrimeiroPlano()` (estado + reenvio das compras pendentes) ao
  voltar para o primeiro plano.
- `Scenes/PlanosAssinaturaView.swift`: preço e duração do teste vêm da App
  Store (semanas viram dias: "2 semanas" aparece "14 dias"). Termos e
  Privacidade em `LinksLegais` (páginas servidas pelo nginx a partir de
  `deploy/site/`; `LinksLegaisTests` confere os caminhos). Entrada sempre
  disponível no Perfil (seção "Assinatura"), mesmo com o bloqueio desligado.
- `AssinaturaResponse.expira_em` tem decodificação própria (UTC sem fuso, com
  microssegundos, vira `nil` se ilegível).
- Testes: `SoftSpendTests/AssinaturaLojaTests.swift` com
  `FakeLojaAssinatura`/`FakeAssinaturaAPI`. Compra real só no Mac/TestFlight.

### Bloqueios da assinatura (I2b, §3.5)

Cinco ações pedem acesso: nova viagem, comparar viagens, ler comprovante com
IA, exportar e importar fatura. Ver/editar gastos, lançar manual, editar
viagem, sair e excluir a conta ficam livres.

- A porta é `AssinaturaViewModel.exigirAcesso()`: `false` só com
  `tem_acesso == false` conhecido — abre os planos (`planosAbertos`) e a ação
  não roda. Estado desconhecido (sem internet, rota ainda fora) deixa passar:
  quem decide no envio é o servidor. `permiteAbrir(_ rota:)` aplica isso a
  `.novaViagem` e `.compararViagens` no `MainView.abrir`; `tratarErroDeAcesso(_)` reconhece o 403
  `subscription_required` direto (`APIError.assinaturaNecessaria`) e abre os
  planos em vez de "Erro no servidor" — sem logout nem retry de token.
- Cada gatilho recebe o `AssinaturaViewModel` por parâmetro (padrão
  `.shared`), e a rede por costura injetável (`lerLocal`/`extrair` no
  `LeituraComprovante.ler`, `exportarRemoto` no `CiclosViewModel`,
  `api: FaturaAPI` no `ImportarFaturaViewModel`) — os testes provam que sem
  acesso nenhuma chamada sai.
- `exportarCiclo` devolve `ResultadoExportacao`: `.bloqueado` = planos
  abriram, não erro; `.pendencias(n)` = n dias/gastos ainda não enviados
  ficariam fora do relatório (montado pelo servidor) e a FecharViagemView
  pergunta "gerar assim mesmo" (`aceitarPendencias: true` exporta direto);
  `.arquivo(URL)` = gerado. Com alteração na viagem
  (`temAlteracaoNaViagem` ou `backendId == nil`), um sync forçado com teto
  roda antes (`sincronizarAntesDeExportar` + `tetoSyncExportacao`, 20 s).
  A viagem entra por parâmetro (`exportarCiclo(ciclo:...)`), passada pela
  tela, e todas as leituras são só dela — nunca do `atualCiclo`, que a
  releitura depois de um envio pode trocar no meio da espera. `ler()` da
  fatura bloqueada volta para `.escolhendo`.
- `MainView` mostra a faixa (`assinatura.textoFaixa`: "Seu pagamento falhou…"
  em `grace`/`billing_retry`, "Teste grátis até DD/MM" em `trial`) sobre a
  barra de abas e apresenta `PlanosAssinaturaView` em folha ligada a
  `planosAbertos` — abre por cima inclusive das capas de lançar gasto e de
  importar fatura.
- Testes: `SoftSpendTests/BloqueiosAssinaturaTests.swift` (`Fabrica` monta o
  VM com `FakeLojaAssinatura`/`FakeAssinaturaAPI`).

### Exclusão de conta (marcador de limpeza pendente)

Spec: `docs/exclusao-de-conta.md`.

- `LimpezasDeContaPendentes` (`UserDefaults`) guarda por `userId`
  `aguardandoServidor` (gravado **antes** do `DELETE /auth/conta`, com a
  hora em `marcadoEmMs`; sem ele o DELETE não sai) ou `confirmada`. Vira
  `confirmada` só no 2xx do DELETE ou no `AuthService.logoutPorSessaoRecusada`
  dentro de 24 h da gravação do marcador (o servidor recusou o refresh com
  401/403 — `refreshRecusadoPeloServidor`; o `NetworkManager.shared` liga
  esse caminho em `aoRecusarSessao`, os managers de teste caem no
  `aoDeslogar`). Marcador sem hora ou mais velho que 24 h não confirma: a
  recusa pode ser de uma conta viva cujo DELETE falhou por rede semanas antes,
  então ele sai sem apagar. **Logout comum nunca confirma**: "Sair", refresh
  por rede e login ilegível tiram o marcador sem apagar. Também sai no 4xx do DELETE
  (exceto 404/408), no login da mesma conta, num refresh aceito que começou
  depois do fim do DELETE (`aoRenovarSessao` → `sessaoRenovada`; um 2xx
  comum não prova que a conta existe) e quando a limpeza termina.
- Refresh aceito: o `TokenRefresher` lê o instante antes de enviar o
  `/auth/refresh` no relógio monotônico (`relogio` do `init` do
  `NetworkManager`, ms) e o `AuthService` compara com o fim do DELETE no
  mesmo relógio (`init(limpezasPendentes:relogio:)`). Só tira o marcador
  `aguardandoServidor` da conta logada, sem DELETE em voo e com o refresh
  começado depois (empate não conta). `confirmada` nunca sai por aqui.
- O `AuthService` recebe `limpezasPendentes` no `init`, **sem padrão**
  (app: `.shared`; testes: `AuthService.deTeste()` /
  `LimpezasDeContaPendentes.emMemoria()`, em `SoftSpendTests/MarcadoresEmMemoria.swift`).
  O armazenamento fica atrás de `ArmazemDeMarcadores` (`UserDefaults` no app).
- Entrada ilegível no marcador não some: a leitura a ignora (log só com a
  quantidade, sem o `userId`, uma vez por execução) e gravar/remover outra
  conta a mantém como estava. Valor inteiro que não é dicionário vai para
  `limpezas_de_conta_pendentes.ilegivel`, sem sobrescrever; se não dá para
  guardá-lo à parte, a gravação não acontece e o log registra isso.
- `AuthService.retomarLimpezasPendentes()` roda em todo `logout` e sempre
  que a cena fica `.active`; nunca apaga a conta logada.
- `ApagarDadosLocais.apagar` é idempotente e lança em qualquer falha
  (inclusive `removerTodos` da fila/cartões e sobra no banco depois do
  `save`); apaga também os `relatorio_*` da pasta temporária. Banco só em
  memória lança `bancoSoEmMemoria`. Cada etapa (`Etapa`: banco, fila,
  cartões, cópias `.corrompido-*` de cada lista, backups do banco,
  relatórios) roda mesmo se outra falhar; no fim, qualquer falha vira
  `FalhaNaLimpeza` com as `etapas` (`removerItem` é a costura de teste). O
  `retomarLimpezasPendentes` loga como `fault` e, com a sessão fechada,
  mostra `mensagemLimpezaIncompleta` na tela de entrada.
- **Exceção à quarentena**: a mesma limpeza apaga as cópias de quarentena
  inteiras — as pastas `softspend-backup-*` (`BancoLocal.prefixoBackup`) e os
  `*.corrompido-*` da fila e dos cartões (`QuarentenaArquivo.prefixoDasCopias`)
  —, mesmo misturando outras contas: o app nunca as lê e o sincronizado das
  outras contas está no servidor. Só com a exclusão `confirmada`; cópia que
  não sai faz a limpeza falhar e o marcador fica. Os arquivos ativos não são
  tocados. Fora daqui, a quarentena continua sem apagar nada.
- Testes em `SoftSpendTests/ExclusaoDeContaPendenteTests.swift`.

### Pegadinhas SwiftData / SwiftUI (crashes conhecidos)

Estas armadilhas já causaram crashes em produção e foram corrigidas. Mantenha
estas regras ao modificar o código:

1. **`@Transient` em `#Predicate` é fatal error em runtime.**
   `#Predicate` é traduzido em SQL pelo SwiftData e só pode referenciar
   propriedades persistidas (colunas reais da tabela). Usar uma propriedade
   `@Transient` (como `comprovanteData`, `syncStatus`, `diaId`, `temComprovante`)
   dentro de `FetchDescriptor(predicate:)` causa:

   ```
   Fatal error: Couldn't find \GastosDia.comprovanteData on GastosDia
   with fields [...]
   ```

   **Regra**: no `#Predicate`, use sempre a propriedade persistida
   (`comprovanteDataCriptografado`, `syncStatusRaw`). O filtro pela propriedade
   `@Transient` deve ser feito em memória, **depois** do `fetch`.

2. **Mutar `@Model` durante o body da view causa loop infinito de observação.**
   `@Model` é observado pelo SwiftUI. Se uma computed property chamada durante
   o `body` muta o modelo, o SwiftUI detecta a mudança → re-renderiza → chama a
   computed property de novo → muta de novo → crash/freeze.

   **Caso concreto** (visual antigo, já removido): um ViewModel fazia
   `diaFiltrado.gastos = gastosQueBatem` (mutava o `@Model` durante o body).
   Foi corrigido com um struct imutável que envolvia o dia e os gastos
   filtrados sem mutar o modelo.

   **Regra**: computed properties de ViewModel chamadas em `body` nunca devem
   mutar `@Model`. Se precisar de dados filtrados, retorne um struct value type.

3. **Não fazer append manual em relacionamentos inversos.**
   `GastosDia(dia: dia)` já seta `novoGasto.dia = dia`. Após
   `modelContext.insert(novoGasto)`, SwiftData estabelece a relação inversa
   automaticamente — `dia.gastos` já contém o gasto. Fazer
   `dia.gastos.append(novoGasto)` manualmente cria uma **duplicata** na relação,
   que causa crash de integridade quando o `SyncActor` faz merge do contexto.

   **Regra**: para criar um gasto, faça apenas `GastosDia(dia: dia)` +
   `modelContext.insert(novoGasto)`. Nunca faça append manual na relação
   inversa. Atualize apenas campos derivados como `gasto_total`.

4. **Não acessar `@State` após `dismiss()`.**
   `defer { Task { @MainActor in isSalvando = false } }` executa **depois**
   do `dismiss()`. Quando o sheet é destruído, o `@State` é desalocado — a
   Task do `defer` acessa memória morta → crash.

   **Regra**: sempre reset `@State` **antes** de `dismiss()`, síncrono no
   MainActor. Nunca use `defer` com `Task` aninhada para resetar estado de UI.

5. **Delete de gastos via context menu (long press).**
   Os gastos estão em `ScrollView` + `VStack` (não em `List`), então
   `.swipeActions` não funciona. O delete é feito via `.contextMenu` na célula
   do gasto em `InicioView` (e pelo botão de apagar em `DetalheGastoView`),
   que chama `CiclosViewModel.deleteGasto(gastoID: UUID)` (soft delete + sync).
