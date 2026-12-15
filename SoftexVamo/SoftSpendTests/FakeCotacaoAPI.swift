import Foundation
@testable import SoftSpend

/// `GET /cotacao/{moeda}` em memória, para os testes do `RascunhoGasto`.
///
/// - `responder(_:cotacao:)` define a sugestão de uma moeda; moeda sem
///   resposta configurada falha (como o 404 de moeda sem cotação).
/// - `falhar(_:)` faz a moeda falhar (sem internet, 503 do Banco Central).
/// - `segurar()` devolve um `Portao`: a próxima busca fica parada até
///   `liberar()` — dá para digitar a cotação "durante" a busca.
///
/// Mesmo desenho do `FakeSyncAPI`: `nonisolated`, estado atrás de um lock
/// nunca segurado durante `await`.
nonisolated final class FakeCotacaoAPI: CotacaoAPI, @unchecked Sendable {
    static let semInternet = URLError(.notConnectedToInternet)

    private let lock = NSLock()
    private var respostas: [String: Result<CotacaoSugerida, any Error>] = [:]
    private var _chamadas: [String] = []
    private var portao: Portao?

    /// Moedas pedidas, na ordem.
    var chamadas: [String] { lock.withLock { _chamadas } }

    func responder(_ moeda: String, cotacao: Decimal, data: String? = "2026-12-11") {
        lock.withLock {
            respostas[moeda] = .success(CotacaoSugerida(moeda: moeda, cotacao: cotacao, data: data))
        }
    }

    func falhar(_ moeda: String, erro: any Error = FakeCotacaoAPI.semInternet) {
        lock.withLock { respostas[moeda] = .failure(erro) }
    }

    func segurar() -> Portao {
        let novo = Portao()
        lock.withLock { portao = novo }
        return novo
    }

    func cotacao(moeda: String) async throws -> CotacaoSugerida {
        let parado = lock.withLock { () -> Portao? in
            _chamadas.append(moeda)
            return portao
        }
        if let parado { await parado.esperar() }
        let resposta = lock.withLock { respostas[moeda] }
        switch resposta {
        case .success(let sugestao)?:
            return sugestao
        case .failure(let erro)?:
            throw erro
        case nil:
            throw APIError.serverError(message: "cotacao_indisponivel", requestId: "req-teste", statusCode: 404)
        }
    }
}
