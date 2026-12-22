import Testing
@testable import SoftSpend

struct AnunciarErroTests {
    func par(_ texto: String?, _ tentativa: Int) -> (texto: String?, tentativa: Int) {
        (texto: texto, tentativa: tentativa)
    }

    @Test func anunciaQuandoSaiDeNilParaUmaFrase() {
        #expect(deveAnunciar(anterior: par(nil, 0), atual: par("E-mail ou senha incorretos", 1)))
    }

    @Test func anunciaQuandoUmaFraseMudaParaOutra() {
        #expect(deveAnunciar(anterior: par("Erro de conexão", 1), atual: par("E-mail ou senha incorretos", 1)))
    }

    @Test func anunciaAMesmaFraseQuandoATentativaMuda() {
        #expect(deveAnunciar(anterior: par("E-mail ou senha incorretos", 1), atual: par("E-mail ou senha incorretos", 2)))
    }

    @Test func naoAnunciaAMesmaFraseNaMesmaTentativa() {
        #expect(!deveAnunciar(anterior: par("E-mail ou senha incorretos", 1), atual: par("E-mail ou senha incorretos", 1)))
    }

    @Test func naoAnunciaQuandoOErroSome() {
        #expect(!deveAnunciar(anterior: par("E-mail ou senha incorretos", 1), atual: par(nil, 1)))
        #expect(!deveAnunciar(anterior: par(nil, 1), atual: par(nil, 2)))
    }

    @Test func naoAnunciaTextoVazio() {
        #expect(!deveAnunciar(anterior: par(nil, 0), atual: par("", 1)))
        #expect(!deveAnunciar(anterior: par("E-mail ou senha incorretos", 1), atual: par("", 2)))
    }
}
