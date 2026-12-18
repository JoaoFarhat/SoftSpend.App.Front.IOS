import Testing
import Foundation
@testable import SoftSpend

/// Sem internet o app segue funcionando: o erro de conexão não vira alerta e
/// a faixa da `MainView` avisa "Sem internet".
struct ErroDeConexaoTests {

    @Test func errosDeRedeSaoConexao() {
        #expect(ErroDeConexao.eh(URLError(.notConnectedToInternet)))
        #expect(ErroDeConexao.eh(URLError(.timedOut)))
        #expect(ErroDeConexao.eh(URLError(.networkConnectionLost)))
        #expect(ErroDeConexao.eh(URLError(.cannotConnectToHost)))
        // Como chega do URLSession em alguns caminhos: NSError do domínio.
        #expect(ErroDeConexao.eh(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)))
    }

    @Test func errosDoServidorNaoSaoConexao() {
        #expect(!ErroDeConexao.eh(APIError.serverError(message: "x", requestId: "r", statusCode: 500)))
        #expect(!ErroDeConexao.eh(APIError.unknown))
        #expect(!ErroDeConexao.eh(URLError(.badURL)))
        #expect(!ErroDeConexao.eh(URLError(.cancelled)))
    }

    @Test func faixaSemInternet() {
        #expect(textoAvisoDeEnvio(semInternet: true, pendentes: 0) == "Sem internet")
        #expect(textoAvisoDeEnvio(semInternet: true, pendentes: 1) == "Sem internet · 1 alteração salva no iPhone")
        #expect(textoAvisoDeEnvio(semInternet: true, pendentes: 9) == "Sem internet · 9 alterações salvas no iPhone")
    }

    @Test func faixaComInternet() {
        #expect(textoAvisoDeEnvio(semInternet: false, pendentes: 0) == nil)
        #expect(textoAvisoDeEnvio(semInternet: false, pendentes: 2) == "2 alterações aguardando envio")
    }

    @MainActor
    @Test func alertaDeAcaoSemInternetFicaEmPortugues() {
        let manager = ErrorManager()
        manager.show(error: URLError(.notConnectedToInternet))
        #expect(manager.isPresented)
        #expect(manager.title == "Sem internet")
        #expect(manager.message == ErroDeConexao.mensagem)
    }
}
