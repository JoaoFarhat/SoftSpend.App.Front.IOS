import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// P3 de `docs/tratamento-erros-rede.md`: três falhas seguidas de transporte
/// (`URLError`) ou `5xx`, em itens diferentes, indicam servidor/rede fora e
/// interrompem a rodada. Os três que falharam ficam com o backoff normal; os
/// ainda não tentados ficam como estavam.
@MainActor
struct ServidorForaSyncTests {
    static let erro503 = APIError.serverError(message: "Indisponível", requestId: "r1", statusCode: 503)
    static let erro422 = APIError.serverError(message: "Conteúdo recusado", requestId: "r1", statusCode: 422)

    let container: ModelContainer
    let api = FakeSyncAPI()
    let userId = "usuario-teste"

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
    }

    // MARK: Apoio

    /// Ciclo e dia já sincronizados; o log de chamadas é zerado para o teste
    /// enxergar só os gastos que serão enviados depois.
    func criarViagemSincronizada() async throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Cuiabá, MT", dias: []
        )
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 100)
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()

        #expect(await sync() == 0)
        try #require(api.ciclos.count == 1 && api.dias.count == 1)
        api.limparChamadas()
    }

    /// Gastos pendentes no dia sincronizado, com `criadoEm` estável para a
    /// ordem das chamadas ser previsível.
    func adicionarGastos(_ quantidade: Int) throws {
        let ctx = ModelContext(container)
        let dia = try #require(try ctx.fetch(FetchDescriptor<DiaSoftex>()).first)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for indice in 0..<quantidade {
            let gasto = GastosDia(
                valor: Decimal((indice + 1) * 10),
                titulo: "Gasto \(indice + 1)",
                categoria: .ALIMENTACAO,
                dia: dia
            )
            gasto.criadoEm = base.addingTimeInterval(TimeInterval(indice))
            ctx.insert(gasto)
        }
        try ctx.save()
    }

    func gastosLocais() throws -> [GastosDia] {
        try ModelContext(container).fetch(
            FetchDescriptor<GastosDia>(sortBy: [SortDescriptor(\.criadoEm)])
        )
    }

    func sync(agora: Date = .now, forcar: Bool = false) async -> Int {
        await SyncActor(modelContainer: container, api: api).sync(agora: agora, sessao: ControleDeSessao().abrir(userId: userId), forcar: forcar)
    }

    /// Os três primeiros falharam com backoff normal; o quarto nem foi tentado.
    func esperarFreioAntesDoQuartoGasto() throws {
        let locais = try gastosLocais()
        try #require(locais.count == 4)
        for gasto in locais.prefix(3) {
            #expect(gasto.syncStatus == .failed)
            #expect(gasto.tentativas == 1)
            #expect(gasto.syncError != nil)
            #expect(gasto.proximaTentativaEm != nil)
        }
        let quarto = locais[3]
        #expect(quarto.titulo == "Gasto 4")
        #expect(quarto.syncStatus == .pending)
        #expect(quarto.tentativas == 0)
        #expect(quarto.proximaTentativaEm == nil)
        #expect(quarto.syncError == nil)
    }

    // MARK: Testes

    /// Três `URLError` seguidos, em três gastos diferentes, fecham a rodada:
    /// o quarto não recebe chamada, tentativa nem hora nova.
    @Test func tresErrosDeRedeSeguidosInterrompemAntesDoQuartoGasto() async throws {
        try await criarViagemSincronizada()
        try adicionarGastos(4)
        api.falhar(.postGasto, com: URLError(.timedOut))

        let restantes = await sync()

        #expect(restantes == 4)
        #expect(api.chamadas == [.postGasto, .postGasto, .postGasto])
        #expect(api.gastos.isEmpty)
        try esperarFreioAntesDoQuartoGasto()
    }

    /// O sucesso do segundo gasto zera a sequência: falha, sucesso, falha,
    /// falha não chega a três seguidas, então o quarto também é tentado.
    @Test func falhaSucessoFalhaFalhaNaoInterrompeARodada() async throws {
        try await criarViagemSincronizada()
        try adicionarGastos(4)
        api.roteirizar(.postGasto, erros: [
            URLError(.timedOut), nil, URLError(.timedOut), URLError(.timedOut)
        ])

        let restantes = await sync()

        #expect(restantes == 3)
        #expect(api.chamadas == [.postGasto, .postGasto, .postGasto, .postGasto])
        #expect(api.gastos.count == 1)
        let locais = try gastosLocais()
        #expect(locais.map(\.syncStatus) == [.failed, .synced, .failed, .failed])
    }

    /// `503` é falha de servidor e conta para o freio, como o timeout.
    @Test func tres503SeguidosInterrompemAntesDoQuartoGasto() async throws {
        try await criarViagemSincronizada()
        try adicionarGastos(4)
        api.falhar(.postGasto, com: Self.erro503)

        let restantes = await sync()

        #expect(restantes == 4)
        #expect(api.chamadas == [.postGasto, .postGasto, .postGasto])
        try esperarFreioAntesDoQuartoGasto()
    }

    /// `422` é recusa de conteúdo: falha o item com backoff, mas não conta
    /// para o freio nem zera a sequência. Os quatro gastos são tentados.
    @Test func tres422SeguidosNaoInterrompemARodada() async throws {
        try await criarViagemSincronizada()
        try adicionarGastos(4)
        api.falhar(.postGasto, com: Self.erro422)

        let restantes = await sync()

        #expect(restantes == 4)
        #expect(api.chamadas == [.postGasto, .postGasto, .postGasto, .postGasto])
        let locais = try gastosLocais()
        #expect(locais.allSatisfy { $0.syncStatus == .failed && $0.tentativas == 1 })
    }

    /// Caso 10 do §7: editar um item já em backoff não apaga `tentativas` nem
    /// `proximaTentativaEm` na hora da edição; como toda alteração local chama
    /// `sync(forcar: true)`, ele é tentado na hora mesmo com a espera no
    /// futuro. O sucesso, aí sim, zera a contagem e o relógio.
    @Test func editarItemJaEmBackoffTentaNaHoraComForcar() async throws {
        try await criarViagemSincronizada()
        try adicionarGastos(1)
        #expect(await sync() == 0)
        api.limparChamadas()

        // Como ficou depois de duas falhas antigas, e como o `editGasto` muda
        // o item hoje: conteúdo novo, `.pending`, erro limpo — sem mexer em
        // `tentativas` nem `proximaTentativaEm`.
        let edicao = ModelContext(container)
        let gasto = try #require(try edicao.fetch(FetchDescriptor<GastosDia>()).first)
        let esperaAntiga = Date().addingTimeInterval(30 * 60)
        gasto.tentativas = 2
        gasto.proximaTentativaEm = esperaAntiga
        gasto.syncStatus = .failed
        gasto.syncError = "falha antiga"
        gasto.titulo = "Almoço editado"
        gasto.syncStatus = .pending
        gasto.syncError = nil
        try edicao.save()

        let antes = try #require(try gastosLocais().first)
        #expect(antes.tentativas == 2)
        // O banco pode perder uma fração mínima de segundo ao reler a data.
        #expect(abs((antes.proximaTentativaEm ?? .distantPast).timeIntervalSince(esperaAntiga)) < 0.001)

        // Sem `forcar`, a espera continua valendo (a edição não a apagou).
        _ = await sync()
        #expect(api.chamadas.isEmpty)

        // A alteração local chama `sync(forcar: true)`: tenta na hora e o
        // sucesso zera o backoff.
        #expect(await sync(forcar: true) == 0)
        #expect(api.chamadas == [.putGasto])
        #expect(api.gastos.first?.titulo == "Almoço editado")
        let depois = try #require(try gastosLocais().first)
        #expect(depois.syncStatus == .synced)
        #expect(depois.tentativas == 0)
        #expect(depois.proximaTentativaEm == nil)
        #expect(depois.syncError == nil)
    }
}
