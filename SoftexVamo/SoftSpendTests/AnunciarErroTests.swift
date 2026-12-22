import Testing
@testable import SoftSpend

struct AnunciarErroTests {
    @Test func anunciaQuandoSaiDeNilParaUmaFrase() {
        #expect(deveAnunciar(anterior: nil, atual: "E-mail ou senha incorretos"))
    }

    @Test func anunciaQuandoUmaFraseMudaParaOutra() {
        #expect(deveAnunciar(anterior: "Erro de conexão", atual: "E-mail ou senha incorretos"))
    }

    @Test func naoAnunciaAMesmaFraseDeNovo() {
        #expect(!deveAnunciar(anterior: "E-mail ou senha incorretos", atual: "E-mail ou senha incorretos"))
    }

    @Test func naoAnunciaQuandoOErroSome() {
        #expect(!deveAnunciar(anterior: "E-mail ou senha incorretos", atual: nil))
        #expect(!deveAnunciar(anterior: nil, atual: nil))
    }

    @Test func naoAnunciaTextoVazio() {
        #expect(!deveAnunciar(anterior: nil, atual: ""))
        #expect(!deveAnunciar(anterior: "E-mail ou senha incorretos", atual: ""))
    }
}
