import Testing
@testable import SoftSpend

/// A tabela de `docs/bloqueio-do-app.md` (a mesma do Android), um teste por
/// linha — o nome começa com o código da linha. O relógio é só o número
/// passado nos eventos (milissegundos), como o relógio falso do Android.
@Suite
struct EstadoDoBloqueioTests {
    private let pode = { true }
    private let naoPode = { false }

    private func t(_ estado: EstadoDoBloqueio, _ evento: EventoDoBloqueio,
                   podeTrancar: () -> Bool = { true }) -> EstadoDoBloqueio {
        MaquinaDoBloqueio.transicao(estado, evento, podeTrancar: podeTrancar)
    }

    private func pedindo(_ id: Int64, _ origem: OrigemDoPedido,
                         _ parada: ParadaNoPedido? = nil) -> EstadoDoBloqueio {
        .pedindo(id: id, origem: origem, parada: parada)
    }

    /// Sem `id`, o pedido 1. Não dá para ser valor padrão do primeiro parâmetro:
    /// sem rótulo, o Swift casaria `.livre` com o `id`.
    private func pedindo(_ origem: OrigemDoPedido, _ parada: ParadaNoPedido? = nil) -> EstadoDoBloqueio {
        pedindo(1, origem, parada)
    }

    // MARK: Comecou

    @Test func c1_partidaAFrioComSessaoTranca() {
        #expect(t(.inicial, .comecou(agora: 0), podeTrancar: pode) == .trancado(pedirSozinho: true))
    }

    @Test func c2_partidaAFrioSemPoderTrancarFicaLivre() {
        #expect(t(.inicial, .comecou(agora: 0), podeTrancar: naoPode) == .livre)
    }

    @Test func c3_voltaDepoisDe31sTranca() {
        #expect(t(.contando(paradoEm: 1_000), .comecou(agora: 32_000)) == .trancado(pedirSozinho: true))
    }

    @Test func c4_voltaAte30sNaoTranca() {
        #expect(t(.contando(paradoEm: 1_000), .comecou(agora: 30_000)) == .livre)
        // 30 s cravados também não.
        #expect(t(.contando(paradoEm: 1_000), .comecou(agora: 31_000)) == .livre)
    }

    @Test func c5_passouDoPrazoSemPoderTrancarFicaLivre() {
        #expect(t(.contando(paradoEm: 1_000), .comecou(agora: 60_000), podeTrancar: naoPode) == .livre)
    }

    @Test func c6_livreContinuaLivre() {
        #expect(t(.livre, .comecou(agora: 99_000)) == .livre)
    }

    @Test func c7_trancadoContinuaTrancado() {
        #expect(t(.trancado(pedirSozinho: false), .comecou(agora: 0)) == .trancado(pedirSozinho: false))
        #expect(t(.trancado(pedirSozinho: true), .comecou(agora: 0)) == .trancado(pedirSozinho: true))
    }

    @Test func c8_pedindoSemParadaNaoMuda() {
        let e = pedindo(.trancado)
        #expect(t(e, .comecou(agora: 0)) == e)
    }

    @Test func c9_pedindoComParadaMarcaQueVoltou() {
        let e = pedindo(.livre, ParadaNoPedido(desde: 5, voltou: false))
        #expect(t(e, .comecou(agora: 50_000)) == pedindo(.livre, ParadaNoPedido(desde: 5, voltou: true)))
    }

    // MARK: Parou

    @Test func p1_livreComecaAContar() {
        #expect(t(.livre, .parou(agora: 7)) == .contando(paradoEm: 7))
    }

    @Test func p2_contandoValeAPrimeiraSaida() {
        #expect(t(.contando(paradoEm: 7), .parou(agora: 9)) == .contando(paradoEm: 7))
    }

    @Test func p3_trancadoContinua() {
        #expect(t(.trancado(pedirSozinho: true), .parou(agora: 9)) == .trancado(pedirSozinho: true))
    }

    @Test func p4_pedindoSemParadaGuardaASaida() {
        #expect(t(pedindo(.livre), .parou(agora: 9)) == pedindo(.livre, ParadaNoPedido(desde: 9, voltou: false)))
    }

    @Test func p5_pedindoComParadaSemVoltaValeAPrimeira() {
        let e = pedindo(.livre, ParadaNoPedido(desde: 3, voltou: false))
        #expect(t(e, .parou(agora: 9)) == e)
    }

    @Test func p6_pedindoComParadaQueVoltouGuardaANova() {
        let e = pedindo(.livre, ParadaNoPedido(desde: 3, voltou: true))
        #expect(t(e, .parou(agora: 9)) == pedindo(.livre, ParadaNoPedido(desde: 9, voltou: false)))
    }

    // MARK: PedidoComecou

    @Test func q1_livreAbrePedidoDeOrigemLivre() {
        #expect(t(.livre, .pedidoComecou(id: 4, peloToque: false, podeDescartarOAtual: false))
                == pedindo(4, .livre))
    }

    @Test func q2_contandoAbrePedidoGuardandoOTempoFora() {
        #expect(t(.contando(paradoEm: 2), .pedidoComecou(id: 4, peloToque: false, podeDescartarOAtual: false))
                == pedindo(4, .livre, ParadaNoPedido(desde: 2, voltou: false)))
    }

    @Test func q3_trancadoAbrePedidoDeOrigemTrancado() {
        #expect(t(.trancado(pedirSozinho: true), .pedidoComecou(id: 4, peloToque: false, podeDescartarOAtual: false))
                == pedindo(4, .trancado))
    }

    @Test func q4_toqueDescartaPedidoDeOutraEntradaQueNaoAbriu() {
        let parada = ParadaNoPedido(desde: 1, voltou: true)
        #expect(t(pedindo(1, .trancado, parada), .pedidoComecou(id: 2, peloToque: true, podeDescartarOAtual: true))
                == pedindo(2, .trancado, parada))
    }

    @Test func q5_qualquerOutroPedidoNaoPassaPorCima() {
        let e = pedindo(1, .trancado)
        #expect(t(e, .pedidoComecou(id: 2, peloToque: true, podeDescartarOAtual: false)) == e)
        #expect(t(e, .pedidoComecou(id: 2, peloToque: false, podeDescartarOAtual: true)) == e)
        #expect(t(e, .pedidoComecou(id: 2, peloToque: false, podeDescartarOAtual: false)) == e)
    }

    // MARK: PedidoTerminou

    @Test func t1_respostaDePedidoQueNaoEOVigenteEIgnorada() {
        #expect(t(pedindo(2, .trancado), .pedidoTerminou(id: 1, fim: .desbloqueou, agora: 0)) == pedindo(2, .trancado))
        #expect(t(.livre, .pedidoTerminou(id: 1, fim: .cancelou, agora: 0)) == .livre)
        #expect(t(.trancado(pedirSozinho: false), .pedidoTerminou(id: 1, fim: .desbloqueou, agora: 0))
                == .trancado(pedirSozinho: false))
    }

    @Test func t2_desbloqueouLibertaEApagaASaidaDoMeio() {
        let e = pedindo(1, .trancado, ParadaNoPedido(desde: 0, voltou: true))
        #expect(t(e, .pedidoTerminou(id: 1, fim: .desbloqueou, agora: 99_000)) == .livre)
    }

    @Test func t3_semTravaLiberta() {
        #expect(t(pedindo(1, .trancado), .pedidoTerminou(id: 1, fim: .semTrava, agora: 0)) == .livre)
    }

    @Test func t4_naoDesbloqueouComOrigemTrancadoEsperaOToque() {
        for fim in [FimDoPedido.cancelou, .naoAbriu, .falhou, .interrompido] {
            #expect(t(pedindo(1, .trancado), .pedidoTerminou(id: 1, fim: fim, agora: 0))
                    == .trancado(pedirSozinho: false))
        }
    }

    @Test func t5_naoDesbloqueouDeLivreSemSaidaFicaLivre() {
        #expect(t(pedindo(1, .livre), .pedidoTerminou(id: 1, fim: .cancelou, agora: 0)) == .livre)
    }

    @Test func t6_naoDesbloqueouDeLivreComSaidaSemVoltaContinuaContando() {
        let e = pedindo(1, .livre, ParadaNoPedido(desde: 5, voltou: false))
        #expect(t(e, .pedidoTerminou(id: 1, fim: .cancelou, agora: 90_000)) == .contando(paradoEm: 5))
    }

    @Test func t7_naoDesbloqueouDeLivreComVoltaDepoisDoPrazoTranca() {
        let e = pedindo(1, .livre, ParadaNoPedido(desde: 1_000, voltou: true))
        #expect(t(e, .pedidoTerminou(id: 1, fim: .cancelou, agora: 32_000)) == .trancado(pedirSozinho: true))
    }

    @Test func t8_naoDesbloqueouDeLivreComVoltaNoPrazoOuSemPoderFicaLivre() {
        let e = pedindo(1, .livre, ParadaNoPedido(desde: 1_000, voltou: true))
        #expect(t(e, .pedidoTerminou(id: 1, fim: .cancelou, agora: 31_000)) == .livre)
        #expect(t(e, .pedidoTerminou(id: 1, fim: .falhou, agora: 90_000), podeTrancar: naoPode) == .livre)
    }

    // MARK: Desligou

    @Test func d1_trancadoDesligadoLiberta() {
        #expect(t(.trancado(pedirSozinho: true), .desligou) == .livre)
    }

    @Test func d2_pedindoDeTrancadoPassaAOrigemLivre() {
        let parada = ParadaNoPedido(desde: 1, voltou: false)
        #expect(t(pedindo(3, .trancado, parada), .desligou) == pedindo(3, .livre, parada))
    }

    @Test func d3_livreEContandoNaoMudam() {
        #expect(t(.livre, .desligou) == .livre)
        #expect(t(.contando(paradoEm: 4), .desligou) == .contando(paradoEm: 4))
    }

    // MARK: Fora da tabela

    @Test func cortinaFechadaSoTrancadoOuPedindoDeTrancado() {
        #expect(EstadoDoBloqueio.trancado(pedirSozinho: false).estaTrancado)
        #expect(pedindo(.trancado).estaTrancado)
        #expect(!pedindo(.livre).estaTrancado)
        #expect(!EstadoDoBloqueio.livre.estaTrancado)
        #expect(!EstadoDoBloqueio.inicial.estaTrancado)
    }
}
