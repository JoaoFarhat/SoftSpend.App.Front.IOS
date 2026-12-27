import Testing
import Foundation
import SwiftData
@testable import SoftSpend

// Em série com as outras suítes do usuário global (o `CiclosViewModel` casa os
// ciclos pelo usuário logado): ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// O gasto e a viagem lidos do servidor ficam com a hora em que foram criados,
/// não a da leitura (`docs/hora-do-gasto.md` do servidor, §2 e §5, decisões 3
/// e 6). O `criadoEm` já é persistido: não há `@Model` novo nem V7. Molde do
/// `RespostaAtrasadaTests`.
@MainActor
struct HoraDoServidorTests {
    let container: ModelContainer
    let ctx: ModelContext
    let userId: String
    let api = FakeSyncAPI()
    let crypto = ComprovanteCrypto(armazem: ArmazemDeChaveFalso())

    /// 13:42, 14:05 e 14:30 do mesmo dia, em UTC.
    static let h1342 = DatasDaAPI.ler("2026-12-27T13:42:00Z")!
    static let h1405 = DatasDaAPI.ler("2026-12-27T14:05:00Z")!
    static let h1430 = DatasDaAPI.ler("2026-12-27T14:30:00Z")!

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    // MARK: Apoio

    struct Viagem {
        let ciclo: CicloSoftex
        let dia: DiaSoftex
        let gasto: GastosDia
    }

    /// Viagem 7 sincronizada: um dia (50) e um gasto (5) de R$ 40 cuja cópia
    /// foi montada às 14:05 (a hora da leitura, no aparelho de antes).
    func viagemSincronizada(status: SyncStatus = .synced) throws -> Viagem {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 40,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Viagem 7", dias: []
        )
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ciclo.criadoEm = Self.h1405
        ctx.insert(ciclo)

        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 60)
        dia.backendId = 50
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo

        let gasto = GastosDia(valor: 40, titulo: "Jantar", categoria: .ALIMENTACAO, dia: dia)
        gasto.backendId = 5
        gasto.syncStatus = status
        gasto.criadoEm = Self.h1405
        ctx.insert(gasto)

        try ctx.save()
        return Viagem(ciclo: ciclo, dia: dia, gasto: gasto)
    }

    func gastoDoServidor(id: Int = 5, valor: Decimal = 40, titulo: String = "Jantar",
                         criadoEm: Date?) -> GastosDiaResponse {
        GastosDiaResponse(
            id: id, clientId: nil, dia_id: 50, valor: valor, titulo: titulo,
            categoria: .ALIMENTACAO, comprovante_url: nil,
            openFinanceStatus: nil, openFinanceMatch: nil,
            criado_em: criadoEm
        )
    }

    /// O dia como vem do `GET /ciclos/{id}/dias`.
    func diaDoServidor(_ dia: DiaSoftex, gastos: [GastosDiaResponse]) -> DiaSoftex {
        DiaSoftex(from: DiaSoftexResponse(
            id: dia.backendId, clientId: dia.clientId, data: dia.diaCivil.meiaNoiteUTC,
            dataLocal: dia.diaCivil.texto, saldo: 60, gastos: gastos
        ))
    }

    /// A viagem como vem do `GET /ciclos/resumo`.
    func cicloDoServidor(titulo: String = "Viagem 7", periodo: String = "01/09 - 03/09",
                         criadoEm: Date?) -> CicloSoftex {
        CicloSoftex(from: CicloResponse(
            id: 7, clientId: nil, valor_total: 300, gasto_total: 40, periodo: periodo,
            diaria: 100, titulo: titulo, dias: nil, criado_em: criadoEm
        ))
    }

    func viewModel(api: FakeListasAPI, aberta viagem: Viagem? = nil) -> CiclosViewModel {
        let vm = CiclosViewModel(api: api, estaConectado: { true }, observarRede: false)
        vm.pedirEnvio = {}
        vm.modelContext = ctx
        if let viagem {
            vm.allCiclos = [viagem.ciclo]
            vm.atualCiclo = viagem.ciclo
        }
        return vm
    }

    func lerDias(_ viagem: Viagem, servidor: [GastosDiaResponse]) async {
        let api = FakeListasAPI(paginas: [], dias: [diaDoServidor(viagem.dia, gastos: servidor)])
        let vm = viewModel(api: api, aberta: viagem)
        await vm.loadMoreDias(cicloId: 7)
        await vm.loadMoreDiasTask?.value
    }

    func comUsuarioLogado(_ corpo: () async throws -> Void) async rethrows {
        let anterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(id: userId, nome: "Teste", username: "teste", email: "t@t.com")
        defer { AuthService.shared.currentUser = anterior }
        try await corpo()
    }

    func sync() async -> Int {
        await SyncActor(modelContainer: container, api: api, crypto: crypto)
            .sync(agora: .now, sessao: ControleDeSessao().abrir(userId: userId), forcar: true)
    }

    /// O corpo como sai pelo `NetworkManager` (o `encoder()` do `DatasDaAPI`).
    func corpo<T: Encodable>(_ valor: T) throws -> [String: Any] {
        let dados = try DatasDaAPI.encoder().encode(valor)
        return try #require(try JSONSerialization.jsonObject(with: dados) as? [String: Any])
    }

    /// Viagem → dia → gasto criados sem internet, com as horas dadas.
    func criarLocal(horaViagem: Date, horaGasto: Date) throws {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 55,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Congresso", dias: []
        )
        ciclo.criadoEm = horaViagem
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 100)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let gasto = GastosDia(valor: 55, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        gasto.criadoEm = horaGasto
        ctx.insert(gasto)
        try ctx.save()
    }

    // MARK: Função pura

    @Test func ficaAMenorDasDuasHoras() {
        #expect(HoraDoServidor.menor(Self.h1405, Self.h1342) == Self.h1342)
        #expect(HoraDoServidor.menor(Self.h1405, Self.h1430) == Self.h1405)
        #expect(HoraDoServidor.menor(Self.h1405, nil) == Self.h1405)
        #expect(HoraDoServidor.menor(Self.h1405, Self.h1405) == Self.h1405)
    }

    // MARK: Leitura do fio

    /// Ausente, `null`, texto ilegível ou outro tipo viram `nil`, e a lista
    /// inteira continua sendo lida.
    @Test func horaDoGastoAusenteNulaOuIlegivelNaoDerrubaALista() throws {
        let json = """
        [
          {"id": 1, "dia_id": 50, "valor": 10, "titulo": "A", "categoria": "ALIMENTACAO",
           "criado_em": "2026-12-27T13:42:00Z"},
          {"id": 2, "dia_id": 50, "valor": 10, "titulo": "B", "categoria": "ALIMENTACAO"},
          {"id": 3, "dia_id": 50, "valor": 10, "titulo": "C", "categoria": "ALIMENTACAO",
           "criado_em": null},
          {"id": 4, "dia_id": 50, "valor": 10, "titulo": "D", "categoria": "ALIMENTACAO",
           "criado_em": "ontem à tarde"},
          {"id": 5, "dia_id": 50, "valor": 10, "titulo": "E", "categoria": "ALIMENTACAO",
           "criado_em": 1798378920},
          {"id": 6, "dia_id": 50, "valor": 10, "titulo": "F", "categoria": "ALIMENTACAO",
           "criado_em": "2026-12-27T13:42:00.123456"}
        ]
        """
        let lista = try DatasDaAPI.decoder().decode([GastosDiaResponse].self, from: Data(json.utf8))
        try #require(lista.count == 6)
        #expect(lista[0].criado_em == Self.h1342)
        #expect(lista[1].criado_em == nil)
        #expect(lista[2].criado_em == nil)
        #expect(lista[3].criado_em == nil)
        #expect(lista[4].criado_em == nil)
        // Fração sem fuso não é um dos formatos do fio (`DatasDaAPI.ler`).
        #expect(lista[5].criado_em == nil)

        // Sem a hora, o gasto montado não guarda nenhuma hora do servidor.
        #expect(GastosDia(from: lista[0]).criadoEm == Self.h1342)
        #expect(GastosDia(from: lista[0]).criadoEmDoServidor == Self.h1342)
        #expect(GastosDia(from: lista[1]).criadoEmDoServidor == nil)
        #expect(lista[0].toGastosDia().criadoEm == Self.h1342)
        #expect(lista[3].toGastosDia().criadoEmDoServidor == nil)
    }

    @Test func horaDaViagemAusenteNulaOuIlegivelNaoDerrubaALista() throws {
        let json = """
        [
          {"id": 1, "valor_total": 300, "gasto_total": 0, "periodo": "01/09 - 03/09",
           "diaria": 100, "titulo": "A", "criado_em": "2026-12-27T13:42:00Z"},
          {"id": 2, "valor_total": 300, "gasto_total": 0, "periodo": "01/09 - 03/09",
           "diaria": 100, "titulo": "B"},
          {"id": 3, "valor_total": 300, "gasto_total": 0, "periodo": "01/09 - 03/09",
           "diaria": 100, "titulo": "C", "criado_em": null},
          {"id": 4, "valor_total": 300, "gasto_total": 0, "periodo": "01/09 - 03/09",
           "diaria": 100, "titulo": "D", "criado_em": "27/12/2026"}
        ]
        """
        let lista = try DatasDaAPI.decoder().decode([CicloResponse].self, from: Data(json.utf8))
        try #require(lista.count == 4)
        #expect(lista.map(\.criado_em) == [Self.h1342, nil, nil, nil])
        #expect(CicloSoftex(from: lista[0]).criadoEm == Self.h1342)
        #expect(CicloSoftex(from: lista[3]).criadoEmDoServidor == nil)
    }

    // MARK: Leitura dos dias (`fetchDias`)

    @Test func copiaLidaDepoisFicaComAHoraDoServidor() async throws {
        let viagem = try viagemSincronizada()
        await lerDias(viagem, servidor: [gastoDoServidor(criadoEm: Self.h1342)])
        #expect(viagem.gasto.criadoEm == Self.h1342)
        #expect(viagem.gasto.syncStatus == .synced)
    }

    @Test func horaDoServidorMaisNovaNaoEmpurraAHoraLocal() async throws {
        let viagem = try viagemSincronizada()
        await lerDias(viagem, servidor: [gastoDoServidor(criadoEm: Self.h1430)])
        #expect(viagem.gasto.criadoEm == Self.h1405)
    }

    @Test func semHoraDoServidorFicaAHoraLocal() async throws {
        let viagem = try viagemSincronizada()
        await lerDias(viagem, servidor: [gastoDoServidor(criadoEm: nil)])
        #expect(viagem.gasto.criadoEm == Self.h1405)
    }

    /// Edição pendente: a hora é corrigida (não é editável nem vai no `PUT`),
    /// mas título, valor e status ficam como o aparelho tem.
    @Test func copiaPendenteEditadaCorrigeSoAHora() async throws {
        let viagem = try viagemSincronizada(status: .pending)
        viagem.gasto.titulo = "Jantar editado"
        viagem.gasto.valor = 50
        try ctx.save()

        await lerDias(viagem, servidor: [gastoDoServidor(valor: 40, titulo: "Jantar", criadoEm: Self.h1342)])

        #expect(viagem.gasto.criadoEm == Self.h1342)
        #expect(viagem.gasto.titulo == "Jantar editado")
        #expect(viagem.gasto.valor == 50)
        #expect(viagem.gasto.syncStatus == .pending)
    }

    @Test func gastoNovoDoServidorEntraComAHoraDoServidor() async throws {
        let viagem = try viagemSincronizada()
        await lerDias(viagem, servidor: [
            gastoDoServidor(criadoEm: nil),
            gastoDoServidor(id: 6, valor: 15, titulo: "Táxi", criadoEm: Self.h1342),
        ])
        let novo = try #require(try ctx.fetch(FetchDescriptor<GastosDia>()).first { $0.backendId == 6 })
        #expect(novo.criadoEm == Self.h1342)
    }

    // MARK: Leitura da viagem (`fetchCicloResumo`)

    @Test func viagemLidaFicaComAHoraDoServidor() async throws {
        try await comUsuarioLogado {
            let viagem = try viagemSincronizada()
            let api = FakeListasAPI(
                paginas: [[cicloDoServidor(criadoEm: Self.h1342)]],
                dias: [diaDoServidor(viagem.dia, gastos: [gastoDoServidor(criadoEm: nil)])]
            )
            let vm = viewModel(api: api)
            vm.fetchCiclosResumo()
            await vm.loadCiclosTask?.value
            await vm.loadMoreDiasTask?.value

            #expect(viagem.ciclo.criadoEm == Self.h1342)
        }
    }

    @Test func viagemPendenteCorrigeSoAHora() async throws {
        try await comUsuarioLogado {
            let viagem = try viagemSincronizada()
            viagem.ciclo.titulo = "Paris"
            viagem.ciclo.syncStatus = .pending
            try ctx.save()
            let vm = viewModel(api: FakeListasAPI(paginas: [], dias: []))

            try vm.salvarOuAtualizarCicloLocal(cicloDoServidor(titulo: "Viagem 7", criadoEm: Self.h1342))

            #expect(viagem.ciclo.criadoEm == Self.h1342)
            #expect(viagem.ciclo.titulo == "Paris")
            #expect(viagem.ciclo.syncStatus == .pending)

            // Mais nova que a local: não empurra para a frente.
            try vm.salvarOuAtualizarCicloLocal(cicloDoServidor(titulo: "Viagem 7", criadoEm: Self.h1430))
            #expect(viagem.ciclo.criadoEm == Self.h1342)
        }
    }

    /// Viagem sem dias: o ano do `periodo` sai do `criadoEm`. Lida no fim de
    /// 2026 de uma viagem criada em dez/2025, a hora da leitura escolheria
    /// 2026; a do servidor acha 2025.
    @Test func viagemSemDiasAchaOAnoPelaHoraDoServidor() async throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(identifier: "UTC"))
        let criadaEm = try #require(DatasDaAPI.ler("2025-12-20T12:00:00Z"))

        let lida = cicloDoServidor(periodo: "28/12 - 03/01", criadoEm: criadaEm)
        let intervalo = try #require(intervaloViagem(lida, calendario: calendario))
        #expect(intervalo.ini == DiaCivil.de("2025-12-28"))
        #expect(intervalo.fim == DiaCivil.de("2026-01-03"))

        // A cópia que já estava no aparelho (montada na leitura de hoje) se
        // corrige no upsert.
        try await comUsuarioLogado {
            let local = CicloSoftex(
                userId: userId, valor_total: 300, gasto_total: 0,
                periodo: "28/12 - 03/01", diaria: 100, titulo: "Viagem 7", dias: []
            )
            local.backendId = 7
            local.syncStatus = .synced
            local.criadoEm = try #require(DatasDaAPI.ler("2026-12-27T14:05:00Z"))
            ctx.insert(local)
            try ctx.save()
            #expect(intervaloViagem(local, calendario: calendario)?.ini == DiaCivil.de("2026-12-28"))

            let vm = viewModel(api: FakeListasAPI(paginas: [], dias: []))
            try vm.salvarOuAtualizarCicloLocal(cicloDoServidor(periodo: "28/12 - 03/01", criadoEm: criadaEm))
            #expect(intervaloViagem(local, calendario: calendario)?.ini == DiaCivil.de("2025-12-28"))
        }
    }

    // MARK: Envio

    /// O `POST` leva a hora do aparelho; o `PUT` nunca leva.
    @Test func postLevaAHoraEPutNao() async throws {
        try criarLocal(horaViagem: Self.h1342, horaGasto: Self.h1405)
        _ = await sync()

        try #require(api.ciclos.count == 1 && api.gastos.count == 1)
        #expect(api.ciclos[0].criadoEm == Self.h1342)
        #expect(api.gastos[0].criadoEm == Self.h1405)

        guard case .criar(let postCiclo)? = api.pedidosCiclo.first else {
            Issue.record("a viagem não subiu por POST"); return
        }
        #expect(try corpo(postCiclo)["criado_em"] as? String == "2026-12-27T13:42:00Z")
        guard case .criar(let postGasto)? = api.pedidosGasto.first else {
            Issue.record("o gasto não subiu por POST"); return
        }
        #expect(try corpo(postGasto)["criado_em"] as? String == "2026-12-27T14:05:00Z")

        // Edita a viagem e o gasto: os `PUT` saem sem a chave.
        api.limparChamadas()
        // Contexto novo: o `SyncActor` gravou o `backendId` em outro.
        let edicao = ModelContext(container)
        let ciclo = try #require(try edicao.fetch(FetchDescriptor<CicloSoftex>()).first)
        let gasto = try #require(try edicao.fetch(FetchDescriptor<GastosDia>()).first)
        try #require(ciclo.backendId != nil && gasto.backendId != nil)
        ciclo.titulo = "Congresso 2"
        ciclo.syncStatus = .pending
        gasto.titulo = "Almoço 2"
        gasto.syncStatus = .pending
        try edicao.save()
        _ = await sync()

        guard case .editar(_, let putCiclo)? = api.pedidosCiclo.last else {
            Issue.record("a edição da viagem não subiu por PUT"); return
        }
        let corpoPutCiclo = try corpo(putCiclo)
        #expect(corpoPutCiclo["criado_em"] == nil)
        guard case .editar(_, let putGasto)? = api.pedidosGasto.last else {
            Issue.record("a edição do gasto não subiu por PUT"); return
        }
        let corpoPutGasto = try corpo(putGasto)
        #expect(corpoPutGasto["criado_em"] == nil)
        // O servidor (falso) continua com a hora do `POST`.
        #expect(api.gastos[0].criadoEm == Self.h1405)
    }

    /// A compra do Apple Pay que esperou na fila sobe com a hora da compra.
    @Test func compraDoApplePaySobeComAHoraDaCompra() async throws {
        let arquivo = FileManager.default.temporaryDirectory
            .appendingPathComponent("fila-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: arquivo) }
        let fila = ComprasAguardandoViagem(arquivo: arquivo)
        let recebida = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 2 * 86_400).rounded(.down))
        let compra = CompraAguardandoViagem(
            id: UUID(), userId: userId, valor: 30, estabelecimento: "Padaria",
            cartao: nil, categoria: .OUTROS, recebidaEm: recebida
        )
        try fila.adicionar(compra)

        let ciclo = CicloSoftex(userId: userId, valor_total: 300, gasto_total: 0,
                                periodo: "01/09 - 03/09", diaria: 100, titulo: "Cuiabá, MT", dias: [])
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 100)
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()

        try RegistroApplePay.lancar(compra, em: dia, contexto: ctx, fila: fila, semEspaco: false)
        _ = await sync()

        try #require(api.gastos.count == 1)
        #expect(api.gastos[0].criadoEm == recebida)
    }
}

}  // extension UsuarioGlobalTests
