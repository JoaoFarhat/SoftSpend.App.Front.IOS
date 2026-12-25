import Testing
import Foundation
@testable import SoftSpend

/// Sem internet o app segue funcionando: o erro de conexão não vira alerta e
/// a faixa da `MainView` avisa "Sem internet".
struct ErroDeConexaoTests {

    @Test func semRedeCaiNoTipoCertoDiretoEMNSError() {
        let codigos: [URLError.Code] = [
            .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
            .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
            .callIsActive,
        ]
        for codigo in codigos {
            #expect(ErroDeConexao.tipo(URLError(codigo)) == .semRede)
            #expect(ErroDeConexao.tipo(NSError(domain: NSURLErrorDomain, code: codigo.rawValue)) == .semRede)
        }
    }

    @Test func servidorNaoRespondeuCaiNoTipoCertoDiretoEMNSError() {
        let codigos: [URLError.Code] = [.timedOut, .networkConnectionLost, .secureConnectionFailed]
        for codigo in codigos {
            #expect(ErroDeConexao.tipo(URLError(codigo)) == .servidorNaoRespondeu)
            #expect(ErroDeConexao.tipo(NSError(domain: NSURLErrorDomain, code: codigo.rawValue)) == .servidorNaoRespondeu)
        }
    }

    @Test func ehReconheceTodosOsTiposComoAntes() {
        let codigos: [URLError.Code] = [
            .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
            .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
            .callIsActive, .timedOut, .networkConnectionLost, .secureConnectionFailed,
        ]
        for codigo in codigos {
            #expect(ErroDeConexao.eh(URLError(codigo)))
            #expect(ErroDeConexao.eh(NSError(domain: NSURLErrorDomain, code: codigo.rawValue)))
        }
    }

    @Test func errosDoServidorNaoSaoConexao() {
        let apiError = APIError.serverError(message: "x", requestId: "r", statusCode: 500)
        #expect(!ErroDeConexao.eh(apiError))
        #expect(ErroDeConexao.tipo(apiError) == nil)
        #expect(!ErroDeConexao.eh(APIError.unknown))
        for codigo in [URLError.Code.badURL, .cancelled, .cannotParseResponse] {
            #expect(!ErroDeConexao.eh(URLError(codigo)))
            #expect(ErroDeConexao.tipo(URLError(codigo)) == nil)
            #expect(!ErroDeConexao.eh(NSError(domain: NSURLErrorDomain, code: codigo.rawValue)))
        }
        #expect(!ErroDeConexao.eh(NSError(domain: NSCocoaErrorDomain, code: URLError.Code.timedOut.rawValue)))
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
