import Testing
import Foundation
import SwiftData
@testable import SoftSpend

// Em série com as outras suítes do usuário global (o `CiclosViewModel` casa os
// ciclos pelo usuário logado): ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// Gasto em outra moeda (decisão de 08/12): o app envia e lê `moeda_original`,
/// `valor_original` e `cotacao` do gasto e `moeda` da viagem. Sem tela ainda —
/// os campos entram pelo `CiclosViewModel` e sobem pelo `SyncActor`.
@MainActor
struct MoedaSyncTests {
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

    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    /// Viagem em euros → dia → gasto de € 10 a 5,5 (R$ 55), criados sem internet.
    func criarViagemEmEuro() throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 3000, gasto_total: 55,
            periodo: "01/09 - 03/09", diaria: 1000, titulo: "Lisboa", dias: []
        )
        ciclo.moeda = "EUR"
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let gasto = GastosDia(valor: 55, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        gasto.moedaOriginal = "EUR"
        gasto.valorOriginal = 10
        gasto.cotacao = dec("5.5")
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

    /// O que o servidor falso tem agora, no formato do `GET /ciclos/{id}/dias`.
    func diasDoServidor(cotacao: Decimal? = nil) -> [DiaSoftex] {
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
                        cotacao: cotacao ?? g.cotacao
                    )
                }
            ))
        }
    }

    /// O ciclo do servidor falso, no formato do `GET /ciclos/resumo`.
    func cicloDoServidor(moeda: String? = nil) throws -> CicloSoftex {
        let c = try #require(api.ciclos.first)
        return CicloSoftex(from: CicloResponse(
            id: c.id, clientId: c.clientId, valor_total: c.valorTotal, gasto_total: 55,
            periodo: c.periodo, diaria: c.diaria, titulo: c.titulo, dias: nil,
            moeda: moeda ?? c.moeda
        ))
    }

    func refreshDias(_ local: Local, servidor: [DiaSoftex]) async throws {
        let cicloId = try #require(local.ciclo.backendId)
        await viewModel(local).carregarDiasDoServidor(cicloId: cicloId) { _, _ in servidor }
    }

    /// Item que mudou durante o envio: `.pending`, sem tentativa nem backoff.
    func esperarPendenteSemBackoff(_ item: any Syncavel) {
        #expect(item.syncStatus == .pending)
        #expect(item.tentativas == 0)
        #expect(item.proximaTentativaEm == nil)
        #expect(item.syncError == nil)
    }

    /// JSON do pedido como dicionário (`null` vira `NSNull`).
    func json<T: Encodable>(_ valor: T) throws -> [String: Any] {
        let dados = try JSONEncoder().encode(valor)
        return try #require(try JSONSerialization.jsonObject(with: dados) as? [String: Any])
    }

    // MARK: Sobe e volta igual

    @Test func gastoEmEuroSobeComOsTresCamposEVoltaIgual() async throws {
        try criarViagemEmEuro()

        #expect(await sync() == 0)

        // O POST levou os três campos, e a viagem, a moeda.
        guard case .criar(let pedido)? = api.pedidosGasto.first else {
            Issue.record("o gasto não subiu por POST")
            return
        }
        #expect(pedido.moeda_original == "EUR")
        #expect(pedido.valor_original == 10)
        #expect(pedido.cotacao == dec("5.5"))
        #expect(api.ciclos.first?.moeda == "EUR")
        let remoto = try #require(api.gastos.first)
        #expect(remoto.moedaOriginal == "EUR")
        #expect(remoto.valorOriginal == 10)
        #expect(remoto.cotacao == dec("5.5"))

        // A leitura do servidor devolve o mesmo, e nada muda no aparelho.
        var local = try lerLocal()
        try await refreshDias(local, servidor: diasDoServidor())
        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor())
        try local.ctx.save()

        local = try lerLocal()
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.gasto.valor == 55)
        #expect(local.gasto.moedaOriginal == "EUR")
        #expect(local.gasto.valorOriginal == 10)
        #expect(local.gasto.cotacao == dec("5.5"))
        #expect(local.ciclo.syncStatus == .synced)
        #expect(local.ciclo.moeda == "EUR")
    }

    @Test func pedidoDeCriacaoLevaOsCamposNoJSON() throws {
        let pedido = GastoCreateRequest(
            client_id: "c1", titulo: "Almoço", valor: 55, categoria: .ALIMENTACAO, dia_id: 3,
            moeda_original: "EUR", valor_original: 10, cotacao: dec("5.4321")
        )
        let corpo = try json(pedido)
        #expect(corpo["moeda_original"] as? String == "EUR")
        // Texto cru: o `NSNumber` do `JSONSerialization` passaria por `Double`.
        let texto = String(decoding: try JSONEncoder().encode(pedido), as: UTF8.self)
        #expect(texto.contains("\"valor_original\":10"))
        #expect(texto.contains("\"cotacao\":5.4321"))

        let viagem = try json(CicloCreateRequest(
            client_id: "v1", titulo: "Lisboa", valor_total: 3000, diaria: 1000,
            periodo: "01/09 - 03/09", moeda: "EUR"
        ))
        #expect(viagem["moeda"] as? String == "EUR")
        let edicao = try json(CicloUpdateRequest(
            titulo: "Lisboa", valor_total: 3000, diaria: 1000, periodo: "01/09 - 03/09"
        ))
        #expect(edicao["moeda"] as? String == "BRL")
    }

    // MARK: Editar para reais

    @Test func editarParaReaisMandaNuloNasTresChaves() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)
        api.limparChamadas()

        let local = try lerLocal()
        let vm = viewModel(local)
        try await vm.editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço",
                               value: 60, categoria: .ALIMENTACAO, moeda: .reais)
        #expect(local.gasto.moedaOriginal == nil)
        #expect(local.gasto.valorOriginal == nil)
        #expect(local.gasto.cotacao == nil)

        #expect(await sync() == 0)

        guard case .editar(_, let pedido)? = api.pedidosGasto.last else {
            Issue.record("a edição não subiu por PUT")
            return
        }
        #expect(pedido.moeda_original == nil)
        #expect(pedido.valor_original == nil)
        #expect(pedido.cotacao == nil)
        // No corpo, as três chaves vão com `null` (chave ausente manteria a
        // cotação antiga no servidor).
        let corpo = try json(pedido)
        for chave in ["moeda_original", "valor_original", "cotacao"] {
            #expect(corpo.keys.contains(chave), "falta a chave \(chave)")
            #expect(corpo[chave] is NSNull, "\(chave) não foi null")
        }
        let remoto = try #require(api.gastos.first)
        #expect(remoto.valor == 60)
        #expect(remoto.moedaOriginal == nil)
        #expect(remoto.valorOriginal == nil)
        #expect(remoto.cotacao == nil)
        #expect(try lerLocal().gasto.syncStatus == .synced)
    }

    /// A tela de edição de hoje não passa moeda: o gasto em euros continua em
    /// euros, e o `PUT` reenvia os três campos em vez de `null`.
    @Test func editarSemInformarMoedaMantemOsTresCamposNoPut() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)
        api.limparChamadas()

        let local = try lerLocal()
        try await viewModel(local).editGasto(gastoId: local.gasto.id, novoDia: local.dia,
                                             titulo: "Almoço e café", value: 55, categoria: .ALIMENTACAO)
        #expect(local.gasto.moedaOriginal == "EUR")
        #expect(local.gasto.valorOriginal == 10)
        #expect(local.gasto.cotacao == dec("5.5"))

        #expect(await sync() == 0)

        guard case .editar(_, let pedido)? = api.pedidosGasto.last else {
            Issue.record("a edição não subiu por PUT")
            return
        }
        #expect(pedido.titulo == "Almoço e café")
        #expect(pedido.moeda_original == "EUR")
        #expect(pedido.valor_original == 10)
        #expect(pedido.cotacao == dec("5.5"))
        let remoto = try #require(api.gastos.first)
        #expect(remoto.moedaOriginal == "EUR")
        #expect(remoto.valorOriginal == 10)
        #expect(remoto.cotacao == dec("5.5"))
    }

    @Test func editarDefinindoOutraMoedaSobeOsCamposNovos() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)

        let local = try lerLocal()
        try await viewModel(local).editGasto(
            gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço", value: 50,
            categoria: .ALIMENTACAO, moeda: .definir(moeda: "USD", valor: 10, cotacao: 5)
        )

        #expect(await sync() == 0)

        let remoto = try #require(api.gastos.first)
        #expect(remoto.moedaOriginal == "USD")
        #expect(remoto.valorOriginal == 10)
        #expect(remoto.cotacao == 5)
    }

    // MARK: Mudança durante o envio

    @Test func trocarACotacaoDuranteOEnvioDeixaPendente() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)

        // Edição que sobe por PUT; só a cotação muda no meio dele.
        var local = try lerLocal()
        local.gasto.cotacao = dec("5.55")
        local.gasto.valor = dec("55.5")
        local.gasto.syncStatus = .pending
        try local.ctx.save()

        let put1 = api.segurar(.putGasto)
        let tarefa = iniciarSync()
        await put1.aguardarChegada()

        local = try lerLocal()
        local.gasto.cotacao = dec("5.6")
        local.gasto.syncStatus = .pending
        try local.ctx.save()

        let put2 = api.segurar(.putGasto)
        await put1.liberar()
        try #require(await put2.chegouAntes(doFimDe: tarefa), "a cotação trocada durante o PUT não foi enviada")

        let meio = try lerLocal().gasto
        esperarPendenteSemBackoff(meio)
        #expect(meio.cotacao == dec("5.6"))
        #expect(api.gastos.first?.cotacao == dec("5.55"))

        await put2.liberar()
        #expect(await tarefa.value == 0)
        #expect(api.gastos.first?.cotacao == dec("5.6"))
        #expect(try lerLocal().gasto.syncStatus == .synced)
    }

    @Test func trocarAMoedaDaViagemDuranteOEnvioDeixaPendente() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)

        var local = try lerLocal()
        local.ciclo.titulo = "Lisboa e Porto"
        local.ciclo.syncStatus = .pending
        try local.ctx.save()

        let put1 = api.segurar(.putCiclo)
        let tarefa = iniciarSync()
        await put1.aguardarChegada()

        local = try lerLocal()
        local.ciclo.moeda = "USD"
        local.ciclo.syncStatus = .pending
        try local.ctx.save()

        let put2 = api.segurar(.putCiclo)
        await put1.liberar()
        try #require(await put2.chegouAntes(doFimDe: tarefa), "a moeda trocada durante o PUT não foi enviada")

        let meio = try lerLocal().ciclo
        esperarPendenteSemBackoff(meio)
        #expect(meio.moeda == "USD")

        await put2.liberar()
        #expect(await tarefa.value == 0)
        #expect(api.ciclos.first?.moeda == "USD")
        #expect(try lerLocal().ciclo.syncStatus == .synced)
    }

    // MARK: Leitura do servidor

    @Test func leituraDoServidorNaoTrocaACotacaoComAlteracaoLocal() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)
        let servidor = diasDoServidor()  // ainda a 5,5
        let cicloServidor = try cicloDoServidor()  // ainda em euros

        var local = try lerLocal()
        local.gasto.cotacao = dec("5.6")
        local.gasto.syncStatus = .pending
        local.ciclo.moeda = "USD"
        local.ciclo.syncStatus = .pending
        try local.ctx.save()

        try await refreshDias(local, servidor: servidor)
        try viewModel(local).salvarOuAtualizarCicloLocal(cicloServidor)
        try local.ctx.save()

        local = try lerLocal()
        #expect(local.gasto.cotacao == dec("5.6"))
        #expect(local.gasto.syncStatus == .pending)
        #expect(local.ciclo.moeda == "USD")
        #expect(local.ciclo.syncStatus == .pending)
    }

    /// Sem alteração local, a cotação do servidor (editada em outro aparelho) entra.
    @Test func leituraDoServidorTrocaACotacaoSemAlteracaoLocal() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)
        var local = try lerLocal()

        try await refreshDias(local, servidor: diasDoServidor(cotacao: dec("5.7")))
        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor(moeda: "USD"))
        try local.ctx.save()

        local = try lerLocal()
        #expect(local.gasto.cotacao == dec("5.7"))
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.ciclo.moeda == "USD")
    }

    // MARK: Entrada pelo ViewModel

    @Test func criarGastoEViagemRecebemOsCamposPorParametro() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)
        let local = try lerLocal()
        let vm = viewModel(local)

        try await vm.createNewGasto(title: "Museu", value: 110, dia: local.dia, categoria: .LAZER,
                                    moedaOriginal: "EUR", valorOriginal: 20, cotacao: dec("5.5"))
        try await vm.createNewGasto(title: "Café", value: 8, dia: local.dia, categoria: .ALIMENTACAO)

        let gastos = try local.ctx.fetch(FetchDescriptor<GastosDia>())
        let museu = try #require(gastos.first(where: { $0.titulo == "Museu" }))
        #expect(museu.moedaOriginal == "EUR")
        #expect(museu.valorOriginal == 20)
        #expect(museu.cotacao == dec("5.5"))
        let cafe = try #require(gastos.first(where: { $0.titulo == "Café" }))
        #expect(cafe.moedaOriginal == nil && cafe.valorOriginal == nil && cafe.cotacao == nil)

        let hoje = Calendar.current.startOfDay(for: .now)
        let fim = Calendar.current.date(byAdding: .day, value: 2, to: hoje)!
        try await vm.createNewCiclo(startDate: hoje, endDate: fim, totalValue: 900, titulo: "Nova York", moeda: "USD")
        try await vm.createNewCiclo(startDate: hoje, endDate: fim, totalValue: 300, titulo: "Recife")
        let ciclos = try local.ctx.fetch(FetchDescriptor<CicloSoftex>())
        #expect(ciclos.first(where: { $0.titulo == "Nova York" })?.moeda == "USD")
        #expect(ciclos.first(where: { $0.titulo == "Recife" })?.moeda == "BRL")
    }

    /// A tela de edição de hoje não conhece moeda: sem o parâmetro, a moeda da
    /// viagem fica como está.
    @Test func editarViagemSemMoedaMantemAMoeda() async throws {
        try criarViagemEmEuro()
        #expect(await sync() == 0)
        let local = try lerLocal()
        let vm = viewModel(local)
        let cicloId = try #require(local.ciclo.backendId)
        let edicao = CicloSoftex(valor_total: 3000, gasto_total: 0, periodo: local.ciclo.periodo,
                                 diaria: 1000, titulo: "Lisboa e Porto", dias: nil)

        try await vm.editCiclo(cicloId: cicloId, ciclo: edicao)
        #expect(local.ciclo.moeda == "EUR")

        try await vm.editCiclo(cicloId: cicloId, ciclo: edicao, moeda: "USD")
        #expect(local.ciclo.moeda == "USD")
        #expect(await sync() == 0)
        #expect(api.ciclos.first?.moeda == "USD")
    }

    // MARK: Servidor sem os campos

    @Test func respostaSemOsCamposNaoQuebra() throws {
        let gastoJSON = Data("""
        {"id": 1, "client_id": "c1", "dia_id": 3, "valor": 25.5, "titulo": "Almoço",
         "categoria": "ALIMENTACAO", "comprovante_url": null}
        """.utf8)
        let gasto = try JSONDecoder().decode(GastosDiaResponse.self, from: gastoJSON)
        #expect(gasto.valor == dec("25.5"))
        #expect(gasto.moeda_original == nil && gasto.valor_original == nil && gasto.cotacao == nil)
        let modelo = GastosDia(from: gasto)
        #expect(modelo.moedaOriginal == nil && modelo.cotacao == nil)

        let cicloJSON = Data("""
        {"id": 7, "client_id": "v1", "valor_total": 300, "gasto_total": 0,
         "periodo": "01/09 - 03/09", "diaria": 100, "titulo": "Recife"}
        """.utf8)
        let ciclo = try JSONDecoder().decode(CicloResponse.self, from: cicloJSON)
        #expect(ciclo.moeda == nil)
        #expect(CicloSoftex(from: ciclo).moeda == "BRL")
    }

    /// A cotação vem como texto (o `Decimal` do servidor); o valor original,
    /// como número ou texto. Texto ilegível vira `nil`, sem derrubar a lista.
    @Test func cotacaoEmTextoELida() throws {
        let texto = Data("""
        {"id": 1, "client_id": "c1", "dia_id": 3, "valor": 55.0, "titulo": "Almoço",
         "categoria": "ALIMENTACAO", "comprovante_url": null,
         "moeda_original": "EUR", "valor_original": "10.00", "cotacao": "5.432100"}
        """.utf8)
        let gasto = try JSONDecoder().decode(GastosDiaResponse.self, from: texto)
        #expect(gasto.moeda_original == "EUR")
        #expect(gasto.valor_original == 10)
        #expect(gasto.cotacao == dec("5.4321"))

        let numero = Data("""
        {"id": 1, "valor": 55, "titulo": "Almoço", "categoria": "ALIMENTACAO",
         "moeda_original": null, "valor_original": 10, "cotacao": "x"}
        """.utf8)
        let outro = try JSONDecoder().decode(GastosDiaResponse.self, from: numero)
        #expect(outro.valor_original == 10)
        #expect(outro.cotacao == nil)
        #expect(outro.moeda_original == nil)
    }
}

}  // extension UsuarioGlobalTests
