import Testing
import Foundation
import SwiftData
@testable import SoftSpend

// Em série com as outras suítes do usuário global (o `CiclosViewModel` casa os
// ciclos pelo usuário logado): ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// Quem pagou o gasto (`pago_por`, decisão de 22/12, V5 do banco local): o app
/// guarda, envia e lê a marca. Sem tela ainda — a marca entra pelo
/// `CiclosViewModel` (ou direto no modelo) e sobe pelo `SyncActor`. Molde do
/// `DivisaoSyncTests`.
@MainActor
struct QuemPagouSyncTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    /// O mesmo usuário que o `CiclosViewModel` usa para casar os ciclos.
    let userId: String
    let crypto = ComprovanteCrypto(armazem: ArmazemDeChaveFalso())

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    // MARK: Apoio

    struct Local {
        let ctx: ModelContext
        let ciclo: CicloSoftex
        let dia: DiaSoftex
        let gasto: GastosDia
    }

    /// Viagem → dia → gasto de R$ 55 criados sem internet, com a marca dada.
    func criarGasto(marca: MudancaNoQuemPagou = .manter) throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 3000, gasto_total: 55,
            periodo: "01/09 - 03/09", diaria: 1000, titulo: "Congresso", dias: []
        )
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let gasto = GastosDia(valor: 55, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        marca.aplicar(em: gasto)
        ctx.insert(gasto)
        try ctx.save()
    }

    /// Lê num contexto novo, exigindo um de cada (nada duplicado nem revivido).
    func lerLocal() throws -> Local {
        let ctx = ModelContext(container)
        let ciclos = try ctx.fetch(FetchDescriptor<CicloSoftex>())
        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        try #require(ciclos.count == 1 && dias.count == 1 && gastos.count == 1)
        return Local(ctx: ctx, ciclo: ciclos[0], dia: dias[0], gasto: gastos[0])
    }

    func sync() async -> Int {
        await SyncActor(modelContainer: container, api: api, crypto: crypto)
            .sync(agora: .now, sessao: ControleDeSessao().abrir(userId: userId), forcar: true)
    }

    func iniciarSync() -> Task<Int, Never> {
        let syncActor = SyncActor(modelContainer: container, api: api, crypto: crypto)
        let usuario = userId
        return Task { await syncActor.sync(agora: .now, sessao: ControleDeSessao().abrir(userId: usuario), forcar: true) }
    }

    func viewModel(_ local: Local) -> CiclosViewModel {
        let vm = CiclosViewModel(estaConectado: { false }, crypto: crypto)
        vm.pedirEnvio = {}
        vm.modelContext = local.ctx
        vm.allCiclos = [local.ciclo]
        vm.atualCiclo = local.ciclo
        return vm
    }

    /// Edita só o título pela tela de hoje (sem mexer na marca), ou com a
    /// marca dada.
    func editar(_ local: Local, titulo: String, marca: MudancaNoQuemPagou = .manter) async throws {
        try await viewModel(local).editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: titulo,
                                             value: local.gasto.valor, categoria: local.gasto.categoria,
                                             quemPagou: marca)
    }

    /// O que o servidor falso tem agora, no formato do `GET /ciclos/{id}/dias`.
    /// `pagoPor` troca o campo da resposta; `nil` usa o que o servidor falso
    /// responderia.
    func diasDoServidor(pagoPor: CampoDaResposta<String>? = nil) -> [DiaSoftex] {
        let gastos = api.gastos
        return api.dias.map { d in
            DiaSoftex(from: DiaSoftexResponse(
                id: d.id, clientId: d.clientId, data: d.data, dataLocal: d.dataLocal, saldo: d.saldo,
                gastos: gastos.filter { $0.diaId == d.id }.map { g in
                    GastosDiaResponse(
                        id: g.id, clientId: g.clientId, dia_id: g.diaId, valor: g.valor, titulo: g.titulo,
                        categoria: g.categoria, comprovante_url: g.comprovanteUrl,
                        openFinanceStatus: nil, openFinanceMatch: nil,
                        moeda_original: g.moedaOriginal, valor_original: g.valorOriginal,
                        cotacao: g.cotacao, divisao: api.campoDivisao(de: g),
                        pago_por: pagoPor ?? api.campoPagoPor(de: g)
                    )
                }
            ))
        }
    }

    func refreshDias(_ local: Local, servidor: [DiaSoftex]) async throws {
        let cicloId = try #require(local.ciclo.backendId)
        await viewModel(local).carregarDiasDoServidor(cicloId: cicloId) { _, _ in servidor }
        try local.ctx.save()
    }

    /// JSON do pedido como dicionário (`null` vira `NSNull`).
    func corpo<T: Encodable>(_ valor: T) throws -> [String: Any] {
        let dados = try JSONEncoder().encode(valor)
        return try #require(try JSONSerialization.jsonObject(with: dados) as? [String: Any])
    }

    func ultimoPost() throws -> GastoCreateRequest {
        guard case .criar(let pedido)? = api.pedidosGasto.last else {
            Issue.record("o gasto não subiu por POST")
            throw CancellationError()
        }
        return pedido
    }

    func ultimoPut() throws -> GastoUpdateRequest {
        guard case .editar(_, let pedido)? = api.pedidosGasto.last else {
            Issue.record("a edição não subiu por PUT")
            throw CancellationError()
        }
        return pedido
    }

    func backendIdDoGasto() throws -> Int {
        try #require(api.gastos.first?.id)
    }

    // MARK: Gasto novo (POST)

    @Test func gastoNovoComMarcaSobeComPagoPor() async throws {
        try criarGasto(marca: .definir(.empresa))
        #expect(try lerLocal().gasto.pagoPorMexido)

        #expect(await sync() == 0)

        let pedido = try ultimoPost()
        #expect(pedido.pago_por == .empresa)
        #expect(try corpo(pedido)["pago_por"] as? String == "EMPRESA")
        #expect(api.gastos.first?.pagoPor == "EMPRESA")

        let enviado = try lerLocal().gasto
        #expect(enviado.syncStatus == .synced)
        #expect(enviado.quemPagou == .empresa)
        #expect(!enviado.pagoPorMexido)
    }

    @Test func gastoNovoSemMarcaSobeSemAChave() async throws {
        try criarGasto()

        #expect(await sync() == 0)

        let enviado = try corpo(try ultimoPost())
        #expect(!enviado.keys.contains("pago_por"))
        #expect(api.gastos.first?.pagoPor == nil)
        #expect(try lerLocal().gasto.syncStatus == .synced)
    }

    /// Voltar a "não informado" antes do primeiro envio: o POST não tem o que
    /// mandar (o gasto nasce sem marca no servidor) e a mexida se resolve.
    @Test func gastoNovoComMarcaLimpaSobeSemAChave() async throws {
        try criarGasto(marca: .definir(nil))
        #expect(try lerLocal().gasto.pagoPorMexido)

        #expect(await sync() == 0)

        #expect(!(try corpo(try ultimoPost())).keys.contains("pago_por"))
        let enviado = try lerLocal().gasto
        #expect(enviado.pagoPor == nil)
        #expect(!enviado.pagoPorMexido)
    }

    @Test func criarGastoRecebeAMarcaPorParametro() async throws {
        try criarGasto()
        #expect(await sync() == 0)
        let local = try lerLocal()
        let vm = viewModel(local)

        try await vm.createNewGasto(title: "Táxi", value: 40, dia: local.dia, categoria: .TRANSPORTE,
                                    quemPagou: .definir(.adiantamento))
        try await vm.createNewGasto(title: "Café", value: 8, dia: local.dia, categoria: .ALIMENTACAO)

        let gastos = try local.ctx.fetch(FetchDescriptor<GastosDia>())
        let taxi = try #require(gastos.first { $0.titulo == "Táxi" })
        let cafe = try #require(gastos.first { $0.titulo == "Café" })
        #expect(taxi.quemPagou == .adiantamento)
        #expect(taxi.pagoPorMexido)
        #expect(cafe.pagoPor == nil)
        #expect(!cafe.pagoPorMexido)

        #expect(await sync() == 0)
        let remotos = api.gastos
        #expect(remotos.first { $0.titulo == "Táxi" }?.pagoPor == "ADIANTAMENTO")
        #expect(remotos.first { $0.titulo == "Café" }?.pagoPor == nil)
    }

    // MARK: Edição (PUT)

    /// A tela de hoje não conhece a marca: sem mexer nela, o `PUT` vai sem a
    /// chave e a marca posta em outro aparelho fica no servidor.
    @Test func putSemMexerNaMarcaVaiSemAChave() async throws {
        try criarGasto()
        #expect(await sync() == 0)
        api.definirPagoPorNoServidor(gastoId: try backendIdDoGasto(), "ADIANTAMENTO")
        api.limparChamadas()

        try await editar(try lerLocal(), titulo: "Almoço com cliente")
        #expect(!(try lerLocal().gasto.pagoPorMexido))
        #expect(await sync() == 0)

        let pedido = try ultimoPut()
        #expect(!pedido.enviarPagoPor)
        let enviado = try corpo(pedido)
        #expect(enviado["titulo"] as? String == "Almoço com cliente")
        #expect(!enviado.keys.contains("pago_por"))
        #expect(api.gastos.first?.pagoPor == "ADIANTAMENTO")
        #expect(try lerLocal().gasto.syncStatus == .synced)
    }

    @Test func putComMarcaNovaVaiComOValor() async throws {
        try criarGasto()
        #expect(await sync() == 0)
        api.limparChamadas()

        try await editar(try lerLocal(), titulo: "Almoço", marca: .definir(.proprio))
        var local = try lerLocal()
        #expect(local.gasto.quemPagou == .proprio)
        #expect(local.gasto.pagoPorMexido)
        #expect(local.gasto.syncStatus == .pending)

        #expect(await sync() == 0)

        #expect(try corpo(try ultimoPut())["pago_por"] as? String == "PROPRIO")
        #expect(api.gastos.first?.pagoPor == "PROPRIO")
        local = try lerLocal()
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.gasto.quemPagou == .proprio)
        #expect(!local.gasto.pagoPorMexido)

        // Já enviada, a marca não vai de novo na próxima edição.
        try await editar(local, titulo: "Almoço no centro")
        #expect(await sync() == 0)
        #expect(!(try corpo(try ultimoPut())).keys.contains("pago_por"))
        #expect(api.gastos.first?.pagoPor == "PROPRIO")
    }

    @Test func putComMarcaLimpaVaiComNulo() async throws {
        try criarGasto(marca: .definir(.proprio))
        #expect(await sync() == 0)
        #expect(api.gastos.first?.pagoPor == "PROPRIO")
        api.limparChamadas()

        try await editar(try lerLocal(), titulo: "Almoço", marca: .definir(nil))
        var local = try lerLocal()
        #expect(local.gasto.pagoPor == nil)
        #expect(local.gasto.pagoPorMexido)

        #expect(await sync() == 0)

        let pedido = try ultimoPut()
        #expect(pedido.enviarPagoPor)
        let enviado = try corpo(pedido)
        #expect(enviado.keys.contains("pago_por"))
        #expect(enviado["pago_por"] is NSNull)
        #expect(api.gastos.first?.pagoPor == nil)
        local = try lerLocal()
        #expect(local.gasto.syncStatus == .synced)
        #expect(!local.gasto.pagoPorMexido)
    }

    /// Escolher de novo a mesma marca também conta como mexer: a chave vai.
    @Test func escolherAMesmaMarcaTambemMandaAChave() async throws {
        try criarGasto(marca: .definir(.empresa))
        #expect(await sync() == 0)

        try await editar(try lerLocal(), titulo: "Almoço", marca: .definir(.empresa))
        #expect(try lerLocal().gasto.pagoPorMexido)
        #expect(await sync() == 0)
        #expect(try corpo(try ultimoPut())["pago_por"] as? String == "EMPRESA")
    }

    // MARK: Mudança durante o envio

    @Test func marcarDuranteOEnvioDeixaPendente() async throws {
        try criarGasto()
        #expect(await sync() == 0)

        // Edição que sobe por PUT sem a marca; a marca é posta no meio dele.
        var local = try lerLocal()
        local.gasto.titulo = "Almoço com cliente"
        local.gasto.syncStatus = .pending
        try local.ctx.save()

        let put1 = api.segurar(.putGasto)
        let tarefa = iniciarSync()
        await put1.aguardarChegada()

        local = try lerLocal()
        MudancaNoQuemPagou.definir(.empresa).aplicar(em: local.gasto)
        local.gasto.syncStatus = .pending
        try local.ctx.save()

        let put2 = api.segurar(.putGasto)
        await put1.liberar()
        try #require(await put2.chegouAntes(doFimDe: tarefa), "a marca posta durante o PUT não foi enviada")

        // O primeiro PUT voltou, mas a marca não foi nele: fica mexida e pendente.
        let meio = try lerLocal().gasto
        #expect(meio.syncStatus == .pending)
        #expect(meio.tentativas == 0)
        #expect(meio.proximaTentativaEm == nil)
        #expect(meio.syncError == nil)
        #expect(meio.pagoPorMexido)
        #expect(meio.quemPagou == .empresa)
        #expect(api.gastos.first?.pagoPor == nil)

        await put2.liberar()
        #expect(await tarefa.value == 0)
        #expect(api.gastos.first?.pagoPor == "EMPRESA")
        let fim = try lerLocal().gasto
        #expect(fim.syncStatus == .synced)
        #expect(!fim.pagoPorMexido)
    }

    // MARK: Leitura do servidor

    @Test func leituraDoServidorNaoTrocaAMarcaComAlteracaoLocal() async throws {
        try criarGasto()
        #expect(await sync() == 0)
        api.definirPagoPorNoServidor(gastoId: try backendIdDoGasto(), "EMPRESA")

        var local = try lerLocal()
        try await editar(local, titulo: "Almoço", marca: .definir(.proprio))

        local = try lerLocal()
        try await refreshDias(local, servidor: diasDoServidor())
        local = try lerLocal()
        #expect(local.gasto.quemPagou == .proprio)
        #expect(local.gasto.pagoPorMexido)
        #expect(local.gasto.syncStatus == .pending)
    }

    /// Sem alteração local, a marca do servidor (posta em outro aparelho)
    /// entra; `null` tira.
    @Test func leituraDoServidorTrocaAMarcaSemAlteracaoLocal() async throws {
        try criarGasto(marca: .definir(.proprio))
        #expect(await sync() == 0)
        api.definirPagoPorNoServidor(gastoId: try backendIdDoGasto(), "ADIANTAMENTO")

        var local = try lerLocal()
        try await refreshDias(local, servidor: diasDoServidor())
        local = try lerLocal()
        #expect(local.gasto.quemPagou == .adiantamento)
        #expect(!local.gasto.pagoPorMexido)
        #expect(local.gasto.syncStatus == .synced)

        try await refreshDias(local, servidor: diasDoServidor(pagoPor: .nulo))
        local = try lerLocal()
        #expect(local.gasto.pagoPor == nil)
        #expect(local.gasto.syncStatus == .synced)
    }

    /// Valor que esta versão não conhece vira "não informado" no aparelho, sem
    /// derrubar a leitura, e não volta ao servidor numa edição.
    @Test func marcaDesconhecidaViraNaoInformadoENaoERegravada() async throws {
        try criarGasto(marca: .definir(.proprio))
        #expect(await sync() == 0)
        api.definirPagoPorNoServidor(gastoId: try backendIdDoGasto(), "CLIENTE")

        var local = try lerLocal()
        try await refreshDias(local, servidor: diasDoServidor())
        local = try lerLocal()
        #expect(local.gasto.pagoPor == nil)
        #expect(local.gasto.quemPagou == nil)
        #expect(!local.gasto.pagoPorMexido)
        #expect(local.gasto.syncStatus == .synced)

        api.limparChamadas()
        try await editar(local, titulo: "Almoço com cliente")
        #expect(await sync() == 0)
        #expect(!(try corpo(try ultimoPut())).keys.contains("pago_por"))
        #expect(api.gastos.first?.pagoPor == "CLIENTE")
    }

    /// Resposta sem a chave (servidor que não conhece o campo, deploy voltado
    /// para trás) mantém a marca do aparelho.
    @Test func respostaSemOCampoMantemAMarca() async throws {
        try criarGasto(marca: .definir(.empresa))
        api.responderSemPagoPor()
        #expect(await sync() == 0)

        var local = try lerLocal()
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.gasto.quemPagou == .empresa)

        try await refreshDias(local, servidor: diasDoServidor())
        local = try lerLocal()
        #expect(local.gasto.quemPagou == .empresa)
        #expect(local.gasto.syncStatus == .synced)
    }

    @Test func respostaSemOCampoOuComValorEstranhoNaoQuebra() throws {
        func ler(_ json: String) throws -> GastosDiaResponse {
            try JSONDecoder().decode(GastosDiaResponse.self, from: Data(json.utf8))
        }
        let base = #""id": 1, "client_id": "c1", "dia_id": 3, "valor": 25.5, "titulo": "Almoço", "categoria": "ALIMENTACAO""#

        let semAChave = try ler("{\(base)}")
        #expect(semAChave.pago_por == .ausente)
        let modelo = GastosDia(from: semAChave)
        #expect(modelo.pagoPor == nil)
        #expect(modelo.pagoPorAusenteNaResposta)
        #expect(semAChave.toGastosDia().pagoPorAusenteNaResposta)

        let nulo = try ler(#"{\#(base), "pago_por": null}"#)
        #expect(nulo.pago_por == .nulo)
        #expect(!GastosDia(from: nulo).pagoPorAusenteNaResposta)

        let conhecida = try ler(#"{\#(base), "pago_por": "PROPRIO"}"#)
        #expect(conhecida.quemPagou == .proprio)
        #expect(GastosDia(from: conhecida).pagoPor == "PROPRIO")
        #expect(conhecida.toGastosDia().quemPagou == .proprio)

        let desconhecida = try ler(#"{\#(base), "pago_por": "CLIENTE"}"#)
        #expect(desconhecida.pago_por == .valor("CLIENTE"))
        #expect(desconhecida.quemPagou == nil)
        #expect(GastosDia(from: desconhecida).pagoPor == nil)
        #expect(!GastosDia(from: desconhecida).pagoPorAusenteNaResposta)

        // Tipo errado: a leitura não cai e o aparelho mantém o que tem.
        let numero = try ler(#"{\#(base), "pago_por": 3}"#)
        #expect(numero.pago_por == .ausente)
        #expect(numero.titulo == "Almoço")
    }

    @Test func rotulosSaoOsDoRelatorio() {
        #expect(QuemPagou.proprio.rotulo == "Do próprio bolso")
        #expect(QuemPagou.empresa.rotulo == "Cartão da empresa")
        #expect(QuemPagou.adiantamento.rotulo == "Adiantamento")
        #expect(QuemPagou.allCases.map(\.rawValue) == ["PROPRIO", "EMPRESA", "ADIANTAMENTO"])
        #expect(QuemPagou(texto: "proprio") == nil)
        #expect(QuemPagou(texto: nil) == nil)
    }
}

}  // extension UsuarioGlobalTests
