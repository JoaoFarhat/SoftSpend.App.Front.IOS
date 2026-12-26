# Banco local do app iOS: schema V1 e plano de migração

Especificação para trocar o "fallback destrutivo" de `createModelContainer()`
(`SoftexVamo/SoftexVamo/SoftexVamoApp.swift`) por `VersionedSchema` +
`SchemaMigrationPlan` do SwiftData. Escrita em 09/11/2026 a partir da `main`
(commit `d809c94`). **Nenhum código Swift foi alterado nesta etapa.**

## 1. O problema, com precisão

Hoje o app abre o store `softspend_v1.sqlite` sem versão. Se o `ModelContainer`
lança erro, o `catch` **apaga o arquivo** e recria o banco vazio. O que se perde:
tudo que ainda não subiu para o backend (ciclo, dia e gasto com `syncStatus` ≠
`synced`, comprovantes pendentes). O que já foi sincronizado volta do backend.

Pontos que valem corrigir juntos:

- **Não é "qualquer mudança".** Sem plano, o SwiftData já faz migração leve
  automática para mudanças aditivas (campo novo opcional ou com default; foi
  assim com `comprovanteMime`). O fallback dispara quando a migração não pode ser
  inferida: troca de tipo, renomear campo, campo novo não opcional sem default,
  `.unique` novo, trocar `deleteRule`. Foi o que aconteceu com `UserModel.id`
  (Int → String) e com `userId` em `CicloSoftex`.
- **Bug extra:** o fallback remove só o `.sqlite` e deixa `-wal` e `-shm`
  órfãos ao lado, que podem corromper o banco recriado.
- O erro é logado só com `localizedDescription`, sem `userInfo`, e some.

## 2. Schema V1 (= o da `main` hoje)

V1 **tem que ser exatamente o schema atual**: o store existente foi criado sem
versão e só é reconhecido como V1 se o checksum bater. Por isso nenhum `@Model`
muda na tarefa. Só propriedades persistidas estão listadas (as `@Transient` ficam
de fora: `syncStatus`, `diaId`, `comprovanteData`, `comprovanteEhPdf`,
`openFinanceStatus`, `temComprovante`, `matchStatus`).

Enums persistidos: `Categoria` e `SyncStatus` (`String`, `Codable`). Mudar um
`rawValue` ou remover um caso exige migração.

### CicloSoftex
| Propriedade | Tipo | Observação |
| --- | --- | --- |
| `id` | `UUID` | `@Attribute(.unique)` |
| `clientId` | `String` | |
| `backendId` | `Int?` | |
| `userId` | `String` | |
| `valor_total`, `gasto_total`, `diaria` | `Decimal` | |
| `periodo`, `titulo` | `String` | |
| `dias` | `[DiaSoftex]?` | **opcional**; `.cascade`, inverso `DiaSoftex.ciclo` |
| `syncStatusRaw` | `String` | default `"pending"` |
| `syncError` | `String?` | |
| `tentativas` | `Int` | default `0` |
| `proximaTentativaEm` | `Date?` | |
| `criadoEm`, `atualizadoEm` | `Date` | default `Date.now` |
| `deletadoEm` | `Date?` | soft delete |

### DiaSoftex
| Propriedade | Tipo | Observação |
| --- | --- | --- |
| `id` | `UUID` | `.unique` |
| `clientId` | `String` | |
| `backendId` | `Int?` | |
| `ciclo` | `CicloSoftex?` | lado inverso |
| `gastos` | `[GastosDia]` | **não opcional**; `.cascade`, inverso `GastosDia.dia` |
| `data` | `Date` | |
| `saldo` | `Decimal` | |
| `syncStatusRaw`, `syncError`, `tentativas`, `proximaTentativaEm`, `criadoEm`, `atualizadoEm`, `deletadoEm` | como em `CicloSoftex` | |

### GastosDia
| Propriedade | Tipo | Observação |
| --- | --- | --- |
| `id` | `UUID` | `.unique` |
| `clientId` | `String` | |
| `backendId` | `Int?` | |
| `dia` | `DiaSoftex?` | lado inverso |
| `valor` | `Decimal` | |
| `titulo` | `String` | |
| `categoria` | `Categoria` | enum `Codable` persistido direto |
| `comprovanteUrl` | `String?` | |
| `comprovanteDataCriptografado` | `Data?` | AES-GCM; chave no Keychain |
| `comprovanteParaRemover` | `Bool` | default `false` |
| `comprovanteMime` | `String` | default `"image/jpeg"` |
| `syncStatusRaw`, `syncError`, `tentativas`, `proximaTentativaEm`, `criadoEm`, `atualizadoEm`, `deletadoEm` | como acima | |
| `openFinanceStatusRaw` | `String` | default `"PENDENTE"` |
| `openFinanceMatchBackendId`, `openFinanceTransactionBackendId`, `openFinanceMatchScore` | `Int?` | |
| `openFinanceProviderTransactionId`, `openFinanceTransactionDescription` | `String?` | |
| `openFinanceTransactionAmount` | `Decimal?` | |
| `openFinanceTransactionDate` | `Date?` | |
| `openFinanceMatchConfirmed` | `Bool` | default `false` |

### UserModel
| Propriedade | Tipo | Observação |
| --- | --- | --- |
| `id` | `String` | **sem `.unique`** |
| `nome`, `username`, `email` | `String` | |
| `syncStatus` | `SyncStatus` | **enum guardado direto** (os outros usam `syncStatusRaw`) |
| `criadoEm`, `atualizadoEm` | `Date` | default `Date.now` |

Também **não é `nonisolated`**, ao contrário dos outros.

### CartaoOpenFinance (somente leitura, cache)
`backendId: Int` (`.unique`), `userId`, `conexaoBackendId: Int`, `accountId: String`,
`institutionName`, `name`, `marketingName`, `numberLast4`, `currencyCode`, `brand`,
`level`, `status` (todos `String?`), `balance`, `creditLimit`, `availableCreditLimit`,
`minimumPayment` (`Decimal?`), `balanceCloseDate`, `balanceDueDate` (`Date?`),
`atualizadoEm` (default `Date.now`).
Relações: `faturas` `[FaturaCartao]` (`.cascade`, inverso `FaturaCartao.cartao`);
`transacoes` `[TransacaoCartao]` (`.cascade`, inverso `TransacaoCartao.cartao`).

### FaturaCartao (somente leitura, cache)
`backendId: Int` (`.unique`), `userId`, `billId: String`, `dueDate`, `closingDate` (`Date?`),
`totalAmount`, `minimumPaymentAmount` (`Decimal?`), `currencyCode: String?`,
`allowsInstallments: Bool?`, `cartao: CartaoOpenFinance?`, `atualizadoEm`.
Relação: `transacoes` `[TransacaoCartao]` com **`.nullify`**, inverso `TransacaoCartao.fatura`.

### TransacaoCartao (somente leitura, cache)
`backendId: Int` (`.unique`), `userId`, `transactionId: String`; `descricao`,
`descricaoRaw`, `merchantName`, `currencyCode`, `category`, `status`, `type`,
`providerCode`, `providerId`, `matchStatusRaw`, `matchMethod` (`String?`);
`amount`, `amountInAccountCurrency` (`Decimal?`); `date` (`Date?`);
`matchBackendId`, `matchGastoBackendId`, `matchScore` (`Int?`);
`matchConfirmedByUser: Bool` (default `false`); `cartao`, `fatura` (opcionais);
`atualizadoEm`.

### Irregularidades congeladas (não corrigir nesta tarefa)
Fazem parte do V1. Corrigir qualquer uma é **mudança de schema = V2** (seção 5):

- `UserModel.syncStatus` guarda o enum, `UserModel.id` sem `.unique`, `UserModel` sem `nonisolated`.
- `CicloSoftex.dias` opcional vs `DiaSoftex.gastos` não opcional.
- `FaturaCartao.transacoes` com `.nullify` (os outros usam `.cascade`).
- `GastosDia.categoria` como enum `Codable` persistido.

## 3. Plano de migração

**Decisão (técnica, minha):** menor diff. V1 aponta para as 7 classes vivas;
nenhuma cópia aninhada agora. Isso não toca os 6 arquivos de modelo e evita
conflito com o redesenho. Contrapartida: a primeira mudança de modelo exige
**congelar o V1 antes** (seção 5).

Arquivo novo `SoftexVamo/SoftexVamo/Models/SoftSpendSchema.swift`
(o projeto usa pasta sincronizada: arquivo novo entra sem editar o `.pbxproj`):

```swift
import SwiftData

nonisolated enum SoftSpendSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [CicloSoftex.self, DiaSoftex.self, GastosDia.self, UserModel.self,
         CartaoOpenFinance.self, FaturaCartao.self, TransacaoCartao.self]
    }
}

nonisolated enum SoftSpendMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SoftSpendSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}
```

O `nonisolated` é necessário por causa de `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
(mesma regra do `AGENTS.md`). Se o compilador reclamar de isolamento, ajustar só
aqui.

Em `createModelContainer()`:

- `let schema = Schema(versionedSchema: SoftSpendSchemaV1.self)` e
  `ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self, configurations: [config])`.
- **Manter** o nome `"softspend"` e o arquivo `softspend_v1.sqlite`. Renomear
  deixaria os dados atuais órfãos; o "v1" do nome é coincidência.
- **Trocar o fallback destrutivo por quarentena.** Se o container falhar:
  1. logar o erro completo (`String(describing: error)` e `(error as NSError).userInfo`);
  2. mover `softspend_v1.sqlite`, `-wal` e `-shm` para
     `Application Support/softspend-backup-<yyyyMMdd-HHmmss>/` (nunca `removeItem`; a única exceção é a exclusão de conta confirmada, ver `docs/exclusao-de-conta.md`);
  3. criar o banco novo; se ainda falhar, `fatalError` como hoje;
  4. logar o caminho do backup.
- Bancos criados por builds **anteriores** ao V1 (formas antigas do modelo) não
  batem com nenhuma versão do plano: caem na quarentena. Não vale reconstruir
  formas antigas. O que estava sincronizado volta do backend.
- Apagar o `TODO` e reescrever o comentário do método.

Comportamento esperado:

| Situação | Resultado |
| --- | --- |
| Store da `main` atual, abre com V1 | abre, dados intactos |
| Instalação nova | cria banco V1 |
| Store de build antiga, incompatível | quarentena + banco novo (dados recuperáveis no backup) |
| Erro inesperado | idem; nunca apaga |
| Falta de espaço (`NSCocoaErrorDomain` 640, `NSSQLiteErrorDomain` 13, `NSPOSIXErrorDomain` 28, também como erro subjacente) | nenhum arquivo é movido; banco só em memória, faixa "Sem espaço no iPhone; libere espaço e abra de novo" |
| Erro passageiro com o `.sqlite` existindo (`NSCocoaErrorDomain` 257/513, `NSSQLiteErrorDomain` 5/6/23, `NSPOSIXErrorDomain` 1/13/35, também como erro subjacente) | nenhum arquivo é movido; banco só em memória, faixa "Não foi possível abrir seus dados agora. Feche e abra o app de novo."; contador `aberturasPassageirasSeguidas` +1 |
| 3ª abertura passageira seguida | quarentena como no erro inesperado; contador zera |
| Erro passageiro sem o `.sqlite` (primeira abertura) | quarentena como hoje (não há arquivo para mover; o banco novo é criado) |
| Abertura boa | contador `aberturasPassageirasSeguidas` zera |
| Exclusão de conta (`ApagarDadosLocais`) | **todas** as pastas `softspend-backup-*` são apagadas (guardam dado da conta excluída); uma que não sai não impede as próximas, e a primeira falha vira erro depois de todas as tentativas (`FalhaNaLimpeza`, etapa `backupsDoBanco`) |

A exclusão de conta é o único lugar que apaga backup
(`BancoLocal.apagarBackups`, 14/12/2026). A abertura continua só movendo.

### 3.1 Erro passageiro não vai para a quarentena (24/12/2026)

Caso: o iPhone reinicia e, antes do primeiro desbloqueio, uma automação roda
o "Registrar gasto". O arquivo do banco ainda está protegido, a abertura falha
com permissão negada e, antes, o banco inteiro ia para a quarentena: os gastos
feitos sem internet que ainda não tinham subido sumiam e nunca subiam. O mesmo
com o banco ocupado (`SQLITE_BUSY`/`SQLITE_LOCKED`).

- `BancoLocal.acaoAposFalhaDeAbertura(_:arquivoExiste:)` devolve
  `.emMemoriaPassageiro` para os códigos da tabela acima, só com o `.sqlite`
  existindo. Falta de espaço vale antes, na mesma cadeia de erros.
- Nesse caso o banco abre só em memória, como na falta de espaço
  (`BancoLocal.motivoSoEmMemoria == .erroPassageiro`, `soEmMemoria == true`),
  com as mesmas recusas de gravação (atalho do Apple Pay, "Lançar" da fila,
  escritas manuais sem internet, exclusão de conta local) e a frase "Não foi
  possível abrir seus dados agora. Feche e abra o app de novo."
- O contador `aberturasPassageirasSeguidas` (`UserDefaults.standard`) soma a
  cada abertura assim e sai numa abertura boa e na quarentena. Na 3ª seguida
  (`limiteAberturasPassageiras`), quarentena: um arquivo que nunca abre não
  pode prender a pessoa num banco vazio para sempre.
- Antes do primeiro desbloqueio o próprio `UserDefaults` pode não ler nem
  gravar. Nesse caso o contador lê 0 e a soma pode não ficar: a conta erra
  para o lado seguro (menos quarentena, nunca mais).
- O fallback testável é `BancoLocal.abrirComFallback(storeURL:defaults:abrir:abrirEmMemoria:)`.
  Testes em `SoftSpendTests/ErroPassageiroBancoTests.swift`.

## 4. Tarefa para o Devin

Está na nota do projeto, em "Tarefas do fluxo". Resumo do escopo:

- Só mexe em `SoftexVamoApp.swift` e no arquivo novo `Models/SoftSpendSchema.swift`.
  Nenhum `@Model` muda; não criar target de testes nem editar o `.pbxproj`.
- Não conflita com o redesenho: a branch `redesenho-visual` (hoje só docs) declara
  que a camada de dados não muda.
- Atualizar o `AGENTS.md`: nova seção curta com o `SoftSpendSchemaV1`, o plano e a
  quarentena no lugar do fallback.
- Pronto quando: (a) o `xcodebuild` do `AGENTS.md` compila; (b) **teste de upgrade
  no simulador (Mac):** instalar a build da `main`, criar offline 1 ciclo, 1 dia e
  1 gasto pendente com comprovante; instalar a build nova **por cima**, sem
  desinstalar; os dados continuam lá, o gasto sincroniza e o log não mostra
  "backup" nem "quarentena". (c) PR descreve o resultado do teste (b).

## 5. Regras para versão nova (V2 feito; V3 em diante repete)

**O V2 existe (06/12/2026).** Motivo: viagem em outra moeda. Campos novos,
todos aditivos, com stage `.lightweight` V1 → V2:

- `CicloSoftex.moeda: String = "BRL"` (viagens antigas viram BRL);
- `GastosDia.moedaOriginal: String?`, `valorOriginal: Decimal?` e
  `cotacao: Decimal?` (`nil` nos gastos antigos).

Como ficou em `Models/SoftSpendSchema.swift`:

- `SoftSpendSchemaV1` tem as 7 classes congeladas, aninhadas (só propriedades
  armazenadas, `nonisolated`, `init` mínimo). Não mexer nelas nunca mais.
- `SoftSpendSchemaV2` (2.0.0) aponta para as classes vivas.
- `SoftSpendMigrationPlan`: `schemas = [V1, V2]`, um stage leve V1 → V2.
- `BancoLocal` abre com o V2; arquivo e nome do store não mudaram.
- `SoftSpendTests/MigracaoV2Tests.swift` grava um banco só com o V1 (1 ciclo,
  1 dia e 1 gasto `pending`), reabre com V2 + plano e confere que nada se
  perdeu; outro teste compara campo a campo o V1 congelado com as classes
  vivas (o V2 só pode ter os campos da moeda a mais).

**O V3 existe (13/12/2026).** Motivo: o dia da viagem como data de calendário
(`docs/fuso-horario.md`). O V2 foi congelado em cópias aninhadas em
`SoftSpendSchemaV2`; o `SoftSpendSchemaV3` aponta para as classes vivas e
acrescenta `DiaSoftex.dataLocal: String = ""` (stage `.lightweight` V2 → V3).
O preenchimento dos dias antigos roda logo depois de abrir
(`BancoLocal.migrarDias` → `DiaSoftex.preencherDataLocal`, idempotente). A
coluna antiga `DiaSoftex.data` continua no banco, privada. Testes em
`SoftSpendTests/MigracaoV3Tests.swift`.

**O V4 existe (18/12/2026).** Motivo: a divisão da viagem. O V3 foi
congelado em cópias aninhadas em `SoftSpendSchemaV3` (as do V2 mais
`DiaSoftex.dataLocal`); o `SoftSpendSchemaV4` aponta para as classes vivas e
acrescenta `CicloSoftex.participantesJSON: String?` e
`GastosDia.divisaoJSON: String?` (`nil` nos registros antigos, stage
`.lightweight` V3 → V4). `schemas = [V1, V2, V3, V4]`, três stages leves.
Testes em `SoftSpendTests/MigracaoV4Tests.swift` (banco gravado com o V3
congelado abre no V4 intacto; o V3 congelado é fiel às classes vivas fora
os dois campos). Os testes do V2 e do V3 abrem agora no V4.

**O V5 existe (22/12/2026).** Motivo: quem pagou o gasto (`pago_por`). O
V4 foi congelado em cópias aninhadas em `SoftSpendSchemaV4` (as do V3 mais
`CicloSoftex.participantesJSON` e `GastosDia.divisaoJSON`); o
`SoftSpendSchemaV5` aponta para as classes vivas e acrescenta
`GastosDia.pagoPor: String?` (`nil` nos gastos antigos) e
`GastosDia.pagoPorMexido: Bool = false` (stage `.lightweight` V4 → V5).
`schemas = [V1, V2, V3, V4, V5]`, quatro stages leves. Testes em
`SoftSpendTests/MigracaoV5Tests.swift` (banco gravado com o V4 congelado
abre no V5 intacto; o V4 congelado é fiel às classes vivas fora os dois
campos). Os testes do V2, do V3 e do V4 abrem agora no V5; o
`MigracaoV4Tests` compara o V3 congelado com o V4 congelado.

**O V6 existe (22/12/2026).** Motivo: a viagem compartilhada (convite). O
V5 foi congelado em cópias aninhadas em `SoftSpendSchemaV5` (as do V4 mais
`GastosDia.pagoPor` e `GastosDia.pagoPorMexido`); o `SoftSpendSchemaV6`
aponta para as classes vivas e acrescenta `CicloSoftex.papel: String =
"dono"`, `CicloSoftex.membrosJSON: String?` e `GastosDia.lancadoPor:
String?` (stage `.lightweight` V5 → V6). `schemas = [V1 … V6]`, cinco stages
leves. Testes em `SoftSpendTests/MigracaoV6Tests.swift` (banco gravado com
o V5 congelado abre no V6 intacto; o V5 congelado é fiel às classes vivas
fora os três campos). Os testes do V2 ao V5 abrem agora no V6; o
`MigracaoV5Tests` compara o V4 congelado com o V5 congelado.

**O V7 repete o passo** (o texto abaixo foi escrito para o V3; troque os
números): congelar o V2 em cópias aninhadas dentro de
`SoftSpendSchemaV2` (copiando as classes vivas como estão antes da mudança),
criar `SoftSpendSchemaV3` apontando para as vivas, `schemas = [V1, V2, V3]` e
um stage V2 → V3 (o stage V1 → V2 fica). O V1 congelado não muda. Copiar e
adaptar os dois testes do `MigracaoV2Tests` para V2 → V3 (e manter os do V1 → V2).

Regras, nesta ordem (valem para qualquer versão nova, em PR separado):

1. **Congelar o V1:** copiar só as propriedades armazenadas dos 7 modelos para
   dentro de `SoftSpendSchemaV1` como classes aninhadas (cópia fiel, sem
   `@Transient`, sem `init(from:)`). `SoftSpendSchemaV1.models` passa a apontar
   para as cópias.
2. Criar `SoftSpendSchemaV2` apontando para as classes vivas; `schemas = [V1, V2]`.
3. Conferir que o **nome da entidade** das cópias aninhadas continua igual ao do
   banco (`CicloSoftex`, não `SoftSpendSchemaV1.CicloSoftex`).
4. Escolher o stage: `.lightweight` para mudança aditiva; `.custom` quando mudar
   tipo, renomear ou converter dados (usar `@Attribute(originalName:)` para renome).
5. Duas versões com checksum igual dão erro; a mudança precisa ser real.
6. Mudar `rawValue` ou casos de `Categoria`/`SyncStatus` conta como mudança de dados.
7. Testar o upgrade V1 → V2 com a mesma receita da seção 4(b).

## 6. Pergunta em aberto (não bloqueia)

O app já foi distribuído (TestFlight ou outro) para alguém além dos aparelhos de
desenvolvimento? Não muda o plano, porque a quarentena protege qualquer banco
antigo, mas muda a urgência de mergear.
