import Testing
import Foundation
@testable import SoftSpend

// A busca da cotação sugerida (`GET /cotacao/{moeda}`): o decimal nunca pode
// virar uma aproximação de `Double`, valor ausente ou não positivo não vira
// multiplicador do gasto, resposta de outra moeda é recusada e só código ISO
// de 3 letras maiúsculas entra no caminho do endereço.
//
// O `URLProtocol` e o cofre são próprios deste arquivo, como em
// `SessaoTrocadaRedeTests.swift`: suítes diferentes rodam em paralelo e não
// podem dividir estado estático.

/// `URLProtocol` falso desta suíte: grava cada pedido e responde na hora com
/// o que o teste enfileirou, sem rede.
nonisolated final class URLProtocolCotacao: URLProtocol {

    nonisolated struct Resposta: Sendable {
        let status: Int
        let corpo: Data

        init(_ status: Int, _ corpo: String = "{}") {
            self.status = status
            self.corpo = Data(corpo.utf8)
        }
    }

    nonisolated private final class Estado: @unchecked Sendable {
        let lock = NSLock()
        var pedidos: [URLRequest] = []
        var enfileiradas: [Resposta] = []
    }

    nonisolated private static let estado = Estado()

    nonisolated static var pedidos: [URLRequest] {
        estado.lock.withLock { estado.pedidos }
    }

    /// Zera os pedidos gravados e devolve as respostas na ordem, uma por
    /// pedido. Pedido além da fila falha com `badServerResponse`.
    nonisolated static func enfileirar(_ respostas: Resposta...) {
        estado.lock.withLock {
            estado.pedidos = []
            estado.enfileiradas = respostas
        }
    }

    /// Zera pedidos e respostas (teste que não deve deixar pedido sair).
    nonisolated static func limpar() {
        estado.lock.withLock {
            estado.pedidos = []
            estado.enfileiradas = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let resposta: Resposta
        do {
            resposta = try Self.responder(request)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }

        guard let http = HTTPURLResponse(
            url: request.url ?? URL(string: "http://localhost")!,
            statusCode: resposta.status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: resposta.corpo)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    nonisolated private static func responder(_ pedido: URLRequest) throws -> Resposta {
        let enfileirada = estado.lock.withLock { () -> Resposta? in
            estado.pedidos.append(pedido)
            guard !estado.enfileiradas.isEmpty else { return nil }
            return estado.enfileiradas.removeFirst()
        }
        guard let enfileirada else { throw URLError(.badServerResponse) }
        return enfileirada
    }
}

/// `CofreDeTokens` em memória, sem encostar no Keychain de verdade.
nonisolated private final class CofreCotacaoEmMemoria: CofreDeTokens, @unchecked Sendable {
    private let lock = NSLock()
    private var _accessToken: String?
    private var _refreshToken: String?

    init(accessToken: String? = nil, refreshToken: String? = nil) {
        _accessToken = accessToken
        _refreshToken = refreshToken
    }

    func lerAccessToken() -> String? { lock.withLock { _accessToken } }
    func lerRefreshToken() -> String? { lock.withLock { _refreshToken } }
    func gravarAccessToken(_ token: String) -> ResultadoGravacaoToken {
        lock.withLock { _accessToken = token }
        return .gravou
    }
    func gravarRefreshToken(_ token: String) -> ResultadoGravacaoToken {
        lock.withLock { _refreshToken = token }
        return .gravou
    }
    func apagarTokens() {
        lock.withLock {
            _accessToken = nil
            _refreshToken = nil
        }
    }
}

nonisolated private func ehURLError(_ erro: Error, _ codigo: URLError.Code) -> Bool {
    (erro as? URLError)?.code == codigo
}

/// `.serialized` porque o `URLProtocolCotacao` guarda estado estático.
@Suite(.serialized)
struct CotacaoAPITests {

    nonisolated private func managerDeTeste() -> NetworkManager {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolCotacao.self]
        let sessao = URLSession(configuration: config)
        return NetworkManager(
            session: sessao,
            uploadSession: sessao,
            tokens: CofreCotacaoEmMemoria(accessToken: "token-teste", refreshToken: "refresh-teste"),
            aoDeslogar: {}
        )
    }

    // MARK: - Decimal e data

    @Test func cotacaoEmTextoOuEmNumeroDaOMesmoDecimalExato() async throws {
        let esperado = Decimal(string: "6.21", locale: Locale(identifier: "en_US_POSIX"))!
        let manager = managerDeTeste()

        URLProtocolCotacao.enfileirar(.init(200, #"{"moeda":"EUR","cotacao":"6.210000"}"#))
        let emTexto = try await manager.cotacao(moeda: "EUR")
        URLProtocolCotacao.enfileirar(.init(200, #"{"moeda":"EUR","cotacao":6.21}"#))
        let emNumero = try await manager.cotacao(moeda: "EUR")

        #expect(emTexto.cotacao == esperado)
        #expect(emNumero.cotacao == esperado)
        #expect(emTexto.cotacao == emNumero.cotacao)
    }

    @Test func dataEDataCotacaoSaoLidas() async throws {
        let manager = managerDeTeste()

        URLProtocolCotacao.enfileirar(.init(200, #"{"moeda":"EUR","cotacao":"6.21","data":"2026-07-04"}"#))
        let comData = try await manager.cotacao(moeda: "EUR")
        URLProtocolCotacao.enfileirar(.init(200, #"{"moeda":"EUR","cotacao":"6.21","data_cotacao":"2026-07-03"}"#))
        let comDataCotacao = try await manager.cotacao(moeda: "EUR")

        #expect(comData.data == "2026-07-04")
        #expect(comDataCotacao.data == "2026-07-03")
    }

    // MARK: - Resposta recusada

    @Test func cotacaoAusenteNulaZeroOuNegativaLanca() async {
        let corpos = [
            #"{"moeda":"EUR","data":"2026-07-04"}"#,
            #"{"moeda":"EUR","cotacao":null}"#,
            #"{"moeda":"EUR","cotacao":"0"}"#,
            #"{"moeda":"EUR","cotacao":0}"#,
            #"{"moeda":"EUR","cotacao":"-6.21"}"#,
            #"{"moeda":"EUR","cotacao":-6.21}"#
        ]
        let manager = managerDeTeste()

        for corpo in corpos {
            URLProtocolCotacao.enfileirar(.init(200, corpo))
            await #expect {
                _ = try await manager.cotacao(moeda: "EUR")
            } throws: { erro in
                ehURLError(erro, .cannotParseResponse)
            }
        }
    }

    /// Defeito ou cache errado no servidor: dólar não pode completar um
    /// pedido de euro — a tela trata o erro como "sem sugestão".
    @Test func moedaDiferenteDaPedidaLanca() async {
        URLProtocolCotacao.enfileirar(.init(200, #"{"moeda":"USD","cotacao":"6.21"}"#))

        await #expect {
            _ = try await managerDeTeste().cotacao(moeda: "EUR")
        } throws: { erro in
            ehURLError(erro, .cannotParseResponse)
        }
    }

    /// A comparação é em maiúsculas: `"eur"` é o euro pedido, não outra moeda.
    @Test func moedaDaRespostaComparadaEmMaiusculas() async throws {
        URLProtocolCotacao.enfileirar(.init(200, #"{"moeda":"eur","cotacao":"6.21"}"#))

        let sugestao = try await managerDeTeste().cotacao(moeda: "EUR")

        #expect(sugestao.moeda == "EUR")
        #expect(sugestao.cotacao == Decimal(string: "6.21", locale: Locale(identifier: "en_US_POSIX")))
    }

    @Test func respostaSemMoedaEAceita() async throws {
        URLProtocolCotacao.enfileirar(.init(200, #"{"cotacao":"6.21","data":"2026-07-04"}"#))

        let sugestao = try await managerDeTeste().cotacao(moeda: "EUR")

        #expect(sugestao.moeda == "EUR")
        #expect(sugestao.cotacao == Decimal(string: "6.21", locale: Locale(identifier: "en_US_POSIX")))
        #expect(sugestao.data == "2026-07-04")
    }

    // MARK: - Endereço

    @Test func codigoDeMoedaInvalidoLancaSemPedidoARede() async {
        URLProtocolCotacao.limpar()
        let manager = managerDeTeste()

        for moeda in ["EU", "eur", "../"] {
            await #expect {
                _ = try await manager.cotacao(moeda: moeda)
            } throws: { erro in
                ehURLError(erro, .badURL)
            }
        }

        #expect(URLProtocolCotacao.pedidos.isEmpty)
    }

    @Test func pedidoVaiSoAoGetCotacaoDaMoeda() async throws {
        URLProtocolCotacao.enfileirar(
            .init(200, #"{"moeda":"EUR","cotacao":"6.21","data":"2026-07-04","fonte":"PTAX","extra":1}"#)
        )

        let sugestao = try await managerDeTeste().cotacao(moeda: "EUR")

        let pedidos = URLProtocolCotacao.pedidos
        try #require(pedidos.count == 1)
        #expect(pedidos[0].httpMethod == "GET")
        #expect(pedidos[0].url?.path == "/cotacao/EUR")
        #expect(pedidos[0].url?.query == nil)
        #expect(pedidos[0].value(forHTTPHeaderField: "Authorization") == "Bearer token-teste")
        #expect(sugestao.moeda == "EUR")
        #expect(sugestao.data == "2026-07-04")
    }
}
