# Hora do gasto e da viagem vinda do servidor

Especificação escrita em 27/12/2026. **Nenhum código foi alterado nesta etapa.**
Vale para o servidor (`SoftSpend.App.Backend`) e para os dois apps. A parte do
servidor (§2 a §4) deve ser copiada para `docs/hora-do-gasto.md` do repositório
do servidor na primeira tarefa.

## 1. O problema

O servidor não guarda nem manda quando o gasto foi lançado
(`Python/models/gasto.py` e `dtos/gasto/gasto_response.py` não têm
`criado_em`; o mesmo na viagem, `models/ciclo.py`). Os dois apps gravam
`criadoEm` = a hora em que o aparelho **leu** o gasto. Efeitos:

- O Beto entra numa viagem compartilhada (ou troca de celular): todos os gastos
  ficam com a mesma hora, a da abertura do app. Isso aparece na linha do gasto
  (`LinhaGasto`, "13:42"), no Detalhe ("23/07, 14:05",
  `DetalheGastoView.swift` ~l.314) e na ordem do Início, de "Todos os gastos" e
  do "Dividir a viagem" (`sorted { $0.criadoEm … }`).
- A viagem sem dias carregados usa o `criadoEm` para achar o ano do `periodo`
  (`intervaloViagem`, `Tema/ResumoViagem.swift` ~l.317-345): com a hora da
  leitura, uma viagem antiga lida hoje "nasce" hoje.
- O atalho do Apple Pay / "Registrar gasto" ignora como duplicata o gasto
  igual criado há menos de 60 s (`RegistroApplePay.ehDuplicata`); gasto lido do
  servidor entra nessa janela a cada releitura.

O que já existe e não muda: o aparelho que **cria** o gasto grava a hora certa
(o Apple Pay e o "Lançar em …" gravam `criadoEm = recebidaEm`, a hora da
compra, que pode ter dias na fila). O defeito é só o outro aparelho.

## 2. Decisões

1. **Coluna `criado_em` no gasto (`gastos_dia`) e na viagem (`ciclos`).** UTC
   sem fuso, `DateTime` anulável, como as outras datas do servidor
   (`ciclo_convites.criado_em`, `entrou_em`). Sem índice.
2. **A hora vem do aparelho, mandada no `POST`; a do servidor só como
   reserva.** O app é offline-first: um gasto lançado sem internet sobe horas
   ou dias depois, e o Apple Pay grava a hora da compra. Usar a hora de
   chegada ao servidor estragaria exatamente esses casos.
3. **Com limite, e o limite corrige, nunca recusa.** `422` por `criado_em`
   levaria o gasto ao P4 do iPhone (3ª falha de conteúdo → "Não foi possível
   enviar este gasto" para sempre), por causa de um relógio errado.
   - `POST` com `criado_em`: se for **mais de 5 minutos depois** da hora do
     servidor (relógio adiantado) ou **mais de 400 dias antes** dela, o
     servidor ignora o valor e grava a própria hora. Dentro da janela, grava o
     valor como veio (convertido para UTC; sem fuso na entrada vale UTC).
   - Truncado para segundos (sem fração), para os dois apps lerem do mesmo jeito.
   - Sem a chave ou `null` (app antigo): grava a hora do servidor. Nesse caso é
     a hora de chegada, no usual segundos depois do lançamento.
4. **Gasto e viagem antigos ficam com `criado_em = NULL`, sem backfill.** Não há
   dado de onde tirar a hora; preencher com a data da migration repetiria o
   defeito, só que agora com cara de dado certo. `NULL` na resposta quer dizer
   "o servidor não sabe": o app mantém o que tem.
5. **Imutável.** Reenvio com o mesmo `client_id` devolve o existente sem trocar
   a hora. `PUT` do gasto e da viagem ignora a chave (o app nunca a manda no
   `PUT`; se vier, o servidor a descarta sem erro). Mover de dia e editar não
   mudam a hora.
6. **No app, a hora do servidor só pode antecipar, nunca atrasar:**
   `criadoEm = min(criadoEm local, criado_em do servidor)`, quando o do servidor
   não é nulo. Vale na cópia nova e na cópia que já existe, mesmo com alteração
   local (campo só do servidor, como `lancadoPor`/`papel`), sem mexer no
   `syncStatus`. Por quê: a hora verdadeira nunca é posterior a nenhuma hora em
   que alguém a observou.
   - Cópia criada por uma leitura (hora errada, tardia) é corrigida quando o
     servidor tem a hora: cobre o gasto lançado depois do deploy do servidor e
     lido por um app ainda antigo, e quem atualiza o app depois.
   - Gasto lançado por um app antigo, offline, que o servidor recebeu dias
     depois (hora = chegada): o `min` mantém a hora local correta.
   - O aparelho que criou o gasto manda a mesma hora que o servidor devolve:
     nada muda.
   - Não existe "só ao criar a cópia" (alternativa descartada): deixaria errada
     para sempre a cópia lida por um app antigo.
7. **Resposta tolerante.** O app lê `criado_em` sem nunca derrubar a lista:
   ausente, nulo ou ilegível = "sem hora do servidor" = mantém a local.
8. **Fora do escopo:** `DiaSoftex.criadoEm` (as telas usam a data do dia, não
   o `criadoEm`); a hora nos relatórios PDF/CSV; ordenar no servidor por
   `criado_em`; o relógio do aparelho estar errado (só o limite da decisão 3 o
   contém: a hora vem do aparelho e é só informação, não decide valor, saldo,
   permissão nem a ordem de envio).

## 3. Contrato (servidor)

- `GastoRequest` e `CicloRequest`: `criado_em: datetime | None = None`. Não é
  campo do `PUT` (`GastoRequest` é reaproveitado no `PUT`: a regra de descartar
  está no serviço de atualização, que não lê o campo).
- `GastoResponse` e `CicloResponse`: `criado_em: datetime | None`, com
  `validador_utc` (como o `entrou_em`): saem como ISO 8601 com `Z`, em todas as
  rotas que devolvem gasto ou viagem (lista, uma viagem, dias, `POST`, `PUT`).
- Função única `services/hora_do_lancamento.py`:
  `resolver_criado_em(enviado, agora) -> datetime` (UTC sem fuso, sem fração),
  com as constantes `FOLGA_FUTURO = 5 min` e `LIMITE_PASSADO = 400 dias`.
  `agora` é injetável, como o `_agora_utc` do `convite_service`.
- Preenchida em `gasto_service.criar_gasto` (depois da busca por `client_id`,
  junto do `models.Gasto(...)`) e em `ciclo_service.montar_ciclo`/`_criar_ciclo`.
  O lote de dias não muda.

## 4. Banco

Migration nova (`down_revision` = o head de `alembic heads` na hora de fazer;
**aplicar nos dois bancos**): `ADD COLUMN gastos_dia.criado_em DATETIME NULL`,
`ADD COLUMN ciclos.criado_em DATETIME NULL`; sem backfill; `downgrade` derruba
as duas colunas. Não usar `CURRENT_TIMESTAMP` do MySQL (segue o fuso da
sessão): o valor sempre vem do Python.

## 5. Os apps

- **iPhone, sem schema novo:** `GastosDia.criadoEm` e `CicloSoftex.criadoEm` já
  são persistidos (`Date`). Só mudam DTOs, envio e mapeamento. **Nenhum `@Model`
  muda: sem V7.**
  - Envio: `GastoCreateRequest` e `CicloCreateRequest` ganham `criado_em`
    (`Date?`, codificado pelo `.iso8601` do `DatasDaAPI.encoder()`), preenchido
    com `gasto.criadoEm`/`ciclo.criadoEm` no `POST`. Não vai no `PUT`. A
    `FotoGasto`/`FotoCiclo` não mudam (a hora não se edita).
  - Leitura: `GastosDiaResponse.criado_em` e `CicloResponse.criado_em`
    (`Date?`, lidos com `try?` → `nil`, no molde do `decimalFlexivel`; usar
    `DatasDaAPI.ler` sobre o texto, que já aceita com ou sem fração). O
    `toGastosDia()`/o mapeamento do ciclo gravam o valor na cópia montada, e
    `salvarOuAtualizarGastoLocal` / `aplicarUpsertCicloLocal`
    (`CiclosViewModel.swift` ~l.1551 e ~l.1629) aplicam o `min` da decisão 6
    **antes** do `return` da alteração local, ao lado de
    `receberLancadoPorDoServidor`/`receberCompartilhamentoDoServidor`. A
    cópia nova (sem existente) fica com o valor do servidor quando o tem.
  - Funções puras: `HoraDoServidor.menor(_ local: Date, _ servidor: Date?) -> Date`.
  - As deduplicações por menor `criadoEm` (`CiclosViewModel.swift` ~l.724 e
    ~l.1535) só ficam mais corretas; conferir com um teste.
  - Efeito no Apple Pay: o gasto lido do servidor deixa de cair na janela de
    60 s a cada releitura; a tarefa do `lancadoPor` segue valendo para os
    gastos realmente simultâneos.
- **Android:** mesmas regras, nos modelos `Gasto.criadoEm`/`Viagem.criadoEm`
  (o Dominio fica em `models/Dominio.kt`), no DTO de resposta, no de criação e
  no ponto de gravação da leitura (o equivalente de `salvarOuAtualizar…`). A
  Room guarda a hora hoje; **conferir se é preciso migração** (esperado: não,
  a coluna existe). Mesmos vetores de teste do iPhone (§6).
- **Ordem e segurança de versão:** servidor primeiro (campo novo e opcional: o
  app da loja o ignora e não manda a chave, então nada quebra); depois o
  iPhone **depois do merge e do deploy** do servidor; depois o Android. App novo
  contra servidor velho só manda uma chave a mais (ignorada) e lê `ausente`.

## 6. Testes (nomes sugeridos; os vetores valem nos 3 repositórios)

Servidor (`Python/tests/test_hora_do_gasto.py`, `agora` fixo
`2026-12-27T15:00:00Z`):

| `criado_em` enviado | Gravado |
| --- | --- |
| `2026-12-27T14:00:00Z` | `2026-12-27T14:00:00` |
| `2026-12-27T15:04:59Z` | igual ao enviado |
| `2026-12-27T15:05:01Z` | `2026-12-27T15:00:00` (hora do servidor) |
| `2025-12-01T10:00:00Z` (391 dias antes) | igual ao enviado |
| `2025-11-01T10:00:00Z` (421 dias antes) | `2026-12-27T15:00:00` |
| `2026-12-27T11:00:00-03:00` | `2026-12-27T14:00:00` (convertido para UTC) |
| `2026-12-27T14:00:00.987Z` | `2026-12-27T14:00:00` |
| sem a chave / `null` | `2026-12-27T15:00:00` |

Mais: reenvio com o mesmo `client_id` e outra hora → devolve a primeira; `PUT`
com `criado_em` no corpo não troca; gasto de antes da migration sai com
`criado_em: null`; a resposta é ISO com `Z`, em `GET /ciclos`, no resumo, nos
dias e no `POST`; o mesmo para a viagem; corpo com `criado_em` ilegível (texto
qualquer) é o `422` de sempre do Pydantic (é erro de formato, não de janela;
o app só manda data válida); migration sobe e desce nos dois bancos;
`alembic heads` com uma cabeça.

Apps (`HoraDoServidorTests` / equivalente), com `local` = `14:05`:

- servidor `13:42` → `13:42`; servidor `14:30` → `14:05` (o `min` nunca atrasa);
- servidor ausente, nulo ou texto ilegível → `14:05`;
- cópia lida às `14:05` de um gasto lançado às `13:42`, servidor com `13:42` →
  `13:42`, na cópia nova e na existente `.synced`;
- cópia existente `.pending` (editada) → `criadoEm` corrigido, mas título,
  valor e `syncStatus` intactos;
- o corpo do `POST` leva `criado_em` com a hora do gasto; o do `PUT`, não;
- o Apple Pay (`recebidaEm` de 2 dias atrás) sobe com a hora da compra;
- a viagem sem dias acha o ano pela hora de criação vinda do servidor.

## 7. Tarefas (nesta ordem)

1. Servidor: migration, request, response, `hora_do_lancamento.py`, criação de
   gasto e de viagem, testes da §6, documento copiado, `AGENTS.md` do servidor.
2. iPhone: depois do merge **e do deploy** da 1.
3. Android: depois da 2, com os mesmos vetores.

As tarefas e as revisões estão nas notas do [[SoftSpend Backend]], do
[[SoftSpend]] e do [[SoftSpend Android]].

## 8. Pergunta de produto (não trava nada)

O gasto antigo, sem hora do servidor, continua mostrando a hora da leitura (hoje
é assim). Prefere **esconder a hora** nele (mostrar só o dia) em vez de uma hora
que pode estar errada? Recomendo manter como está até o deploy: depois dele só
os gastos antigos ficam sem hora, e eles somem do dia a dia.
