import Testing
import Foundation
import SwiftData
import SwiftUI
@testable import SoftSpend

/// Lançar e editar gasto em outra moeda pelo `RascunhoGasto` (plano "Lançar
/// gasto em outra moeda", tarefa das telas): a cotação sugerida vem da
/// `CotacaoAPI` (aqui, `FakeCotacaoAPI`), a busca que falha nunca trava o
/// lançamento e o valor em reais é o que conta para total, diária e teto.
@MainActor
struct RascunhoMoedaTests {
    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    /// `UserDefaults` só do teste (a última cotação usada mora nele).
    func defaultsDeTeste() throws -> (UserDefaults, () -> Void) {
        let nome = "RascunhoMoedaTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: nome))
        return (defaults, { defaults.removePersistentDomain(forName: nome) })
    }

    func rascunhoEmEuro(_ api: FakeCotacaoAPI, _ defaults: UserDefaults) -> RascunhoGasto {
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 500), moeda: "EUR",
                              cotacaoAPI: api, defaults: defaults)
        r.titulo = "Museu"
        r.valorTexto = "12,50"
        return r
    }

    /// O mesmo texto que o `ConfirmarGastoView` mostra para este rascunho.
    func textoApoio(_ r: RascunhoGasto, simbolo: String = "€") -> String {
        MoedaNaTela.textoApoioCotacao(
            origem: r.origemCotacao,
            buscando: r.buscandoCotacao,
            cotacaoTexto: r.cotacaoTexto,
            simbolo: simbolo
        )
    }

    // MARK: Acessibilidade da moeda e da cotação

    @Test func seletorMoedaTemAlvoDeQuarentaEQuatroPontos() {
        #expect(MoedaNaTela.alvoToqueSeletorMoeda == 44)
    }

    @Test func conversaoVaiParaLinhaDeBaixoNosTamanhosDeAcessibilidade() {
        #expect(MoedaNaTela.conversaoEmLinhaSeparada(tamanho: .large) == false)
        #expect(MoedaNaTela.conversaoEmLinhaSeparada(tamanho: .accessibility1))
        #expect(MoedaNaTela.conversaoEmLinhaSeparada(tamanho: .accessibility5))
    }

    // MARK: Sugestão

    @Test func sugestaoDoServidorPreencheACotacaoEOValorEmReais() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("6.21"), data: "2026-12-14")
        let r = rascunhoEmEuro(api, defaults)

        // Antes da sugestão: sem cotação, nada em reais e Salvar desligado.
        #expect(r.faltaCotacao)
        #expect(r.valor == 0)
        #expect(r.podeSalvar == false)

        r.prepararCotacao()
        #expect(r.buscandoCotacao)
        #expect(textoApoio(r) == "Buscando a cotação do dia.")
        await r.tarefaCotacao?.value

        #expect(api.chamadas == ["EUR"])
        #expect(r.buscandoCotacao == false)
        #expect(r.cotacaoTexto == "6,21")
        #expect(r.cotacao == dec("6.21"))
        #expect(r.origemCotacao == .bancoCentral(data: "2026-12-14"))
        #expect(textoApoio(r) == "PTAX de 14/12, sem IOF; ajuste se quiser.")
        // 12,50 × 6,21 = 77,625 → R$ 77,63 (meio centavo para cima).
        #expect(r.valorDigitado == dec("12.50"))
        #expect(r.valor == dec("77.63"))
        #expect(r.podeSalvar)
        #expect(r.aviso == nil)
    }

    @Test func dataDeSextaDaRespostaApareceNoTextoDeApoio() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        // 18/12/2026 é sexta; no sábado 19 a PTAX disponível é a desse dia.
        api.responder("EUR", cotacao: dec("6.21"), data: "2026-12-18")
        let r = rascunhoEmEuro(api, defaults)

        r.prepararCotacao()
        await r.tarefaCotacao?.value

        let sexta = try #require(DiaCivil(texto: "2026-12-18"))
        let sabado = try #require(DiaCivil(texto: "2026-12-19"))
        #expect(sexta.diaDaSemana == 6)
        #expect(sabado.diaDaSemana == 7)
        #expect(r.origemCotacao == .bancoCentral(data: "2026-12-18"))
        #expect(textoApoio(r) == "PTAX de 18/12, sem IOF; ajuste se quiser.")
    }

    @Test func dataAusenteUsaOTextoSemDia() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("6.21"), data: nil)
        let r = rascunhoEmEuro(api, defaults)

        r.prepararCotacao()
        await r.tarefaCotacao?.value

        #expect(r.origemCotacao == .bancoCentral(data: nil))
        #expect(r.cotacao == dec("6.21"))
        #expect(r.podeSalvar)
        #expect(textoApoio(r) == "PTAX, sem IOF; ajuste se quiser.")
    }

    @Test(arguments: ["2026-02-30", "2026-12-14T00:00:00Z", "14/12/2026"])
    func dataIlegivelUsaOTextoSemDia(data: String) async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("6.21"), data: data)
        let r = rascunhoEmEuro(api, defaults)

        r.prepararCotacao()
        await r.tarefaCotacao?.value

        #expect(r.origemCotacao == .bancoCentral(data: data))
        #expect(r.cotacao == dec("6.21"))
        #expect(r.podeSalvar)
        #expect(textoApoio(r) == "PTAX, sem IOF; ajuste se quiser.")
    }

    @Test func editarASugestaoRecebidaTiraAMarcaPTAX() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("6.21"), data: "2026-12-14")
        let r = rascunhoEmEuro(api, defaults)

        r.prepararCotacao()
        await r.tarefaCotacao?.value
        #expect(textoApoio(r) == "PTAX de 14/12, sem IOF; ajuste se quiser.")

        r.editarCotacao("6,30")

        #expect(r.origemCotacao == .digitada)
        #expect(textoApoio(r).isEmpty)
    }

    @Test func cotacaoDigitadaNaoETrocadaPelaSugestaoQueChegaDepois() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("6.21"))
        let portao = api.segurar()
        let r = rascunhoEmEuro(api, defaults)

        r.prepararCotacao()
        await portao.aguardarChegada()
        // A pessoa digita a cotação do cartão enquanto a busca está no ar.
        r.editarCotacao("6,30")
        await portao.liberar()
        await r.tarefaCotacao?.value

        #expect(r.cotacaoTexto == "6,30")
        #expect(r.origemCotacao == .digitada)
        #expect(textoApoio(r).isEmpty)
        #expect(r.valor == dec("78.75"))
        // E não busca de novo ao reaparecer a tela.
        r.prepararCotacao()
        #expect(api.chamadas == ["EUR"])
    }

    // MARK: Falha da busca

    /// Os caminhos de falha do enunciado: moeda sem PTAX (404), limite do
    /// servidor (429), Banco Central fora (503), sem internet e outro erro.
    func errosDeBusca() -> [(String, any Error)] {
        [
            ("404", APIError.serverError(message: "cotacao_indisponivel", requestId: "req-teste", statusCode: 404)),
            ("429", APIError.serverError(message: "muitos_pedidos", requestId: "req-teste", statusCode: 429)),
            ("503", APIError.serverError(message: "servico_indisponivel", requestId: "req-teste", statusCode: 503)),
            ("sem internet", URLError(.notConnectedToInternet)),
            ("outro erro", APIError.unknown),
        ]
    }

    @Test func falhasDaBuscaUsamAUltimaCotacaoSemMensagemDeErro() async throws {
        for (nome, erro) in errosDeBusca() {
            let (defaults, limpar) = try defaultsDeTeste()
            defer { limpar() }
            GastoEmMoeda.gravarUltimaCotacao(dec("6.05"), moeda: "EUR", em: defaults)
            let api = FakeCotacaoAPI()
            api.falhar("EUR", erro: erro)
            let r = rascunhoEmEuro(api, defaults)

            r.prepararCotacao()
            await r.tarefaCotacao?.value

            #expect(api.chamadas == ["EUR"], "\(nome): a busca se repetiu")
            #expect(r.cotacaoTexto == "6,05", "\(nome): cotação no campo")
            #expect(r.origemCotacao == .ultimaUsada, "\(nome): origem")
            #expect(textoApoio(r) == "Última cotação que você usou nesta moeda; ajuste se quiser.", "\(nome): apoio")
            #expect(r.valor == dec("75.63"), "\(nome): valor em reais")
            #expect(r.podeSalvar, "\(nome): Salvar")
            #expect(r.aviso == nil, "\(nome): aviso")
            #expect(r.buscandoCotacao == false, "\(nome): busca parada")
        }
    }

    @Test func falhasDaBuscaSemUltimaCotacaoDeixamOCampoVazioEOFormularioUsavel() async throws {
        for (nome, erro) in errosDeBusca() {
            let (defaults, limpar) = try defaultsDeTeste()
            defer { limpar() }
            let api = FakeCotacaoAPI()
            api.falhar("EUR", erro: erro)
            // A última cotação é por moeda: a do dólar não serve para o euro.
            GastoEmMoeda.gravarUltimaCotacao(dec("5.40"), moeda: "USD", em: defaults)
            let r = rascunhoEmEuro(api, defaults)

            r.prepararCotacao()
            await r.tarefaCotacao?.value

            #expect(api.chamadas == ["EUR"], "\(nome): a busca se repetiu")
            #expect(r.cotacaoTexto.isEmpty, "\(nome): campo")
            #expect(r.origemCotacao == nil, "\(nome): origem")
            #expect(r.faltaCotacao, "\(nome): falta cotação")
            #expect(textoApoio(r) == "Digite a cotação (reais por 1 €) para salvar.", "\(nome): apoio")
            #expect(r.podeSalvar == false, "\(nome): Salvar sem cotação")
            #expect(r.aviso == nil, "\(nome): aviso")
            #expect(r.buscandoCotacao == false, "\(nome): busca parada")

            // Digitada à mão, o lançamento segue.
            r.editarCotacao("6,21")
            #expect(r.podeSalvar, "\(nome): Salvar depois de digitar")
            #expect(textoApoio(r).isEmpty, "\(nome): apoio depois de digitar")
        }
    }

    @Test func moedaSemPTAXDeixaOCampoVazioSemMensagemDeErro() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        // Moeda sem resposta configurada recebe o 404 `cotacao_indisponivel`
        // da `FakeCotacaoAPI`, como ARS, UYU, PYG, CLP, COP, MXN e CNY.
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 500), moeda: "ARS",
                              cotacaoAPI: api, defaults: defaults)
        r.titulo = "Táxi"
        r.valorTexto = "12,50"

        r.prepararCotacao()
        await r.tarefaCotacao?.value

        #expect(api.chamadas == ["ARS"])
        #expect(r.cotacaoTexto.isEmpty)
        #expect(r.origemCotacao == nil)
        #expect(textoApoio(r, simbolo: "$") == "Digite a cotação (reais por 1 $) para salvar.")
        #expect(r.podeSalvar == false)
        #expect(r.aviso == nil)

        r.editarCotacao("0,006")
        #expect(r.podeSalvar)
    }

    // MARK: Salvar bloqueado

    @Test func salvarFicaBloqueadoSemCotacaoValida() throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let r = rascunhoEmEuro(FakeCotacaoAPI(), defaults)

        #expect(r.podeSalvar == false)
        #expect(r.iniciarSalvamento() == false)
        #expect(r.salvando == false)

        for invalida in ["", "0", "0,00", "abc", ",", "-6,21"] {
            r.editarCotacao(invalida)
            #expect(r.podeSalvar == false, "cotação \"\(invalida)\" liberou o Salvar")
            #expect(r.valor == 0)
        }

        r.editarCotacao("6.21")  // teclado em inglês
        #expect(r.cotacao == dec("6.21"))
        #expect(r.podeSalvar)
        #expect(r.iniciarSalvamento())
    }

    @Test func tetoDeValorUsaOsReais() throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let r = rascunhoEmEuro(FakeCotacaoAPI(), defaults)
        // Em euro cabe no teto; em reais passa: vale o convertido.
        r.valorTexto = "60.000.000,00"
        r.editarCotacao("2")

        #expect(r.valor == dec("120000000"))
        #expect(r.podeSalvar == false)
        #expect(r.erroValor == LimiteValor.mensagem)

        r.editarCotacao("1,5")
        #expect(r.valor == dec("90000000"))
        #expect(r.podeSalvar)
        #expect(r.erroValor == nil)
    }

    @Test func gastoEmReaisNaoBuscaCotacao() throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 100), cotacaoAPI: api, defaults: defaults)
        r.titulo = "Almoço"
        r.valorTexto = "43,10"

        r.prepararCotacao()

        #expect(r.moeda == "BRL")
        #expect(r.tarefaCotacao == nil)
        #expect(api.chamadas.isEmpty)
        #expect(r.valor == dec("43.10"))
        #expect(r.podeSalvar)
    }

    // MARK: Edição

    @Test func edicaoAbreComACotacaoGuardadaSemBuscarDeNovo() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("7"))
        let gasto = GastosDia(valor: dec("77.63"), titulo: "Museu", categoria: .LAZER)
        gasto.moedaOriginal = "EUR"
        gasto.valorOriginal = dec("12.50")
        gasto.cotacao = dec("6.21")

        let r = RascunhoGasto(editando: gasto, cotacaoAPI: api, defaults: defaults)
        r.prepararCotacao()

        #expect(r.moeda == "EUR")
        #expect(r.valorTexto == "12,50")
        #expect(r.cotacaoTexto == "6,21")
        #expect(r.origemCotacao == .guardada)
        #expect(textoApoio(r).isEmpty)
        #expect(r.valor == dec("77.63"))
        #expect(r.valorAntesDaEdicao == dec("77.63"))
        #expect(r.tarefaCotacao == nil)
        #expect(api.chamadas.isEmpty)
    }

    @Test func edicaoDeGastoEmReaisAbreEmReais() throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let gasto = GastosDia(valor: dec("43.10"), titulo: "Almoço", categoria: .ALIMENTACAO)

        let r = RascunhoGasto(editando: gasto, cotacaoAPI: FakeCotacaoAPI(), defaults: defaults)

        #expect(r.moeda == "BRL")
        #expect(r.valorTexto == "43,10")
        #expect(r.cotacaoTexto.isEmpty)
    }

    @Test func trocarParaOutraMoedaBuscaASugestaoDela() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let api = FakeCotacaoAPI()
        api.responder("USD", cotacao: dec("5.4321"))
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 100), cotacaoAPI: api, defaults: defaults)
        r.valorTexto = "10"

        r.trocarMoeda("USD")
        await r.tarefaCotacao?.value

        #expect(r.moeda == "USD")
        #expect(r.cotacaoTexto == "5,4321")
        #expect(r.valor == dec("54.32"))
        #expect(api.chamadas == ["USD"])
    }
}

// MARK: - Salvar de verdade (CiclosViewModel + banco em memória)

// Em série com as outras suítes do usuário global (o `CiclosViewModel` casa os
// ciclos pelo usuário logado): ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

@MainActor
struct RascunhoMoedaSalvarTests {
    let container: ModelContainer
    let userId: String
    let crypto = ComprovanteCrypto(armazem: ArmazemDeChaveFalso())

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    struct Local {
        let ctx: ModelContext
        let ciclo: CicloSoftex
        let dia: DiaSoftex
    }

    /// Viagem em euro com um dia (hoje) e, se pedido, um gasto de € 12,50 a 6,21.
    func viagemEmEuro(comGasto: Bool) throws -> Local {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: userId, valor_total: 3000, gasto_total: comGasto ? dec("77.63") : 0,
                                periodo: "01/09 - 03/09", diaria: 1000, titulo: "Lisboa", dias: [])
        ciclo.moeda = "EUR"
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        if comGasto {
            let gasto = GastosDia(valor: dec("77.63"), titulo: "Museu", categoria: .LAZER, dia: dia)
            gasto.moedaOriginal = "EUR"
            gasto.valorOriginal = dec("12.50")
            gasto.cotacao = dec("6.21")
            ctx.insert(gasto)
        }
        try ctx.save()
        return Local(ctx: ctx, ciclo: ciclo, dia: dia)
    }

    func viewModel(_ local: Local) -> CiclosViewModel {
        let vm = CiclosViewModel(estaConectado: { false }, crypto: crypto)
        vm.pedirEnvio = {}
        vm.modelContext = local.ctx
        vm.allCiclos = [local.ciclo]
        vm.atualCiclo = local.ciclo
        return vm
    }

    func defaultsDeTeste() throws -> (UserDefaults, () -> Void) {
        let nome = "RascunhoMoedaSalvarTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: nome))
        return (defaults, { defaults.removePersistentDomain(forName: nome) })
    }

    @Test func gastoNovoVemNaMoedaDaViagemESalvaOsTresCampos() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let local = try viagemEmEuro(comGasto: false)
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("6.21"))

        // Sem moeda informada: vem a da viagem do dia (regra 5).
        let r = RascunhoGasto(dia: local.dia, cotacaoAPI: api, defaults: defaults)
        #expect(r.moeda == "EUR")
        r.titulo = "Museu"
        r.valorTexto = "12,50"
        r.prepararCotacao()
        await r.tarefaCotacao?.value

        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))

        let gasto = try #require(local.dia.gastos.first)
        #expect(gasto.valor == dec("77.63"))
        #expect(gasto.moedaOriginal == "EUR")
        #expect(gasto.valorOriginal == dec("12.50"))
        #expect(gasto.cotacao == dec("6.21"))
        // A cotação salva vira a "última usada" do euro.
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == dec("6.21"))
    }

    @Test func edicaoSemMexerMantemACotacaoGuardada() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let local = try viagemEmEuro(comGasto: true)
        let gasto = try #require(local.dia.gastos.first)
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("7"))

        let r = RascunhoGasto(editando: gasto, cotacaoAPI: api, defaults: defaults)
        r.prepararCotacao()
        r.titulo = "Museu do Azulejo"
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))

        #expect(api.chamadas.isEmpty)
        #expect(gasto.titulo == "Museu do Azulejo")
        #expect(gasto.valor == dec("77.63"))
        #expect(gasto.moedaOriginal == "EUR")
        #expect(gasto.valorOriginal == dec("12.50"))
        #expect(gasto.cotacao == dec("6.21"))
    }

    /// O servidor aceita 1 centavo de diferença entre o valor e a conta
    /// (12,50 × 6,21 = 77,63). Gasto vindo assim de outro aparelho, editado
    /// só no título, mantém o valor em reais guardado.
    @Test func edicaoSemMexerNoValorMantemOCentavoGuardado() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let local = try viagemEmEuro(comGasto: true)
        let gasto = try #require(local.dia.gastos.first)
        gasto.valor = dec("77.62")
        try local.ctx.save()

        let r = RascunhoGasto(editando: gasto, cotacaoAPI: FakeCotacaoAPI(), defaults: defaults)
        #expect(r.valor == dec("77.62"))
        r.titulo = "Museu do Azulejo"
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))

        #expect(gasto.valor == dec("77.62"))
        #expect(gasto.cotacao == dec("6.21"))

        // Mexer na cotação recalcula pela conta.
        let r2 = RascunhoGasto(editando: gasto, cotacaoAPI: FakeCotacaoAPI(), defaults: defaults)
        r2.editarCotacao("6,22")
        #expect(r2.valor == dec("77.75"))
        r2.editarCotacao("6,21")
        #expect(r2.valor == dec("77.62"))
    }

    @Test func trocarParaReaisNaEdicaoLimpaOsTresCampos() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let local = try viagemEmEuro(comGasto: true)
        let gasto = try #require(local.dia.gastos.first)
        let api = FakeCotacaoAPI()

        let r = RascunhoGasto(editando: gasto, cotacaoAPI: api, defaults: defaults)
        r.trocarMoeda("BRL")
        #expect(r.emReais)
        #expect(r.cotacaoTexto.isEmpty)
        #expect(r.cotacao == nil)
        r.valorTexto = "80,00"
        #expect(r.valor == dec("80"))

        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))

        #expect(api.chamadas.isEmpty)
        #expect(gasto.valor == dec("80"))
        #expect(gasto.moedaOriginal == nil)
        #expect(gasto.valorOriginal == nil)
        #expect(gasto.cotacao == nil)
    }
}

}
