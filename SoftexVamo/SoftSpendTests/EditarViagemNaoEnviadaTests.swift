import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Editar uma viagem que ainda não subiu (sem `backendId`: criada sem internet
/// ou parada em "Assinatura necessária") salva no aparelho, como o resto do
/// app. O `editCiclo(id:)` a acha pelo id local, ela fica `.pending` e o
/// `syncCiclos` a sobe num `POST` só, já com os campos novos. Se um `POST`
/// anterior chegou ao servidor e a resposta se perdeu, o servidor devolve a
/// versão antiga (deduplicada pelo `client_id`): o `backendId` é gravado e a
/// passada seguinte manda o `PUT` com a nova.
@MainActor
struct EditarViagemNaoEnviadaTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    let userId = "usuario-teste"

    static let semAssinatura = APIError.serverError(
        message: "subscription_required", requestId: "-", statusCode: 403
    )

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
    }

    // MARK: Apoio

    func sync() async -> Int {
        let syncActor = SyncActor(modelContainer: container, api: api)
        return await syncActor.sync(agora: .now, sessao: ControleDeSessao().abrir(userId: userId), forcar: true)
    }

    /// Viagem de 01/09 a 03/09 (três dias), criada só no aparelho.
    @discardableResult
    func criarViagemSemInternet() throws -> CicloSoftex {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Cuiabá, MT", dias: []
        )
        ctx.insert(ciclo)
        for data in ["2026-09-01", "2026-09-02", "2026-09-03"] {
            let dia = DiaSoftex(dia: .de(data), saldo: 100)
            ctx.insert(dia)
            dia.ciclo = ciclo
        }
        try ctx.save()
        return ciclo
    }

    /// Abre a viagem num `CiclosViewModel` com um contexto novo, como a tela.
    func viewModel() throws -> (CiclosViewModel, CicloSoftex) {
        let ctx = ModelContext(container)
        let ciclo = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        let vm = CiclosViewModel(estaConectado: { false }, semEspaco: { false }, observarRede: false)
        vm.pedirEnvio = {}
        vm.modelContext = ctx
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return (vm, ciclo)
    }

    /// A edição da tela: título novo e as datas de `ida` a `volta`.
    func editar(_ vm: CiclosViewModel, _ ciclo: CicloSoftex, titulo: String,
                ida: String = "2026-09-01", volta: String) async throws {
        let dias = vm.createAllDiasLoteRequest(de: .de(ida), ate: .de(volta))
        let portador = CicloSoftex(
            userId: ciclo.userId, valor_total: Decimal(100 * dias.count), gasto_total: ciclo.gasto_total,
            periodo: "editado", diaria: 100, titulo: titulo, dias: nil
        )
        try await vm.editCiclo(id: ciclo.id, ciclo: portador, dias: dias)
    }

    func cicloLocal() throws -> CicloSoftex {
        try #require(try ModelContext(container).fetch(FetchDescriptor<CicloSoftex>()).first)
    }

    func diasLocais() throws -> [DiaSoftex] {
        try ModelContext(container).fetch(FetchDescriptor<DiaSoftex>(sortBy: [SortDescriptor(\.dataLocal)]))
    }

    // MARK: Editar sem internet → um POST só

    /// Criada no avião, título errado e um dia a mais: a pessoa corrige ainda
    /// sem internet. O sync sobe um `POST` só, já com o título novo, os dois
    /// dias que ficaram no lote, e nenhum `PUT` nem `DELETE`.
    @Test func editadaSemInternetSobeNumPostSo() async throws {
        try criarViagemSemInternet()
        let (vm, ciclo) = try viewModel()
        #expect(ciclo.backendId == nil)

        try await editar(vm, ciclo, titulo: "Recife, PE", volta: "2026-09-02")

        let editada = try cicloLocal()
        #expect(editada.titulo == "Recife, PE")
        #expect(editada.valor_total == 200)
        #expect(editada.syncStatus == .pending)
        #expect(editada.backendId == nil)
        // O dia tirado fica marcado (nunca subiu: sai sem pedido).
        let tirado = try #require(try diasLocais().first { $0.diaCivil == .de("2026-09-03") })
        #expect(tirado.deletadoEm != nil)

        #expect(await sync() == 0)

        #expect(api.chamadas.filter { $0 == .postCiclo }.count == 1)
        #expect(!api.chamadas.contains(.putCiclo))
        #expect(!api.chamadas.contains(.deleteCiclo))
        #expect(!api.chamadas.contains(.deleteDia))
        #expect(!api.chamadas.contains(.deleteGasto))
        let remota = try #require(api.ciclos.first)
        #expect(api.ciclos.count == 1)
        #expect(remota.titulo == "Recife, PE")
        #expect(remota.valorTotal == 200)
        #expect(api.lotesDias.count == 1)
        #expect(api.lotesDias.first?.map(\.dataLocal) == ["2026-09-01", "2026-09-02"])
        #expect(api.dias.count == 2)

        let final = try cicloLocal()
        #expect(final.syncStatus == .synced)
        #expect(final.backendId == remota.id)
        let diaTirado = try #require(try diasLocais().first { $0.diaCivil == .de("2026-09-03") })
        #expect(diaTirado.deletadoEm != nil)
        #expect(diaTirado.syncStatus == .synced)
        #expect(diaTirado.backendId == nil)
    }

    /// A forma antiga (`editCiclo(cicloId:)`) segue achando pelo id do
    /// servidor; a viagem sem `backendId` só entra pela nova.
    @Test func formaAntigaNaoAchaViagemSemBackendId() async throws {
        try criarViagemSemInternet()
        let (vm, ciclo) = try viewModel()
        let portador = CicloSoftex(userId: userId, valor_total: 300, gasto_total: 0,
                                   periodo: "01/09 - 03/09", diaria: 100, titulo: "Recife, PE", dias: nil)
        await #expect(throws: ViagemApagada.self) {
            try await vm.editCiclo(cicloId: 1, ciclo: portador)
        }
        #expect(ciclo.titulo == "Cuiabá, MT")
    }

    // MARK: POST perdido → o PUT leva a edição

    /// O primeiro `POST` chegou ao servidor e a resposta se perdeu; a pessoa
    /// edita o título. O reenvio devolve a viagem antiga (mesmo `client_id`):
    /// o app grava o `backendId`, deixa `.pending` e manda o `PUT` na passada
    /// seguinte. O servidor termina com o título novo.
    @Test func postPerdidoDepoisEdicaoTerminaComTituloNovo() async throws {
        try criarViagemSemInternet()
        api.perderResposta(.postCiclo)
        _ = await sync()
        try #require(api.ciclos.count == 1)
        #expect(api.ciclos.first?.titulo == "Cuiabá, MT")
        let falhou = try cicloLocal()
        #expect(falhou.backendId == nil)
        #expect(falhou.syncStatus == .failed)

        let (vm, ciclo) = try viewModel()
        try await editar(vm, ciclo, titulo: "Recife, PE", volta: "2026-09-03")
        #expect(try cicloLocal().syncStatus == .pending)

        api.limparChamadas()
        #expect(await sync() == 0)

        #expect(api.ciclos.count == 1)
        #expect(api.ciclos.first?.titulo == "Recife, PE")
        let posts = api.chamadas.indices.filter { api.chamadas[$0] == .postCiclo }
        let puts = api.chamadas.indices.filter { api.chamadas[$0] == .putCiclo }
        #expect(posts.count == 1)
        #expect(puts.count == 1)
        if let post = posts.first, let put = puts.first { #expect(post < put) }
        #expect(!api.chamadas.contains(.deleteCiclo))

        let final = try cicloLocal()
        #expect(final.backendId == api.ciclos.first?.id)
        #expect(final.syncStatus == .synced)
        #expect(api.dias.count == 3)
    }

    /// A conta da comparação: igual ao enviado não pede `PUT`; qualquer um
    /// dos campos diferente pede.
    @Test func respostaDoPostComparadaComOEnviado() {
        let enviado = CicloCreateRequest(client_id: "c1", titulo: "Recife, PE", valor_total: 300,
                                         diaria: 100, periodo: "01/09 - 03/09", moeda: "BRL")
        func resposta(titulo: String = "Recife, PE", total: Decimal = 300, diaria: Decimal = 100,
                      periodo: String = "01/09 - 03/09", moeda: String = "BRL") -> CicloSoftex {
            let c = CicloSoftex(userId: userId, valor_total: total, gasto_total: 0,
                                periodo: periodo, diaria: diaria, titulo: titulo, dias: nil)
            c.moeda = moeda
            return c
        }
        #expect(!SyncActor.respostaDiferenteDoEnviado(resposta(), enviado))
        #expect(SyncActor.respostaDiferenteDoEnviado(resposta(titulo: "Cuiabá, MT"), enviado))
        #expect(SyncActor.respostaDiferenteDoEnviado(resposta(total: 200), enviado))
        #expect(SyncActor.respostaDiferenteDoEnviado(resposta(diaria: 150), enviado))
        #expect(SyncActor.respostaDiferenteDoEnviado(resposta(periodo: "01/09 - 02/09"), enviado))
        #expect(SyncActor.respostaDiferenteDoEnviado(resposta(moeda: "USD"), enviado))
    }

    // MARK: Assinatura necessária

    /// A viagem parada em "Assinatura necessária" pode ser editada e volta a
    /// esperar a assinatura no sync seguinte; depois da compra, sobe com o
    /// título novo.
    @Test func aguardandoAssinaturaPodeSerEditada() async throws {
        try criarViagemSemInternet()
        api.falhar(.postCiclo, com: Self.semAssinatura)
        _ = await sync()
        #expect(try cicloLocal().syncError == PoliticaDeReenvio.erroAssinaturaNecessaria)

        let (vm, ciclo) = try viewModel()
        try await editar(vm, ciclo, titulo: "Recife, PE", volta: "2026-09-03")
        let editada = try cicloLocal()
        #expect(editada.titulo == "Recife, PE")
        #expect(editada.syncStatus == .pending)
        #expect(!editada.podeTerSidoCriadoNoServidor)

        _ = await sync()
        let esperando = try cicloLocal()
        #expect(esperando.syncError == PoliticaDeReenvio.erroAssinaturaNecessaria)
        #expect(esperando.syncStatus == .pending)
        #expect(esperando.backendId == nil)
        #expect(esperando.tentativas == 0)
        #expect(esperando.titulo == "Recife, PE")
        #expect(api.ciclos.isEmpty)

        api.pararDeFalhar(.postCiclo)
        #expect(await sync() == 0)
        #expect(api.ciclos.first?.titulo == "Recife, PE")
        #expect(try cicloLocal().syncStatus == .synced)
    }

    // MARK: Encurtar com gasto

    /// Encurtar uma viagem que ainda não subiu e tem gasto no dia que sai
    /// ainda pede a confirmação (a conta é a mesma da viagem enviada).
    @Test func encurtarViagemNaoEnviadaComGastoPedeConfirmacao() throws {
        try criarViagemSemInternet()
        let ctx = ModelContext(container)
        let ciclo = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        let ultimo = try #require((ciclo.dias ?? []).first { $0.diaCivil == .de("2026-09-03") })
        ctx.insert(GastosDia(valor: 25, titulo: "Almoço", categoria: .ALIMENTACAO, dia: ultimo))
        try ctx.save()
        #expect(ciclo.backendId == nil)

        #expect(EncurtarViagem.gastosForaDoPeriodo(dias: ciclo.dias ?? [],
                                                   ida: .de("2026-09-01"), volta: .de("2026-09-02")) == 1)
        #expect(EncurtarViagem.gastosForaDoPeriodo(dias: ciclo.dias ?? [],
                                                   ida: .de("2026-09-01"), volta: .de("2026-09-03")) == 0)
    }

    /// Encurtada com o gasto (depois do "Salvar e excluir"): o gasto que nunca
    /// subiu sai junto, sem pedido, e o total volta a zero.
    @Test func encurtarViagemNaoEnviadaTiraGastoSemPedido() async throws {
        try criarViagemSemInternet()
        let ctx = ModelContext(container)
        let ciclo = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        let ultimo = try #require((ciclo.dias ?? []).first { $0.diaCivil == .de("2026-09-03") })
        ctx.insert(GastosDia(valor: 25, titulo: "Almoço", categoria: .ALIMENTACAO, dia: ultimo))
        ciclo.gasto_total = 25
        try ctx.save()

        let (vm, aberta) = try viewModel()
        try await editar(vm, aberta, titulo: "Cuiabá, MT", volta: "2026-09-02")
        #expect(try cicloLocal().gasto_total == 0)

        #expect(await sync() == 0)
        #expect(!api.chamadas.contains(.postGasto))
        #expect(!api.chamadas.contains(.deleteGasto))
        #expect(!api.chamadas.contains(.deleteDia))
        #expect(api.gastos.isEmpty)
        #expect(api.dias.count == 2)
    }
}
