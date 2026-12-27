import Testing
import Foundation
import SwiftData
@testable import SoftSpend

// Em série com as outras suítes do usuário global (o `CiclosViewModel` casa os
// ciclos pelo usuário logado): ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// Telas do "Quem pagou" e a linha "A reembolsar": o campo do lançamento
/// (`RascunhoGasto.quemPagou`/`mudancaNoQuemPagou`), o envio que sai dele e
/// os textos de `QuemPagouNaTela`. Molde do `QuemPagouSyncTests` e do
/// `LancamentoGastoTests`.
@MainActor
struct QuemPagouTelaTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    let userId: String
    let crypto = ComprovanteCrypto(armazem: ArmazemDeChaveFalso())
    let defaults: UserDefaults

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        userId = AuthService.shared.currentUser?.id ?? ""
        defaults = try #require(UserDefaults(suiteName: "QuemPagouTelaTests-\(UUID().uuidString)"))
    }

    // MARK: Apoio

    struct Local {
        let ctx: ModelContext
        let ciclo: CicloSoftex
        let dia: DiaSoftex
    }

    /// Viagem → dia, já enviados (sem gasto).
    func criarViagemEnviada() async throws -> Local {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 3000, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 1000, titulo: "Congresso", dias: []
        )
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()
        #expect(await sync() == 0)
        api.limparChamadas()
        return try lerLocal()
    }

    func lerLocal() throws -> Local {
        let ctx = ModelContext(container)
        let ciclos = try ctx.fetch(FetchDescriptor<CicloSoftex>())
        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        try #require(ciclos.count == 1 && dias.count == 1)
        return Local(ctx: ctx, ciclo: ciclos[0], dia: dias[0])
    }

    func gastoUnico(_ local: Local) throws -> GastosDia {
        let gastos = try local.ctx.fetch(FetchDescriptor<GastosDia>())
        try #require(gastos.count == 1)
        return gastos[0]
    }

    func sync() async -> Int {
        await SyncActor(modelContainer: container, api: api, crypto: crypto)
            .sync(agora: .now, sessao: ControleDeSessao().abrir(userId: userId), forcar: true)
    }

    func viewModel(_ local: Local) -> CiclosViewModel {
        let vm = CiclosViewModel(estaConectado: { false }, crypto: crypto)
        vm.pedirEnvio = {}
        vm.modelContext = local.ctx
        vm.allCiclos = [local.ciclo]
        vm.atualCiclo = local.ciclo
        return vm
    }

    /// Gasto novo de R$ 55 pelo formulário, com a opção escolhida no campo.
    func lancar(_ local: Local, marca: QuemPagou?) async throws {
        let rascunho = RascunhoGasto(dia: local.dia, defaults: defaults)
        rascunho.titulo = "Almoço"
        rascunho.valorTexto = "55,00"
        rascunho.quemPagou = marca
        try await rascunho.salvar(em: viewModel(local))
    }

    /// Lança (já enviado) e devolve o local relido.
    func gastoEnviado(marca: QuemPagou?) async throws -> Local {
        let local = try await criarViagemEnviada()
        try await lancar(local, marca: marca)
        #expect(await sync() == 0)
        api.limparChamadas()
        return try lerLocal()
    }

    /// Abre a edição do gasto, troca a marca (ou não) e salva.
    func editar(_ local: Local, titulo: String = "Almoço com cliente",
                escolher marca: QuemPagou? = nil, mexer: Bool = false) async throws -> RascunhoGasto {
        let rascunho = RascunhoGasto(editando: try gastoUnico(local), defaults: defaults)
        rascunho.titulo = titulo
        if mexer { rascunho.quemPagou = marca }
        try await rascunho.salvar(em: viewModel(local))
        return rascunho
    }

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

    // MARK: Gasto novo

    @Test(arguments: [QuemPagou.proprio, .empresa, .adiantamento])
    func lancarComMarcaGravaESobe(_ marca: QuemPagou) async throws {
        let local = try await criarViagemEnviada()
        try await lancar(local, marca: marca)

        let gasto = try gastoUnico(try lerLocal())
        #expect(gasto.quemPagou == marca)
        #expect(gasto.pagoPorMexido)

        #expect(await sync() == 0)
        #expect(try corpo(try ultimoPost())["pago_por"] as? String == marca.rawValue)
        #expect(api.gastos.first?.pagoPor == marca.rawValue)
        #expect(try gastoUnico(try lerLocal()).quemPagou == marca)
    }

    @Test func lancarNaoInformadoNaoMandaPagoPor() async throws {
        let local = try await criarViagemEnviada()
        try await lancar(local, marca: nil)

        let gasto = try gastoUnico(try lerLocal())
        #expect(gasto.pagoPor == nil)
        #expect(!gasto.pagoPorMexido)

        #expect(await sync() == 0)
        #expect(!(try corpo(try ultimoPost())).keys.contains("pago_por"))
        #expect(api.gastos.first?.pagoPor == nil)
    }

    @Test func gastoNovoAbreEmNaoInformado() {
        let rascunho = RascunhoGasto(dia: nil, defaults: defaults)
        #expect(rascunho.quemPagou == nil)
        #expect(rascunho.quemPagouInicial == nil)
        #expect(rascunho.mudancaNoQuemPagou == .manter)
        rascunho.quemPagou = .empresa
        #expect(rascunho.mudancaNoQuemPagou == .definir(.empresa))
    }

    // MARK: Edição

    @Test func editarSemMexerNaMarcaSaiManterEOPutVaiSemAChave() async throws {
        let local = try await gastoEnviado(marca: .empresa)

        let rascunho = try await editar(local)
        #expect(rascunho.quemPagou == .empresa)
        #expect(rascunho.mudancaNoQuemPagou == .manter)
        #expect(!(try gastoUnico(try lerLocal())).pagoPorMexido)

        #expect(await sync() == 0)
        let pedido = try ultimoPut()
        #expect(!pedido.enviarPagoPor)
        let enviado = try corpo(pedido)
        #expect(enviado["titulo"] as? String == "Almoço com cliente")
        #expect(!enviado.keys.contains("pago_por"))
        #expect(api.gastos.first?.pagoPor == "EMPRESA")
    }

    @Test func editarTrocandoAMarcaMandaOValorNovo() async throws {
        let local = try await gastoEnviado(marca: .empresa)

        let rascunho = try await editar(local, escolher: .proprio, mexer: true)
        #expect(rascunho.mudancaNoQuemPagou == .definir(.proprio))

        #expect(await sync() == 0)
        #expect(try corpo(try ultimoPut())["pago_por"] as? String == "PROPRIO")
        #expect(api.gastos.first?.pagoPor == "PROPRIO")
        #expect(try gastoUnico(try lerLocal()).quemPagou == .proprio)
    }

    @Test func voltarParaNaoInformadoMandaNull() async throws {
        let local = try await gastoEnviado(marca: .adiantamento)

        let rascunho = try await editar(local, escolher: nil, mexer: true)
        #expect(rascunho.mudancaNoQuemPagou == .definir(nil))

        #expect(await sync() == 0)
        let enviado = try corpo(try ultimoPut())
        #expect(enviado.keys.contains("pago_por"))
        #expect(enviado["pago_por"] is NSNull)
        #expect(api.gastos.first?.pagoPor == nil)
        #expect(try gastoUnico(try lerLocal()).pagoPor == nil)
    }

    /// Escolher de novo a opção que já estava não manda `pago_por`.
    @Test func escolherAMesmaOpcaoDaManter() async throws {
        let local = try await gastoEnviado(marca: .proprio)

        let rascunho = try await editar(local, escolher: .proprio, mexer: true)
        #expect(rascunho.mudancaNoQuemPagou == .manter)

        #expect(await sync() == 0)
        #expect(!(try corpo(try ultimoPut())).keys.contains("pago_por"))
    }

    @Test func lancarDeNovoNaoCopiaAMarca() async throws {
        let local = try await gastoEnviado(marca: .proprio)
        let original = try gastoUnico(local)

        let rascunho = RascunhoGasto(copiando: original, dia: local.dia, defaults: defaults)
        #expect(rascunho.quemPagou == nil)
        #expect(rascunho.quemPagouInicial == nil)
        #expect(rascunho.mudancaNoQuemPagou == .manter)
        #expect(QuemPagouNaTela.rotulo(rascunho.quemPagou) == "Não informado")
    }

    // MARK: Textos

    @Test func opcoesDoMenuNaOrdem() {
        #expect(QuemPagouNaTela.opcoes.map(QuemPagouNaTela.rotulo) ==
                ["Não informado", "Do próprio bolso", "Cartão da empresa", "Adiantamento"])
        #expect(QuemPagouNaTela.ajuda == "Só o que você pagou do próprio bolso entra no total a reembolsar.")
        #expect(QuemPagouNaTela.rotuloAcessivel(nil) == "Quem pagou, Não informado")
        #expect(QuemPagouNaTela.rotuloAcessivel(.empresa) == "Quem pagou, Cartão da empresa")
        #expect(QuemPagouNaTela.alvoToque >= 44)
    }

    @Test func linhaDoDetalheSoComMarca() {
        #expect(QuemPagouNaTela.textoDetalhe(nil) == nil)
        #expect(QuemPagouNaTela.textoDetalhe(.proprio) == "Pago: Do próprio bolso")
        #expect(QuemPagouNaTela.textoDetalhe(.adiantamento) == "Pago: Adiantamento")
    }

    // MARK: A reembolsar

    typealias Item = ReembolsoDaViagem.Item

    @Test func temMarcaIgnoraApagados() {
        #expect(!ReembolsoDaViagem.temMarca([]))
        #expect(!ReembolsoDaViagem.temMarca([Item(valor: 10, quemPagou: nil, apagado: false)]))
        #expect(!ReembolsoDaViagem.temMarca([Item(valor: 10, quemPagou: .proprio, apagado: true)]))
        #expect(ReembolsoDaViagem.temMarca([Item(valor: 10, quemPagou: .empresa, apagado: false)]))
    }

    /// Gasto marcado apagado, ou de dia apagado, não conta como marca.
    @Test func temMarcaComGastoOuDiaApagadoDaFalse() throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 3000, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 1000, titulo: "Congresso", dias: []
        )
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let gasto = GastosDia(valor: 55, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        gasto.pagoPor = QuemPagou.proprio.rawValue
        ctx.insert(gasto)
        try ctx.save()
        #expect(ReembolsoDaViagem.temMarca(ReembolsoDaViagem.itens(de: ciclo)))

        gasto.deletadoEm = .now
        #expect(!ReembolsoDaViagem.temMarca(ReembolsoDaViagem.itens(de: ciclo)))
        #expect(QuemPagouNaTela.textoReembolso(ReembolsoDaViagem.itens(de: ciclo)) == nil)

        gasto.deletadoEm = nil
        dia.deletadoEm = .now
        #expect(!ReembolsoDaViagem.temMarca(ReembolsoDaViagem.itens(de: ciclo)))
        #expect(QuemPagouNaTela.textoReembolso(ReembolsoDaViagem.itens(de: ciclo)) == nil)
    }

    @Test func linhaReembolsoSomeSemMarcas() {
        #expect(QuemPagouNaTela.textoReembolso([]) == nil)
        #expect(QuemPagouNaTela.textoReembolso([
            Item(valor: 10, quemPagou: nil, apagado: false),
            Item(valor: 20, quemPagou: nil, apagado: false),
        ]) == nil)
    }

    @Test func linhaReembolsoSoComEmpresaMostraZero() {
        #expect(QuemPagouNaTela.textoReembolso([Item(valor: 80, quemPagou: .empresa, apagado: false)])
                == "A reembolsar: \(formatarBRL(0))")
        #expect(formatarBRL(0).hasSuffix("0,00"))
    }

    /// Gasto em EUR: entra o valor em reais guardado, nunca o original.
    @Test func linhaReembolsoSomaEmReaisNaoOOriginal() throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 3000, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 1000, titulo: "Lisboa", dias: []
        )
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let jantar = GastosDia(valor: Decimal(string: "77.63")!, titulo: "Jantar", categoria: .ALIMENTACAO, dia: dia)
        jantar.moedaOriginal = "EUR"
        jantar.valorOriginal = Decimal(string: "12.50")!
        jantar.cotacao = Decimal(string: "6.2104")!
        jantar.pagoPor = QuemPagou.proprio.rawValue
        ctx.insert(jantar)
        let taxi = GastosDia(valor: 30, titulo: "Táxi", categoria: .TRANSPORTE, dia: dia)
        taxi.pagoPor = QuemPagou.empresa.rawValue
        ctx.insert(taxi)
        try ctx.save()

        let texto = QuemPagouNaTela.textoReembolso(ReembolsoDaViagem.itens(de: ciclo))
        #expect(texto == "A reembolsar: \(formatarBRL(Decimal(string: "77.63")!))")
        #expect(texto?.contains("77,63") == true)
        #expect(texto?.contains("12,50") == false)
    }
}

}
