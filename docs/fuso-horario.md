# Fuso horário: o "dia" de uma viagem (iOS)

Regra revista em 11/12/2026, igual nos dois apps. A versão do Android está em
`docs/fuso-horario.md` do repositório `SoftSpend.App.Android` (§3 e §6); este
arquivo é a fonte do lado do iOS. `docs/data-do-dia.md` continua valendo para o
servidor (`data_local`, `dias.data_dia`, a regra das 11h); a parte do app de lá
foi substituída por esta.

## 1. O defeito

Até a versão 2 do banco, o iOS guardava `DiaSoftex.data` como a meia-noite do
`Calendar.current` no momento em que o dia era criado ou recebido. O instante
não diz em que fuso foi gravado: lido em outro fuso, o dia podia cair no dia
anterior (00:00 UTC de 21/07 é 20/07 às 21h no Brasil). E o fuso padrão
(`calendario: Calendar = .current`) estava em quase toda assinatura, à mão para
o erro.

## 2. A regra

1. **O dia de uma viagem é uma data de calendário pura**: `DiaCivil`
   (`Compartilhado/DiaCivil.swift`) no domínio, `"yyyy-MM-dd"` no banco
   (`DiaSoftex.dataLocal`, desde o `SoftSpendSchemaV3`) e no fio. "21/07" é
   21/07 em qualquer lugar do mundo. O texto de tamanho fixo mantém
   `SortDescriptor(\.dataLocal)` na ordem do calendário.
2. **O fuso só aparece para converter um instante de verdade** (o "agora", a
   hora de um gasto, o `criadoEm` de uma viagem, o `recebidaEm` de uma compra
   da fila, a data escolhida no `DatePicker`):
   `DiaCivil(instante:fuso:)`. **O fuso é sempre passado por quem chama;
   nenhuma função de domínio tem fuso como valor padrão.**
3. **O fuso de quem chama é o do aparelho no momento da conta**:
   `DiaDoCalendario.fusoDoAparelho()` / `calendarioDoAparelho()`
   (`Services/DiaDoCalendario.swift`), lido a cada conta e nunca guardado em
   campo. Igual ao `fusoDoCelular()` do Android.
4. **Fio:** o app manda `data_local` = `"yyyy-MM-dd"` e `data` =
   `…T00:00:00Z` da mesma data (`DiaLoteRequest(clientId:dia:)`). O servidor
   novo usa `data_local`; o antigo, que só lê `data` em UTC, acerta o dia.
5. **Dia que chega sem `data_local`** (servidor antigo):
   `DiaCivil.doInstanteDoServidor` — hora UTC ≥ 11 → dia UTC + 1; senão, o
   dia UTC. Serve para a meia-noite de qualquer fuso.
6. **Sync:** a data que volta do servidor é comparada como data de calendário
   (`FotoDia.dia`); servidor antigo que devolve outra meia-noite do mesmo dia
   não marca "mudou durante o envio" nem faz reenviar.

Para o `periodo` ("dd/MM - dd/MM") de uma viagem ainda sem dias no aparelho,
o `criadoEm` lido no fuso vira o centro da escolha do ano: candidatos ano − 1,
ano e ano + 1. Para cada ano monta-se a ida (data inválida pula o ano) e a
volta (se vier antes da ida, no ano seguinte); fica o ano cuja ida está mais
perto do dia do `criadoEm` e, no empate, o mais novo.

Formatação de um dia (`diaPorExtenso`, `dataCurta`, `diaDaSemana`,
`periodoPorExtenso` com `DiaCivil`) não usa fuso. As versões que recebem um
`Date` (hora do gasto, data da compra da fila, datas da fatura) pedem o fuso.

## 3. Migração dos dados gravados (V2 → V3)

- Stage `.lightweight` cria a coluna `DiaSoftex.dataLocal` (default `""`). A
  coluna antiga `data` fica no banco, privada, só para a migração ler.
- Logo depois de abrir, antes de qualquer tela ou do App Intent,
  `BancoLocal.migrarDias` → `DiaSoftex.preencherDataLocal` preenche cada dia
  vazio com `DiaCivil.migrado(instante:fusoDoAparelho:)`, sem mudar o dia que
  a pessoa vê:
  - se o instante é meia-noite no fuso atual do aparelho, é o dia que a tela
    já mostrava;
  - senão o dia foi gravado em outro fuso, e vale a regra do item 5.
- Não mexe em `syncStatus`: dia enviado não volta a pendente. Idempotente (a
  cada abertura, sem dia vazio, é só uma consulta). Falha só loga; enquanto
  `dataLocal` está vazio, o `diaCivil` lê a coluna antiga pela regra do item 5.

## 4. Vetores de teste comuns aos dois apps

Os mesmos casos do Android (§6 de lá), em `SoftSpendTests/DiaDoCalendarioTests.swift`
e `SoftSpendTests/MigracaoV3Tests.swift`. A tabela também está em
`SoftSpendTests/Fixtures/FusoHorario/vetores-fuso-horario.json`, lida pelo
`VetoresFusoHorarioTests`: é a cópia fiel da §6 do Android, com os mesmos
números. Mudou lá, muda o arquivo daqui (e o teste confere de novo).

| Caso | Entrada | Dia esperado |
| --- | --- | --- |
| Gasto às 23h30 em São Paulo | `2026-07-22T02:30:00Z`, `America/Sao_Paulo` | 2026-07-21 |
| Gasto às 23h30 em Lisboa | `2026-07-21T22:30:00Z`, `Europe/Lisbon` | 2026-07-21 |
| Gasto às 23h30 em Tóquio | `2026-07-21T14:30:00Z`, `Asia/Tokyo` | 2026-07-21 |
| Mesmo instante, fusos diferentes | `2026-07-21T22:30:00Z` em SP / Lisboa / Tóquio | 21 / 21 / 22 |
| Viagem que cruza fuso | viagem 21–23/07 criada em SP; gasto `2026-07-22T14:30:00Z` em Tóquio | dia 22; dias seguem 21–23 |
| Dia no fio | dia 2026-07-21, qualquer fuso | `data_local` `"2026-07-21"`, `data` `2026-07-21T00:00:00Z` |
| Resposta sem `data_local` | `2026-07-20T22:00:00Z` / `2026-07-21T03:00:00Z` / `2026-07-21T00:00:00Z` | 2026-07-21 nos três |
| Migração preserva o dia | `03:00Z` (SP), `22:00Z` de 20/07 (Paris), `00:00Z` | 2026-07-21 nos três; gasto e status intactos |

## 5. Fora desta regra

- Datas da fatura (`FaturaDTO`: compra, fechamento, vencimento) continuam
  `Date` no início do dia do aparelho (o `DatePicker` do vencimento precisa de
  `Date`); o texto `"yyyy-MM-dd"` passa pelo `DiaCivil` (`DiaFatura`), com o
  fuso do aparelho passado explicitamente — a mesma regra gregoriana e
  validada do `data_local`, sem um `DateFormatter` próprio.
- A data impressa no comprovante (`InterpretadorComprovante.encontrarData`) é
  conferida no calendário gregoriano; o calendário do aparelho (budista,
  japonês) só empresta o fuso.
- `FormularioViagem` (tela de nova viagem) trabalha com o `Date` do
  `DatePicker` e um `calendario` obrigatório; `idaDia`/`voltaDia` dão as datas
  de calendário que a viagem grava.
