import Testing
import Foundation
import CoreData
@testable import SoftSpend

struct ErrorManagerTests {

    @Test func requestIdVisivelEscondeAusenteVazioETracinho() {
        #expect(ErrorManager.requestIdVisivel(nil) == nil)
        #expect(ErrorManager.requestIdVisivel("") == nil)
        #expect(ErrorManager.requestIdVisivel("-") == nil)
        #expect(ErrorManager.requestIdVisivel("abc123") == "abc123")
    }

    @Test func errosDeSistemaViramErroInesperado() {
        #expect(ErrorManager.texto(de: NSError(domain: NSCocoaErrorDomain, code: 134060)) == "Erro inesperado")
        #expect(ErrorManager.texto(de: NSError(domain: NSSQLiteErrorDomain, code: 11)) == "Erro inesperado")
    }

    @Test func identificacaoTemTipoDominioECodigoSemTextoDoSistema() {
        let erro = NSError(domain: NSCocoaErrorDomain, code: 134060, userInfo: [
            NSLocalizedDescriptionKey: "texto com título de viagem ou gasto"
        ])
        let identificacao = ErrorManager.identificacaoParaLog(de: erro)
        #expect(identificacao.contains("NSError"))
        #expect(identificacao.contains(NSCocoaErrorDomain))
        #expect(identificacao.contains("134060"))
        #expect(!identificacao.contains("título de viagem"))
    }

    @Test func apiErrorMantemAFraseDele() {
        let erro = APIError.serverError(message: "Gasto não encontrado", requestId: "abc123", statusCode: 404)
        #expect(ErrorManager.texto(de: erro) == "Gasto não encontrado")
    }

    @Test func erroSemEspacoMantemAFraseDele() {
        #expect(ErrorManager.texto(de: ErroSemEspaco()) ==
            "Sem espaço no iPhone e sem internet: o gasto se perderia ao fechar o app. Libere espaço ou conecte à internet.")
    }

    @Test func errosDoAppComFrasePropriaMantemAFrase() {
        #expect(ErrorManager.texto(de: ErroGrupoComGasto()) ==
            "Só sai do grupo quem não está em nenhum gasto da viagem.")
        #expect(ErrorManager.texto(de: ErroDivisaoNaoFecha()) ==
            "As partes da divisão precisam somar o valor do gasto.")
        #expect(ErrorManager.texto(de: CotacaoFaltando()) == "Informe a cotação para salvar.")
    }

    @MainActor
    @Test func alertaDeErroDeSistemaMostraErroInesperado() {
        let manager = ErrorManager()
        manager.show(error: NSError(domain: NSCocoaErrorDomain, code: 134060))
        #expect(manager.message == "Erro inesperado")
        #expect(manager.requestId == nil)
    }

    @MainActor
    @Test func erroDeConexaoMostraTituloSemInternet() {
        let manager = ErrorManager()
        manager.show(error: URLError(.notConnectedToInternet))
        #expect(manager.title == "Sem internet")
        #expect(manager.message == ErroDeConexao.mensagem)
    }

    @MainActor
    @Test func alertaNaoMostraTracinhoComoId() {
        let manager = ErrorManager()
        manager.show(message: "Falha", requestId: "-")
        #expect(manager.requestId == nil)

        manager.show(error: APIError.serverError(message: "Gasto não encontrado", requestId: "-", statusCode: 404))
        #expect(manager.requestId == nil)

        manager.show(error: APIError.serverError(message: "Gasto não encontrado", requestId: "abc123", statusCode: 404))
        #expect(manager.requestId == "abc123")
    }
}
