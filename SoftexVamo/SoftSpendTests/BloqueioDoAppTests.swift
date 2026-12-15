import Testing
import Foundation
import LocalAuthentication
import SwiftData
import SwiftUI
@testable import SoftSpend

/// `Services/BloqueioDoApp.swift`: as fases da cena e os pedidos ao sistema
/// viram eventos da tabela (`EstadoDoBloqueioTests`). Relógio falso em
/// milissegundos, pedido falso com respostas na fila e log capturado.
@MainActor
struct BloqueioDoAppTests {

    /// O bloqueio montado com tudo falso.
    @MainActor
    final class Bancada {
        var agora: Int64 = 1_000_000
        var sessao = true
        var temTrava: Bool
        let guarda: BloqueioEmMemoria
        /// Respostas do pedido, na ordem; vazia = desbloqueou.
        var respostas: [() throws -> ResultadoBiometria?] = []
        /// Roda dentro do pedido, antes de responder (sair do app no meio...).
        var duranteOPedido: (() -> Void)?
        var pedidos = 0
        var logs: [String] = []
        var cortinas: [(EstadoDaCortina, Bool)] = []
        var mudancasDeAtivo: [Bool] = []
        /// Respostas de pedidos feitos de dentro de outro (toque duplo).
        var outrosResultados: [ResultadoBiometria?] = []
        var bloqueio: BloqueioDoApp!

        init(ativo: Bool = true, temTrava: Bool = true, guarda compartilhada: BloqueioEmMemoria? = nil) {
            self.temTrava = temTrava
            guarda = compartilhada ?? BloqueioEmMemoria(ativo: ativo)
            bloqueio = BloqueioDoApp(
                guarda: guarda,
                agora: { [unowned self] in self.agora },
                temSessao: { [unowned self] in self.sessao },
                pedidor: { [unowned self] in
                    self.pedidos += 1
                    self.duranteOPedido?()
                    // Um pedido de verdade espera a pessoa: deixa outras Tasks rodarem no meio.
                    for _ in 0..<3 { await Task.yield() }
                    let resposta: () throws -> ResultadoBiometria? =
                        self.respostas.isEmpty ? { .desbloqueou } : self.respostas.removeFirst()
                    return try resposta()
                },
                temTrava: { [unowned self] in self.temTrava },
                registrar: { [unowned self] in self.logs.append($0) }
            )
            bloqueio.aoMudarCortina = { [unowned self] cortina, teclado in self.cortinas.append((cortina, teclado)) }
            bloqueio.aoMudarAtivo = { [unowned self] in self.mudancasDeAtivo.append($0) }
        }

        /// Primeira abertura já resolvida (desbloqueada), app na frente.
        func abertoNaFrente() async {
            bloqueio.mudouFase(.active)
            _ = await bloqueio.tarefaAutomatica?.value
        }

        func sair() { bloqueio.mudouFase(.inactive); bloqueio.mudouFase(.background) }

        func voltar(depoisDe ms: Int64) {
            agora += ms
            bloqueio.mudouFase(.inactive)
            bloqueio.mudouFase(.active)
        }
    }

    struct ErroQualquer: Error {}

    // MARK: Primeira abertura e prazo de 30 s

    @Test func primeiraAberturaComSessaoTrancaEPedeSozinhoUmaVez() async {
        let b = Bancada()
        b.respostas = [{ .cancelou }]
        #expect(b.bloqueio.cortina == .privacidade)  // antes da cena aparecer
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.cortina == .trancada)
        #expect(b.bloqueio.tarefaAutomatica != nil)
        _ = await b.bloqueio.tarefaAutomatica?.value
        #expect(b.pedidos == 1)
        // Cancelou: continua trancado e não pede sozinho de novo.
        #expect(b.bloqueio.estado == .trancado(pedirSozinho: false))
        b.bloqueio.mudouFase(.inactive)
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.tarefaAutomatica == nil)
        #expect(b.pedidos == 1)
    }

    @Test func primeiraAberturaSemSessaoNaoTranca() {
        let b = Bancada()
        b.sessao = false
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.estado == .livre)
        #expect(b.bloqueio.cortina == .aberta)
        #expect(b.pedidos == 0)
    }

    @Test func desligadoNuncaTranca() {
        let b = Bancada(ativo: false)
        #expect(b.bloqueio.cortina == .aberta)
        b.bloqueio.mudouFase(.active)
        b.sair()
        b.voltar(depoisDe: 3_600_000)
        #expect(b.bloqueio.estado == .livre)
        #expect(b.cortinas.isEmpty)
    }

    @Test func foraPor29sNaoTranca() async {
        let b = Bancada()
        await b.abertoNaFrente()
        b.sair()
        b.voltar(depoisDe: 29_000)
        #expect(b.bloqueio.estado == .livre)
        #expect(b.bloqueio.cortina == .aberta)
    }

    @Test func foraPor30sCravadosNaoTranca() async {
        let b = Bancada()
        await b.abertoNaFrente()
        b.sair()
        b.voltar(depoisDe: 30_000)
        #expect(b.bloqueio.estado == .livre)
    }

    @Test func foraPor31sTrancaEPede() async {
        let b = Bancada()
        await b.abertoNaFrente()
        let pedidosAntes = b.pedidos
        b.sair()
        b.voltar(depoisDe: 31_000)
        #expect(b.bloqueio.cortina == .trancada)
        _ = await b.bloqueio.tarefaAutomatica?.value
        #expect(b.pedidos == pedidosAntes + 1)
        #expect(b.bloqueio.estado == .livre)
        #expect(b.bloqueio.cortina == .aberta)
    }

    @Test func inativoSemIrAoFundoNaoContaTempo() async {
        // Central de Controle aberta por um minuto: a cena fica só inativa.
        let b = Bancada()
        await b.abertoNaFrente()
        b.bloqueio.mudouFase(.inactive)
        b.agora += 60_000
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.estado == .livre)
    }

    @Test func relogioMonotonicoNaoVoltaParaTras() {
        let a = RelogioMonotonico.agoraMs()
        let b = RelogioMonotonico.agoraMs()
        #expect(b >= a)
        #expect(a > 0)
    }

    // MARK: Cortina

    @Test func cortinaDePrivacidadeNoSeletorENoFundo() async {
        let b = Bancada()
        await b.abertoNaFrente()
        b.bloqueio.mudouFase(.inactive)
        #expect(b.bloqueio.cortina == .privacidade)
        #expect(b.cortinas.last?.1 == false)   // seletor: o teclado fica
        b.bloqueio.mudouFase(.background)
        #expect(b.bloqueio.cortina == .privacidade)
        b.voltar(depoisDe: 1_000)
        #expect(b.bloqueio.cortina == .aberta)
    }

    @Test func trancadaSoltaOTeclado() {
        let b = Bancada()
        b.bloqueio.mudouFase(.active)
        #expect(b.cortinas.last?.0 == .trancada)
        #expect(b.cortinas.last?.1 == true)
    }

    @Test func pedidoDoPerfilNaoCobreATelaPorTrasDoFaceID() async {
        let b = Bancada(ativo: true)
        await b.abertoNaFrente()
        var cortinaDuranteOPedido: EstadoDaCortina?
        b.duranteOPedido = { [unowned b] in
            b.bloqueio.mudouFase(.inactive)   // o Face ID deixa a cena inativa
            cortinaDuranteOPedido = b.bloqueio.cortina
        }
        b.respostas = [{ .cancelou }]
        await b.bloqueio.desligarComConfirmacao()
        #expect(cortinaDuranteOPedido == .aberta)
    }

    // MARK: Pedido

    @Test func cancelarMantemTrancadoEToqueDesbloqueia() async {
        let b = Bancada()
        b.respostas = [{ .cancelou }, { .desbloqueou }]
        await b.abertoNaFrente()
        #expect(b.bloqueio.cortina == .trancada)
        #expect(b.logs.isEmpty)   // cancelar não é erro
        let resultado = await b.bloqueio.desbloquear()
        #expect(resultado == .desbloqueou)
        #expect(b.bloqueio.cortina == .aberta)
    }

    @Test func erroDoPedidoVaiAoLogSemMensagemESeparadoDoCancelamento() async {
        let b = Bancada()
        b.respostas = [{ throw LAError(.biometryLockout) }]
        await b.abertoNaFrente()
        #expect(b.bloqueio.estado == .trancado(pedirSozinho: false))
        #expect(b.logs.count == 1)
        #expect(b.logs.first?.hasPrefix("pedido de desbloqueio falhou (") == true)
        #expect(b.logs.first?.contains(LAErrorDomain) == true)
    }

    @Test func cancelamentoDaTaskViraInterrompidoSemLog() async {
        let b = Bancada()
        b.respostas = [{ throw CancellationError() }]
        await b.abertoNaFrente()
        #expect(b.bloqueio.estado == .trancado(pedirSozinho: false))
        #expect(b.logs.isEmpty)
    }

    @Test func pedidoQueNaoAbriuContinuaTrancado() async {
        let b = Bancada()
        b.respostas = [{ nil }]
        await b.abertoNaFrente()
        #expect(b.bloqueio.estado == .trancado(pedirSozinho: false))
    }

    @Test func desbloquearComACortinaAbertaNaoPede() async {
        let b = Bancada()
        await b.abertoNaFrente()
        let antes = b.pedidos
        #expect(await b.bloqueio.desbloquear() == nil)
        #expect(await b.bloqueio.desbloquearSozinho() == nil)
        #expect(b.pedidos == antes)
    }

    @Test func doisToquesNaoAbremDoisPedidos() async {
        let b = Bancada()
        b.respostas = [{ .cancelou }]
        await b.abertoNaFrente()
        b.duranteOPedido = { [unowned b] in
            b.duranteOPedido = nil
            Task { @MainActor in
                let resultado = await b.bloqueio.desbloquear()
                b.outrosResultados.append(resultado)
            }
        }
        b.respostas = [{ .desbloqueou }]
        await b.bloqueio.desbloquear()
        for _ in 0..<5 { await Task.yield() }
        #expect(b.pedidos == 2)   // o automático + um toque
        #expect(b.outrosResultados.count == 1)
        #expect(b.outrosResultados.first == .some(nil))
        #expect(b.bloqueio.estado == .livre)
    }

    @Test func idaAoFundoNoMeioDoPedidoQueDesbloqueiaNaoTrancaNaVolta() async {
        // Código do iPhone digitado numa tela do sistema: a cena pode ir ao fundo.
        let b = Bancada()
        b.duranteOPedido = { [unowned b] in
            b.bloqueio.mudouFase(.background)
            b.agora += 40_000
            b.bloqueio.mudouFase(.active)
        }
        await b.abertoNaFrente()
        #expect(b.bloqueio.estado == .livre)
    }

    @Test func homeComOPedidoDoPerfilAbertoEVoltaDepoisDe31sTranca() async {
        let b = Bancada()
        b.duranteOPedido = nil
        await b.abertoNaFrente()
        b.duranteOPedido = { [unowned b] in
            b.bloqueio.mudouFase(.background)
            b.agora += 31_000
            b.bloqueio.mudouFase(.active)
        }
        b.respostas = [{ .cancelou }]
        await b.bloqueio.desligarComConfirmacao()
        #expect(b.bloqueio.estado == .trancado(pedirSozinho: true))
        #expect(b.guarda.ativo)
        // A cena já está ativa: a cortina pede sozinha logo depois.
        b.duranteOPedido = nil
        #expect(b.bloqueio.tarefaAutomatica != nil)
        _ = await b.bloqueio.tarefaAutomatica?.value
        #expect(b.bloqueio.estado == .livre)
    }

    // MARK: Sem código no iPhone

    @Test func semTravaDestrancaSemDesligar() async {
        let b = Bancada()
        b.respostas = [{ .semTrava }]
        await b.abertoNaFrente()
        #expect(b.bloqueio.estado == .livre)
        #expect(b.bloqueio.cortina == .aberta)
        #expect(b.bloqueio.ativo)
        #expect(b.guarda.gravados.isEmpty)
        #expect(b.mudancasDeAtivo.isEmpty)
    }

    @Test func primeiraAberturaComIPhoneSemCodigoNaoTrancaNemPede() {
        let b = Bancada(temTrava: false)
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.estado == .livre)
        #expect(b.bloqueio.cortina == .aberta)
        #expect(b.bloqueio.tarefaAutomatica == nil)
        #expect(b.pedidos == 0)
        #expect(b.bloqueio.ativo)
    }

    @Test func voltaDepoisDe30sComIPhoneSemCodigoNaoTrancaNemPede() {
        let b = Bancada(temTrava: false)
        b.bloqueio.mudouFase(.active)
        b.sair()
        b.voltar(depoisDe: 31_000)
        #expect(b.bloqueio.estado == .livre)
        #expect(b.bloqueio.cortina == .aberta)
        #expect(b.bloqueio.tarefaAutomatica == nil)
        #expect(b.pedidos == 0)
    }

    @Test func codigoDeVoltaFazVoltaDepoisDe30sTrancar() async {
        let b = Bancada(temTrava: false)
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.estado == .livre)

        b.temTrava = true
        b.sair()
        b.voltar(depoisDe: 31_000)
        #expect(b.bloqueio.cortina == .trancada)
        #expect(b.bloqueio.tarefaAutomatica != nil)
        _ = await b.bloqueio.tarefaAutomatica?.value
        #expect(b.pedidos == 1)
        #expect(b.bloqueio.estado == .livre)
    }

    @Test func codigoDeVoltaFazAAberturaSeguinteTrancar() async {
        let guarda = BloqueioEmMemoria(ativo: true)
        let primeira = Bancada(temTrava: false, guarda: guarda)
        primeira.bloqueio.mudouFase(.active)
        #expect(primeira.bloqueio.estado == .livre)
        #expect(primeira.pedidos == 0)

        let segunda = Bancada(temTrava: true, guarda: guarda)
        segunda.bloqueio.mudouFase(.active)
        #expect(segunda.bloqueio.cortina == .trancada)
        #expect(segunda.bloqueio.tarefaAutomatica != nil)
        _ = await segunda.bloqueio.tarefaAutomatica?.value
        #expect(segunda.pedidos == 1)
        #expect(guarda.gravados.isEmpty)
    }

    @Test func traducaoDosErrosDoLAContext() {
        #expect(Biometria.traduzir(LAError(.passcodeNotSet)) == .resultado(.semTrava))
        #expect(Biometria.traduzir(LAError(.userCancel)) == .resultado(.cancelou))
        #expect(Biometria.traduzir(LAError(.systemCancel)) == .resultado(.cancelou))
        #expect(Biometria.traduzir(LAError(.appCancel)) == .resultado(.cancelou))
        #expect(Biometria.traduzir(LAError(.userFallback)) == .resultado(.cancelou))
        #expect(Biometria.traduzir(LAError(.notInteractive)) == .naoAbriu)
        #expect(Biometria.traduzir(LAError(.biometryLockout)) == .erro)
        #expect(Biometria.traduzir(LAError(.authenticationFailed)) == .erro)
        #expect(Biometria.traduzir(ErroQualquer()) == .erro)
    }

    // MARK: Perfil

    @Test func ligarPedeConfirmacaoAntesDeGravar() async {
        let b = Bancada(ativo: false)
        await b.abertoNaFrente()
        b.respostas = [{ .cancelou }]
        await b.bloqueio.ligarComConfirmacao()
        #expect(!b.bloqueio.ativo)
        #expect(b.guarda.gravados.isEmpty)
        await b.bloqueio.ligarComConfirmacao()
        #expect(b.bloqueio.ativo)
        #expect(b.guarda.gravados == [true])
        #expect(b.mudancasDeAtivo == [true])
        #expect(b.pedidos == 2)
    }

    @Test func desligarPedeConfirmacao() async {
        let b = Bancada()
        await b.abertoNaFrente()
        b.respostas = [{ .cancelou }]
        await b.bloqueio.desligarComConfirmacao()
        #expect(b.bloqueio.ativo)
        await b.bloqueio.desligarComConfirmacao()
        #expect(!b.bloqueio.ativo)
        #expect(b.guarda.gravados == [false])
    }

    @Test func desligarComOPedidoDoAparelhoSemCodigoNaoGrava() async {
        let b = Bancada()
        await b.abertoNaFrente()
        b.temTrava = false
        b.respostas = [{ .semTrava }]
        let resultado = await b.bloqueio.desligarComConfirmacao()
        #expect(resultado == .semTrava)
        #expect(b.bloqueio.ativo)
        #expect(b.guarda.gravados.isEmpty)
    }

    @Test func desligarDestrancaNaHora() {
        let b = Bancada()
        b.respostas = [{ .cancelou }]
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.cortina == .trancada)
        b.bloqueio.desligar()   // "Sair da conta" na cortina
        #expect(b.bloqueio.cortina == .aberta)
        #expect(!b.bloqueio.ativo)
    }

    @Test func sairDaContaDesligaOBloqueio() {
        let auth = AuthService.deTeste()
        var desligou = 0
        auth.desligarBloqueio = { desligou += 1 }
        auth.apagarTokensDoKeychain = {}
        auth.descartarTokensEmMemoria = {}
        auth.apagarResumoDoWidget = {}
        auth.lerRefreshTokenParaRevogar = { nil }
        auth.logout(revogandoNoServidor: false)
        #expect(desligou == 1)
    }

    @Test func sairDaContaComIPhoneSemCodigoAindaDesliga() {
        let b = Bancada(temTrava: false)
        b.bloqueio.mudouFase(.active)
        #expect(b.bloqueio.estado == .livre)

        let auth = AuthService.deTeste()
        auth.desligarBloqueio = { b.bloqueio.desligar() }
        auth.apagarTokensDoKeychain = {}
        auth.descartarTokensEmMemoria = {}
        auth.apagarResumoDoWidget = {}
        auth.lerRefreshTokenParaRevogar = { nil }
        auth.logout(revogandoNoServidor: false)

        #expect(!b.bloqueio.ativo)
        #expect(b.guarda.gravados == [false])
    }

    // MARK: Widget, atalho e avisos

    @Test func widgetComBloqueioLigadoNaoMostraAViagem() throws {
        let defaults = try #require(UserDefaults(suiteName: "BloqueioWidget-\(UUID().uuidString)"))
        let painel = PainelHoje(userId: "u1", cicloId: UUID(), cidade: "Cuiabá, MT", diaria: 180,
                                dias: [DiaPainel(data: "2026-07-10", gasto: 20)])
        PainelHoje.gravar(painel, em: defaults)
        #expect(PainelHoje.conteudoDoWidget(de: defaults) == .painel(painel))
        BloqueioSalvo(defaults: defaults).gravar(true)
        // Mesmo com um resumo antigo gravado, o widget só vê "bloqueado".
        #expect(PainelHoje.conteudoDoWidget(de: defaults) == .bloqueado)
        BloqueioSalvo(defaults: defaults).gravar(false)
        #expect(PainelHoje.conteudoDoWidget(de: defaults) == .painel(painel))
    }

    @Test func painelNaoGravaValoresComBloqueioLigado() throws {
        let defaults = try #require(UserDefaults(suiteName: "BloqueioPainel-\(UUID().uuidString)"))
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self, UserModel.self,
                 CartaoOpenFinance.self, FaturaCartao.self, TransacaoCartao.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        let ctx = ModelContext(container)
        let hoje = Date()
        let ciclo = CicloSoftex(userId: "u1", valor_total: 100, gasto_total: 0,
                                periodo: "", diaria: 100, titulo: "Recife, PE")
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: hoje, saldo: 100)
        ctx.insert(dia)
        dia.ciclo = ciclo

        #expect(PainelHojeApp.atualizar(ciclos: [ciclo], userId: "u1", hoje: hoje, defaults: defaults,
                                        calendario: Calendar.current))
        #expect(PainelHoje.ler(de: defaults) != nil)

        PainelHoje.gravarBloqueioAtivo(true, em: defaults)
        PainelHojeApp.atualizar(ciclos: [ciclo], userId: "u1", hoje: hoje, defaults: defaults,
                                calendario: Calendar.current)
        #expect(PainelHoje.ler(de: defaults) == nil)
        #expect(PainelHoje.conteudoDoWidget(de: defaults) == .bloqueado)

        PainelHoje.gravarBloqueioAtivo(false, em: defaults)
        PainelHojeApp.atualizar(ciclos: [ciclo], userId: "u1", hoje: hoje, defaults: defaults,
                                calendario: Calendar.current)
        #expect(PainelHoje.ler(de: defaults)?.cidade == "Recife, PE")
    }

    @Test func atalhoComBloqueioLigadoNaoMostraValorNemViagem() {
        let gravado = ResultadoRegistro.gravado(titulo: "Padaria", valor: 12.34, viagem: "Cuiabá, MT",
                                           dia: DiaCivil(instante: Date(), fuso: .current))
        let semViagem = ResultadoRegistro.guardadoSemViagem(titulo: "Padaria", valor: 12.34)
        let ignorado = ResultadoRegistro.ignoradoCartaoDesligado(cartao: "Nubank")
        for resultado in [gravado, semViagem, ignorado] {
            let texto = RegistrarGastoIntent.resposta(para: resultado, cartao: "Nubank", bloqueado: true)
            #expect(!texto.contains("12"))
            #expect(!texto.contains("Padaria"))
            #expect(!texto.contains("Cuiabá"))
            #expect(!texto.contains("Nubank"))
        }
        #expect(RegistrarGastoIntent.resposta(para: gravado, cartao: nil, bloqueado: true)
                == "Compra registrada no SoftSpend.")
        // Desligado, a resposta continua a de antes.
        let aberto = RegistrarGastoIntent.resposta(para: gravado, cartao: "Nubank", bloqueado: false)
        #expect(aberto.contains("Padaria"))
        #expect(aberto.contains("Cuiabá, MT"))
        #expect(aberto.hasSuffix("(Nubank)"))
    }

    @Test func avisoDeDiariaComBloqueioLigadoSemValorNemCidade() {
        let hoje = DiaCivil(instante: Date(), fuso: .current)
        let oitenta = AvisoDiaria.oitentaPorCento(livre: 36, cicloId: UUID(), data: hoje)
        let passou = AvisoDiaria.passou(valor: 20, cicloId: UUID(), data: hoje)
        let a = oitenta.conteudo(cidade: "Cuiabá", diaria: 180, bloqueado: true)
        #expect(a.titulo == "Você usou 80% da diária de hoje")
        #expect(a.corpo == "Abra o SoftSpend para ver quanto ainda dá para gastar.")
        let p = passou.conteudo(cidade: "Cuiabá", diaria: 180, bloqueado: true)
        #expect(p.titulo == "Você passou da diária de hoje")
        #expect(p.corpo == "Abra o SoftSpend para ver os detalhes.")
        #expect(oitenta.conteudo(cidade: "Cuiabá", diaria: 180).corpo.contains("Cuiabá"))
    }
}
