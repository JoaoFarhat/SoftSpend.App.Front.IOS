import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// `docs/fuso-horario.md`: o dia da viagem é uma data de calendário pura
/// (`DiaCivil`, `"yyyy-MM-dd"`) no domínio, no banco e no fio. O fuso só entra
/// para converter um instante de verdade, sempre passado por quem chama.
///
/// Os vetores da §6 são os mesmos do Android (`DiaDoCalendarioTest`,
/// `DiaDoFusoTest`, `DiaSoftexDTOTest`). Todo fuso é fixo no teste: nada aqui
/// depende do fuso do CI.
@MainActor
struct DiaDoCalendarioTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    let userId = "usuario-teste"

    static func fuso(_ id: String) -> TimeZone { TimeZone(identifier: id)! }
    static func calendario(_ id: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = fuso(id)
        return cal
    }
    let saoPaulo = fuso("America/Sao_Paulo")
    let lisboa = fuso("Europe/Lisbon")
    let toquio = fuso("Asia/Tokyo")
    let paris = fuso("Europe/Paris")
    let honolulu = fuso("Pacific/Honolulu")
    let auckland = fuso("Pacific/Auckland")

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
    }

    // MARK: Apoio

    /// Instante a partir do texto ISO 8601 em UTC (`2026-07-22T02:30:00Z`).
    func instante(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    func diasLocais() throws -> [DiaSoftex] {
        try ModelContext(container).fetch(FetchDescriptor<DiaSoftex>())
    }

    func cicloSemDias(periodo: String, criadoEm: Date) -> CicloSoftex {
        let ciclo = CicloSoftex(valor_total: 1000, gasto_total: 0, periodo: periodo,
                                diaria: 100, titulo: "Sem dias", dias: [])
        ciclo.criadoEm = criadoEm
        return ciclo
    }

    func conferirIntervalo(periodo: String, criadoEm iso: String, ini: String, fim: String,
                           fuso: String = "America/Sao_Paulo") throws {
        let ciclo = cicloSemDias(periodo: periodo, criadoEm: try instante(iso))
        let intervalo = try #require(intervaloViagem(ciclo, calendario: Self.calendario(fuso)))
        #expect(intervalo.ini == DiaCivil.de(ini))
        #expect(intervalo.fim == DiaCivil.de(fim))
    }

    // MARK: §6 — gasto às 23h30 cai no dia certo

    @Test func gastoAs23h30EmSaoPauloCaiNoDia21() throws {
        let dia = DiaCivil(instante: try instante("2026-07-22T02:30:00Z"), fuso: saoPaulo)
        #expect(dia == DiaCivil.de("2026-07-21"))
    }

    @Test func gastoAs23h30EmLisboaCaiNoDia21() throws {
        let dia = DiaCivil(instante: try instante("2026-07-21T22:30:00Z"), fuso: lisboa)
        #expect(dia == DiaCivil.de("2026-07-21"))
    }

    @Test func gastoAs23h30EmToquioCaiNoDia21() throws {
        let dia = DiaCivil(instante: try instante("2026-07-21T14:30:00Z"), fuso: toquio)
        #expect(dia == DiaCivil.de("2026-07-21"))
    }

    /// O mesmo instante é 21 em São Paulo e em Lisboa, e já 22 em Tóquio.
    @Test func mesmoInstanteEmFusosDiferentes() throws {
        let momento = try instante("2026-07-21T22:30:00Z")
        #expect(DiaCivil(instante: momento, fuso: saoPaulo).texto == "2026-07-21")
        #expect(DiaCivil(instante: momento, fuso: lisboa).texto == "2026-07-21")
        #expect(DiaCivil(instante: momento, fuso: toquio).texto == "2026-07-22")
    }

    // MARK: §6 — viagem que cruza fuso

    /// Viagem 21–23/07 criada em São Paulo; o celular vai para Tóquio. O gasto
    /// de `2026-07-22T14:30:00Z` (23h30 em Tóquio) cai no dia 22, e a viagem
    /// continua 21–23 em qualquer fuso — inclusive a oeste (Honolulu), onde o
    /// dia guardado como instante antes escorregava para o dia anterior.
    @Test func viagemQueCruzaFusoMantemOsDias() throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: userId, valor_total: 300, gasto_total: 0,
                                periodo: "21/07 - 23/07", diaria: 100, titulo: "Tóquio")
        ctx.insert(ciclo)
        // Criada em São Paulo: as datas escolhidas no `DatePicker` (meia-noite
        // de lá) viram datas de calendário com o fuso de São Paulo.
        let idaEmSaoPaulo = try instante("2026-07-21T03:00:00Z")
        let ida = DiaCivil(instante: idaEmSaoPaulo, fuso: saoPaulo)
        for dia in ida.ate(ida.somando(dias: 2)) {
            let d = DiaSoftex(dia: dia, saldo: 100)
            ctx.insert(d)
            d.ciclo = ciclo
        }
        try ctx.save()

        let gasto = try instante("2026-07-22T14:30:00Z")
        let destino = try #require(RegistroApplePay.viagemEDia(
            para: gasto, userId: userId, ciclos: [ciclo], calendario: Self.calendario("Asia/Tokyo")))
        #expect(destino.dia.diaCivil == DiaCivil.de("2026-07-22"))

        for fuso in ["America/Sao_Paulo", "Asia/Tokyo", "Pacific/Honolulu", "Europe/Paris"] {
            let cal = Self.calendario(fuso)
            let resumo = ResumoViagem(ciclo: ciclo, hoje: gasto, calendario: cal)
            #expect(resumo.dias.map(\.data.texto) == ["2026-07-21", "2026-07-22", "2026-07-23"], "\(fuso)")
            #expect(intervaloViagem(ciclo, calendario: cal).map { [$0.ini.texto, $0.fim.texto] }
                    == ["2026-07-21", "2026-07-23"], "\(fuso)")
        }
    }

    /// Editar a viagem com as mesmas datas depois de trocar de fuso não apaga
    /// nem cria dia (antes, o dia "saía" do intervalo e ia embora com os gastos).
    @Test func editarComAsMesmasDatasEmOutroFusoNaoMexeNosDias() async throws {
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = {}
        vm.modelContext = ModelContext(container)
        let ida = DiaCivil(instante: try instante("2026-07-21T03:00:00Z"), fuso: saoPaulo)
        let volta = ida.somando(dias: 2)
        try await vm.createNewCiclo(inicio: ida, fim: volta, totalValue: 300, titulo: "Paris")
        let ciclo = try #require(vm.allCiclos.first)
        ciclo.backendId = 99
        let antes = Set((ciclo.dias ?? []).map(\.id))

        // Em Paris, a tela converte as mesmas datas com o fuso de lá: são as
        // mesmas datas de calendário.
        let idaEmParis = DiaCivil(instante: ida.inicio(no: paris), fuso: paris)
        let novos = vm.createAllDiasLoteRequest(de: idaEmParis, ate: idaEmParis.somando(dias: 2))
        let editado = CicloSoftex(userId: ciclo.userId, valor_total: 300, gasto_total: 0,
                                  periodo: ciclo.periodo, diaria: 100, titulo: "Paris")
        try await vm.editCiclo(cicloId: 99, ciclo: editado, dias: novos)

        let vivos = (ciclo.dias ?? []).filter { $0.deletadoEm == nil }
        #expect(Set(vivos.map(\.id)) == antes)
        #expect(vivos.map(\.diaCivil.texto).sorted() == ["2026-07-21", "2026-07-22", "2026-07-23"])
    }

    // MARK: Ano do período sem dias locais

    @Test func viagemDeJaneiroCriadaEmDezembroCaiNoAnoSeguinte() throws {
        try conferirIntervalo(periodo: "10/01 - 20/01", criadoEm: "2026-12-15T12:00:00Z",
                              ini: "2027-01-10", fim: "2027-01-20")
    }

    @Test func viagemDeDezembroCriadaEmJaneiroCaiNoAnoAnterior() throws {
        try conferirIntervalo(periodo: "20/12 - 28/12", criadoEm: "2027-01-05T12:00:00Z",
                              ini: "2026-12-20", fim: "2026-12-28")
    }

    @Test func viagemDeJulhoCriadaEmJulhoCaiNoMesmoAno() throws {
        try conferirIntervalo(periodo: "20/07 - 25/07", criadoEm: "2026-07-10T12:00:00Z",
                              ini: "2026-07-20", fim: "2026-07-25")
    }

    @Test func viagemQueViraOAnoMantemAVoltaNoAnoSeguinte() throws {
        try conferirIntervalo(periodo: "28/12 - 03/01", criadoEm: "2026-12-20T12:00:00Z",
                              ini: "2026-12-28", fim: "2027-01-03")
    }

    @Test func anoInvalidoParaAIdaEPulado() throws {
        try conferirIntervalo(periodo: "29/02 - 02/03", criadoEm: "2027-12-10T12:00:00Z",
                              ini: "2028-02-29", fim: "2028-03-02")
    }

    @Test func criadoEmNaViradaUtcUsaODiaDoFusoDoCalendario() throws {
        let criado = "2027-01-01T02:30:00Z"
        #expect(DiaCivil(instante: try instante(criado), fuso: saoPaulo).ano == 2026)
        try conferirIntervalo(periodo: "20/12 - 28/12", criadoEm: criado,
                              ini: "2026-12-20", fim: "2026-12-28")
        let bissexto = cicloSemDias(periodo: "29/02 - 02/03", criadoEm: try instante(criado))
        #expect(intervaloViagem(bissexto, calendario: Self.calendario("America/Sao_Paulo")) == nil)
    }

    @Test func empateEntreDoisAnosFicaComOMaisNovo() throws {
        try conferirIntervalo(periodo: "01/03 - 05/03", criadoEm: "2027-08-31T12:00:00Z",
                              ini: "2028-03-01", fim: "2028-03-05")
    }

    @Test func cicloDoInicioEncontraViagemDeJaneiroCriadaEmDezembro() throws {
        let janeiro = cicloSemDias(periodo: "10/01 - 20/01",
                                   criadoEm: try instante("2026-12-15T12:00:00Z"))
        let dezembro = cicloSemDias(periodo: "20/12 - 28/12",
                                    criadoEm: try instante("2026-12-01T12:00:00Z"))
        let hoje = try instante("2027-01-12T15:00:00Z")
        #expect(cicloDoInicio([dezembro, janeiro], hoje: hoje,
                              calendario: Self.calendario("America/Sao_Paulo")) === janeiro)
    }

    // MARK: §6 — dia no fio

    /// `data_local` = a data; `data` = `…T00:00:00Z` da mesma data, que o
    /// servidor antigo lê em UTC e acerta. Não depende do fuso do aparelho.
    @Test func diaNoFioLevaDataLocalEMeiaNoiteUTC() throws {
        let pedido = DiaLoteRequest(clientId: "c1", dia: DiaCivil.de("2026-07-21"))
        #expect(pedido.dataLocal == "2026-07-21")
        #expect(pedido.data == (try instante("2026-07-21T00:00:00Z")))

        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        let json = try #require(String(data: try codificador.encode(pedido), encoding: .utf8))
        #expect(json.contains(#""data_local":"2026-07-21""#))
        #expect(json.contains(#""data":"2026-07-21T00:00:00Z""#))
    }

    // MARK: §6 — resposta com e sem data_local

    /// Com `data_local`, ele é o dia — qualquer que seja o instante `data`
    /// (aqui a meia-noite de Paris, 22:00Z do dia 20).
    @Test func respostaComDataLocalUsaADataDeCalendario() throws {
        let dto = DiaSoftexResponse(id: 1, clientId: "c1", data: try instante("2026-07-20T22:00:00Z"),
                                    dataLocal: "2026-07-21", saldo: 100, gastos: nil)
        #expect(DiaSoftex(from: dto).diaCivil == DiaCivil.de("2026-07-21"))
    }

    /// Sem `data_local` (servidor antigo), a meia-noite de qualquer fuso cai no
    /// dia certo pela regra do servidor (hora UTC ≥ 11 → dia seguinte).
    @Test(arguments: ["2026-07-20T22:00:00Z", "2026-07-21T03:00:00Z", "2026-07-21T00:00:00Z"])
    func respostaSemDataLocalCaiNoDia21(iso: String) throws {
        let dto = DiaSoftexResponse(id: 1, clientId: "c1", data: try instante(iso),
                                    dataLocal: nil, saldo: 100, gastos: nil)
        #expect(DiaSoftex(from: dto).diaCivil == DiaCivil.de("2026-07-21"))
        // `data_local` ilegível cai na mesma regra, sem derrubar a leitura.
        let ilegivel = DiaSoftexResponse(id: 1, clientId: "c1", data: try instante(iso),
                                         dataLocal: "nao-e-data", saldo: 100, gastos: nil)
        #expect(DiaSoftex(from: ilegivel).diaCivil == DiaCivil.de("2026-07-21"))
    }

    /// A tabela da regra do servidor (`docs/data-do-dia.md` §4).
    @Test func regraDoServidorPelaHoraUTC() throws {
        #expect(DiaCivil.doInstanteDoServidor(try instante("2026-07-21T00:00:00Z")).texto == "2026-07-21")
        #expect(DiaCivil.doInstanteDoServidor(try instante("2026-07-21T03:00:00Z")).texto == "2026-07-21")
        #expect(DiaCivil.doInstanteDoServidor(try instante("2026-07-21T10:00:00Z")).texto == "2026-07-21")
        #expect(DiaCivil.doInstanteDoServidor(try instante("2026-07-20T11:00:00Z")).texto == "2026-07-21")
        #expect(DiaCivil.doInstanteDoServidor(try instante("2026-07-20T22:00:00Z")).texto == "2026-07-21")
        #expect(DiaCivil.doInstanteDoServidor(try instante("2026-07-20T18:30:00Z")).texto == "2026-07-21")
    }

    // MARK: §6 — migração preserva o dia (regra pura; o banco está em MigracaoV3Tests)

    /// Os três instantes antigos (meia-noite de São Paulo, de Paris e UTC do
    /// dia 21) viram 21/07 com o aparelho em qualquer fuso.
    @Test func migracaoPreservaODiaEmQualquerFuso() throws {
        let antigos = try ["2026-07-21T03:00:00Z", "2026-07-20T22:00:00Z", "2026-07-21T00:00:00Z"].map(instante)
        for fuso in [saoPaulo, paris, honolulu, auckland, toquio] {
            for antigo in antigos {
                #expect(DiaCivil.migrado(instante: antigo, fusoDoAparelho: fuso).texto == "2026-07-21",
                        "\(antigo) em \(fuso.identifier)")
            }
        }
    }

    /// Meia-noite no fuso atual do aparelho é exatamente o dia que a tela
    /// mostra hoje — vale mesmo onde a regra do servidor erraria (Samoa,
    /// UTC−11: meia-noite de 21/07 é 11:00Z do dia 21).
    @Test func migracaoUsaOFusoDoAparelhoQuandoEraMeiaNoiteLa() throws {
        let samoa = Self.fuso("Pacific/Pago_Pago")
        let meiaNoite = try instante("2026-07-21T11:00:00Z")
        #expect(DiaCivil.migrado(instante: meiaNoite, fusoDoAparelho: samoa).texto == "2026-07-21")
    }

    // MARK: DiaCivil — texto, conta e validação

    @Test func textoIdaEVolta() {
        let dia = DiaCivil.de("2024-02-29")
        #expect(dia.texto == "2024-02-29")
        #expect(DiaCivil(texto: dia.texto) == dia)
    }

    /// Texto fora do formato (ou data inexistente, como 30/02) devolve `nil`
    /// em vez de derrubar a decodificação da resposta.
    @Test func textoForaDoFormatoEhNil() {
        for invalido in ["21/07/2026", "2026-7-21", "2026-13-01", "2026-02-30", "2026-13-40",
                         "hoje", "2026-07-21T00:00:00Z", "", "+026-07-21"] {
            #expect(DiaCivil(texto: invalido) == nil, "\(invalido)")
        }
    }

    @Test func somarEContarDiasAtravessaMesEAno() {
        let natal = DiaCivil.de("2026-12-28")
        #expect(natal.somando(dias: 5).texto == "2027-01-02")
        #expect(natal.somando(dias: -28).texto == "2026-11-30")
        #expect(natal.dias(ate: DiaCivil.de("2027-01-02")) == 5)
        #expect(DiaCivil.de("2026-07-23").ate(DiaCivil.de("2026-07-21")).isEmpty)
        #expect(DiaCivil.de("2026-07-21").ate(DiaCivil.de("2026-07-23")).map(\.texto)
                == ["2026-07-21", "2026-07-22", "2026-07-23"])
    }

    /// A ordem do texto é a ordem do calendário (o `SortDescriptor(\.dataLocal)`
    /// depende disso).
    @Test func ordemDoTextoEhADoCalendario() {
        let datas = ["2026-07-09", "2026-07-10", "2026-12-01", "2027-01-01"].map(DiaCivil.de)
        #expect(datas == datas.sorted())
        #expect(datas.map(\.texto) == datas.map(\.texto).sorted())
    }

    /// `inicio(no:)` é a meia-noite do fuso pedido; volta à mesma data.
    @Test func inicioNoFusoVoltaAMesmaData() {
        let dia = DiaCivil.de("2026-07-21")
        for fuso in [saoPaulo, paris, auckland, honolulu] {
            #expect(DiaCivil(instante: dia.inicio(no: fuso), fuso: fuso) == dia)
        }
    }

    // MARK: Sync

    /// Edição feita durante o envio não é sobrescrita pela resposta (a guarda
    /// compara a data de calendário com a da foto): o dia é reenviado. Como o
    /// servidor não recalcula o `data_local` de um `client_id` já criado, as
    /// passadas seguintes convergem para a data que ele tem.
    @Test func edicaoDuranteOEnvioConvergeParaADataDoServidor() async throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 100, gasto_total: 0,
            periodo: "21/07 - 21/07", diaria: 100, titulo: "Paris", dias: []
        )
        ctx.insert(ciclo)
        let original = DiaCivil.de("2026-07-21")
        let dia = DiaSoftex(dia: original, saldo: 100)
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()

        let portao = api.segurar(.postDiasLote)
        let syncActor = SyncActor(modelContainer: container, api: api)
        let usuario = userId
        let tarefa = Task { await syncActor.sync(agora: .now, sessao: ControleDeSessao().abrir(userId: usuario)) }
        await portao.aguardarChegada()

        // Como a tela faria: muda a data do dia com o pedido em voo.
        let edicao = ModelContext(container)
        let emVoo = try #require(try edicao.fetch(FetchDescriptor<DiaSoftex>()).first)
        let editada = original.somando(dias: 100)
        emVoo.diaCivil = editada
        try edicao.save()
        await portao.liberar()

        _ = await tarefa.value
        let gravado = try #require(try diasLocais().first)
        #expect(gravado.syncStatus == .synced)
        #expect(gravado.diaCivil == original)
        #expect(gravado.diaCivil != editada)
    }
}
