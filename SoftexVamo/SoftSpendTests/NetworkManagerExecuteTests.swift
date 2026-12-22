import Testing
import Foundation
@testable import SoftSpend

/// `URLProtocol` falso: responde na hora com o que o teste enfileirou ou
/// rotou, sem rede, e grava cada pedido — dá para conferir o `Bearer` do
/// reenvio pós-refresh e o `timeoutInterval` do `deleteAccount`.
///
/// O estado fica em `static let` porque é a URL loading system que instancia
/// o protocolo; por isso a suíte roda `.serialized`.
nonisolated final class URLProtocolDeTeste: URLProtocol {

    nonisolated struct Resposta: Sendable {
        let status: Int
        let corpo: Data

        init(_ status: Int, _ corpo: String = "{}") {
            self.status = status
            self.corpo = Data(corpo.utf8)
        }
    }

    /// Caixa com o estado mutável, sempre atrás do `lock` — o `startLoading`
    /// roda na thread da URL loading system, não na do teste.
    nonisolated private final class Estado: @unchecked Sendable {
        let lock = NSLock()
        var pedidos: [URLRequest] = []
        var enfileiradas: [Resposta] = []
        var rota: (@Sendable (URLRequest) -> Resposta)?
    }

    nonisolated private static let estado = Estado()

    nonisolated static var pedidos: [URLRequest] {
        estado.lock.withLock { estado.pedidos }
    }

    nonisolated static func pedidos(para sufixoDeCaminho: String) -> [URLRequest] {
        pedidos.filter { $0.url?.path.hasSuffix(sufixoDeCaminho) == true }
    }

    /// Zera os pedidos gravados e devolve as respostas na ordem, uma por
    /// pedido. Pedido além da fila falha com `badServerResponse`.
    nonisolated static func enfileirar(_ respostas: Resposta...) {
        estado.lock.withLock {
            estado.pedidos = []
            estado.enfileiradas = respostas
            estado.rota = nil
        }
    }

    /// Zera os pedidos gravados e passa a decidir a resposta de cada pedido
    /// pela `rota` (para fluxos em que a ordem das chamadas não é fixa, como
    /// o 401 → refresh → reenvio).
    nonisolated static func rotear(_ rota: @escaping @Sendable (URLRequest) -> Resposta) {
        estado.lock.withLock {
            estado.pedidos = []
            estado.enfileiradas = []
            estado.rota = rota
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
        let encontrada = estado.lock.withLock { () -> (rota: (@Sendable (URLRequest) -> Resposta)?, enfileirada: Resposta?) in
            estado.pedidos.append(pedido)
            var enfileirada: Resposta?
            if estado.rota == nil, !estado.enfileiradas.isEmpty {
                enfileirada = estado.enfileiradas.removeFirst()
            }
            return (estado.rota, enfileirada)
        }
        if let rota = encontrada.rota { return rota(pedido) }
        if let enfileirada = encontrada.enfileirada { return enfileirada }
        throw URLError(.badServerResponse)
    }
}

/// `CofreDeTokens` em memória: os tokens gravados pelo refresh ficam
/// legíveis depois, sem encostar no Keychain de verdade.
nonisolated private final class CofreEmMemoria: CofreDeTokens, @unchecked Sendable {
    private let lock = NSLock()
    private var _accessToken: String?
    private var _refreshToken: String?

    init(accessToken: String? = nil, refreshToken: String? = nil) {
        _accessToken = accessToken
        _refreshToken = refreshToken
    }

    var accessToken: String? { lock.withLock { _accessToken } }
    var refreshToken: String? { lock.withLock { _refreshToken } }

    func lerAccessToken() -> String? { accessToken }
    func lerRefreshToken() -> String? { refreshToken }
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

/// Conta quantas vezes o `aoDeslogar` foi chamado.
nonisolated private final class RegistroDeslogar: @unchecked Sendable {
    private let lock = NSLock()
    private var _chamadas = 0

    var chamadas: Int { lock.withLock { _chamadas } }
    func registrar() { lock.withLock { _chamadas += 1 } }
}

/// Desempacota um `APIError.serverError` para as asserções.
nonisolated private func servidorErro(_ erro: Error) -> (mensagem: String, requestId: String, status: Int)? {
    guard case APIError.serverError(let m, let r, let s) = erro else { return nil }
    return (m, r, s)
}

/// Corpo do pedido como texto. O `URLRequest` que o `URLProtocol` recebe pode
/// trazer o corpo como `httpBodyStream` em vez de `httpBody` — lê os dois.
nonisolated private func corpoDoPedido(_ pedido: URLRequest) -> String {
    if let corpo = pedido.httpBody, let texto = String(data: corpo, encoding: .utf8) {
        return texto
    }
    guard let stream = pedido.httpBodyStream else { return "" }
    stream.open()
    defer { stream.close() }
    var dados = Data()
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let lidos = stream.read(buffer, maxLength: 4096)
        guard lidos > 0 else { break }
        dados.append(buffer, count: lidos)
    }
    return String(data: dados, encoding: .utf8) ?? ""
}

/// Resposta do `POST /auth/refresh` com o par de tokens novos.
nonisolated private let jsonAuthRefresh = #"{"id":"u1","nome":"Teste","username":"u1","email":"u1@x.com","access_token":"token-novo","refresh_token":"refresh-novo","expires_in":3600,"token_type":"bearer"}"#

nonisolated private let jsonAssinatura = #"{"status":"active","tem_acesso":true,"expira_em":null,"produto":null,"app_account_token":"token-teste"}"#

/// `.serialized` porque o `URLProtocolDeTeste` guarda estado estático —
/// duas execuções em paralelo misturariam as respostas enfileiradas.
@Suite(.serialized)
struct NetworkManagerExecuteTests {

    // MARK: - Fábricas

    /// `marca` vai num cabeçalho de toda chamada da sessão: o teste do
    /// `deleteAccount` usa para saber por qual das duas sessões o pedido saiu.
    nonisolated private func sessaoDeTeste(marca: String? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolDeTeste.self]
        if let marca { config.httpAdditionalHeaders = ["X-Sessao-Teste": marca] }
        return URLSession(configuration: config)
    }

    nonisolated private func managerDeTeste(
        cofre: CofreEmMemoria = CofreEmMemoria(accessToken: "token-velho", refreshToken: "refresh-velho"),
        aoDeslogar: @escaping @Sendable () -> Void = {}
    ) -> NetworkManager {
        let sessao = sessaoDeTeste()
        return NetworkManager(
            session: sessao,
            uploadSession: sessao,
            tokens: cofre,
            aoDeslogar: aoDeslogar
        )
    }

    // MARK: - (a) request_id no serverError

    @Test func quatroZeroQuatroComRequestIdDoServidor() async {
        URLProtocolDeTeste.enfileirar(.init(404, #"{"error":"não encontrado","request_id":"abc"}"#))

        await #expect {
            _ = try await managerDeTeste().obterAssinatura()
        } throws: { erro in
            guard let e = servidorErro(erro) else { return false }
            return e.status == 404 && e.requestId == "abc" && e.mensagem == "não encontrado"
        }
    }

    /// O 404 de rota inexistente do FastAPI vem só com `{"detail": "Not
    /// Found"}` — sem `request_id`. É ele que protege o descarte por 404 do
    /// `SyncActor`: `requestId "-"` prova que o corpo não veio da API.
    @Test func quatroZeroQuatroSemRequestIdViraTraco() async {
        URLProtocolDeTeste.enfileirar(.init(404, #"{"detail":"Not Found"}"#))

        await #expect {
            _ = try await managerDeTeste().obterAssinatura()
        } throws: { erro in
            guard let e = servidorErro(erro) else { return false }
            return e.status == 404 && e.requestId == "-" && e.mensagem == "Erro no servidor"
        }
    }

    @Test func erroHtmlViraErroNoServidorComTraco() async {
        URLProtocolDeTeste.enfileirar(.init(502, "<html><body>Bad Gateway</body></html>"))

        await #expect {
            _ = try await managerDeTeste().obterAssinatura()
        } throws: { erro in
            guard let e = servidorErro(erro) else { return false }
            return e.status == 502 && e.requestId == "-" && e.mensagem == "Erro no servidor"
        }
    }

    // MARK: - (b) 422 com campos

    @Test func quatrocentosEVinteEDoisComCamposUsaFraseDoCampoRecusado() async {
        URLProtocolDeTeste.enfileirar(
            .init(422, #"{"error":"Dados de entrada invalidos","request_id":"r1","campos":["valor"]}"#)
        )

        await #expect {
            _ = try await managerDeTeste().obterAssinatura()
        } throws: { erro in
            guard let e = servidorErro(erro) else { return false }
            return e.status == 422
                && e.mensagem == "O servidor não aceitou o valor. Edite ou apague este item."
        }
    }

    // MARK: - (c) 401 → refresh → reenvio

    @Test func refreshRenovaEReenviaComOTokenNovo() async throws {
        URLProtocolDeTeste.rotear { pedido in
            let caminho = pedido.url?.path ?? ""
            if caminho.hasSuffix("/auth/refresh") {
                return .init(200, jsonAuthRefresh)
            }
            if pedido.value(forHTTPHeaderField: "Authorization") == "Bearer token-velho" {
                return .init(401, #"{"error":"expirado","request_id":"r-exp"}"#)
            }
            return .init(200, jsonAssinatura)
        }
        let cofre = CofreEmMemoria(accessToken: "token-velho", refreshToken: "refresh-velho")
        let deslogar = RegistroDeslogar()
        let manager = managerDeTeste(cofre: cofre, aoDeslogar: { deslogar.registrar() })

        let assinatura = try await manager.obterAssinatura()

        #expect(assinatura.temAcesso)

        let pedidosAssinatura = URLProtocolDeTeste.pedidos(para: "/api/assinatura")
        try #require(pedidosAssinatura.count == 2)
        #expect(pedidosAssinatura[0].value(forHTTPHeaderField: "Authorization") == "Bearer token-velho")
        #expect(pedidosAssinatura[1].value(forHTTPHeaderField: "Authorization") == "Bearer token-novo")

        let pedidosRefresh = URLProtocolDeTeste.pedidos(para: "/auth/refresh")
        try #require(pedidosRefresh.count == 1)
        #expect(corpoDoPedido(pedidosRefresh[0]).contains("refresh-velho"))

        // O cofre ficou com o par novo e ninguém deslogou.
        #expect(cofre.accessToken == "token-novo")
        #expect(cofre.refreshToken == "refresh-novo")
        #expect(deslogar.chamadas == 0)
    }

    // MARK: - (d) refresh recusado desloga

    @Test func refreshCom401DeslogaUmaVez() async {
        URLProtocolDeTeste.rotear { _ in
            .init(401, #"{"error":"token inválido","request_id":"r2"}"#)
        }
        let deslogar = RegistroDeslogar()
        let manager = managerDeTeste(aoDeslogar: { deslogar.registrar() })

        await #expect {
            _ = try await manager.obterAssinatura()
        } throws: { erro in
            guard case APIError.authentication = erro else { return false }
            return true
        }
        #expect(deslogar.chamadas == 1)
        #expect(URLProtocolDeTeste.pedidos(para: "/auth/refresh").count == 1)
    }

    // MARK: - (d2) exclusão de conta: recusa do servidor ≠ outra falha

    /// Grava os `userId` que o `aoRenovarSessao` recebeu.
    nonisolated private final class RegistroRenovacao: @unchecked Sendable {
        private let lock = NSLock()
        private var _ids: [String] = []
        var ids: [String] { lock.withLock { _ids } }
        func registrar(_ id: String) { lock.withLock { _ids.append(id) } }
    }

    nonisolated private func managerComAvisosDeExclusao(
        deslogar: RegistroDeslogar, recusar: RegistroDeslogar, renovar: RegistroRenovacao
    ) -> NetworkManager {
        let sessao = sessaoDeTeste()
        return NetworkManager(
            session: sessao,
            uploadSession: sessao,
            tokens: CofreEmMemoria(accessToken: "token-velho", refreshToken: "refresh-velho"),
            aoDeslogar: { deslogar.registrar() },
            aoRecusarSessao: { recusar.registrar() },
            aoRenovarSessao: { id, _ in renovar.registrar(id) }
        )
    }

    /// Servidor recusou o refresh (401): o logout vai pelo `aoRecusarSessao`
    /// — o que confirma uma exclusão de conta pendente —, não pelo comum.
    @Test func refreshRecusadoPeloServidorUsaORecusarSessao() async {
        URLProtocolDeTeste.rotear { _ in
            .init(401, #"{"error":"token inválido","request_id":"r2"}"#)
        }
        let deslogar = RegistroDeslogar(), recusar = RegistroDeslogar()
        let renovar = RegistroRenovacao()
        let manager = managerComAvisosDeExclusao(deslogar: deslogar, recusar: recusar, renovar: renovar)

        await #expect(throws: APIError.self) { _ = try await manager.obterAssinatura() }

        #expect(recusar.chamadas == 1)
        #expect(deslogar.chamadas == 0)
        #expect(renovar.ids.isEmpty)
    }

    /// Refresh que falha sem o servidor recusar o token (aqui, um 400): o
    /// logout é o comum — não prova que a conta sumiu.
    @Test func refreshQueFalhaSemRecusaUsaOLogoutComum() async {
        URLProtocolDeTeste.rotear { pedido in
            if pedido.url?.path.hasSuffix("/auth/refresh") == true {
                return .init(400, #"{"error":"pedido ruim","request_id":"r6"}"#)
            }
            return .init(401, #"{"error":"expirado","request_id":"r7"}"#)
        }
        let deslogar = RegistroDeslogar(), recusar = RegistroDeslogar()
        let renovar = RegistroRenovacao()
        let manager = managerComAvisosDeExclusao(deslogar: deslogar, recusar: recusar, renovar: renovar)

        await #expect(throws: APIError.self) { _ = try await manager.obterAssinatura() }

        #expect(deslogar.chamadas == 1)
        #expect(recusar.chamadas == 0)
    }

    /// Refresh aceito avisa com o `userId` da resposta: a conta existe.
    @Test func refreshAceitoAvisaASessaoRenovada() async throws {
        URLProtocolDeTeste.rotear { pedido in
            if pedido.url?.path.hasSuffix("/auth/refresh") == true {
                return .init(200, jsonAuthRefresh)
            }
            if pedido.value(forHTTPHeaderField: "Authorization") == "Bearer token-velho" {
                return .init(401, #"{"error":"expirado","request_id":"r8"}"#)
            }
            return .init(200, jsonAssinatura)
        }
        let deslogar = RegistroDeslogar(), recusar = RegistroDeslogar()
        let renovar = RegistroRenovacao()
        let manager = managerComAvisosDeExclusao(deslogar: deslogar, recusar: recusar, renovar: renovar)

        _ = try await manager.obterAssinatura()

        #expect(renovar.ids == ["u1"])
        #expect(deslogar.chamadas == 0)
        #expect(recusar.chamadas == 0)
    }

    /// Relógio monotônico de mentira (ms), mexido pela rota do `URLProtocol`.
    nonisolated private final class RelogioCompartilhado: @unchecked Sendable {
        private let lock = NSLock()
        private var _agora: Int64
        init(_ agora: Int64) { _agora = agora }
        var agora: Int64 { lock.withLock { _agora } }
        func definir(_ valor: Int64) { lock.withLock { _agora = valor } }
    }

    nonisolated private final class RegistroInstantes: @unchecked Sendable {
        private let lock = NSLock()
        private var _itens: [(String, Int64)] = []
        var itens: [(String, Int64)] { lock.withLock { _itens } }
        func registrar(_ id: String, _ ms: Int64) { lock.withLock { _itens.append((id, ms)) } }
    }

    /// O aviso leva o instante em que a renovação **começou**, no relógio
    /// injetado: o relógio anda enquanto o `/auth/refresh` está fora, e o
    /// `AuthService` compara o começo com o fim do último DELETE.
    @Test func refreshAceitoAvisaComOInstanteDoComeco() async throws {
        let relogio = RelogioCompartilhado(100)
        URLProtocolDeTeste.rotear { pedido in
            if pedido.url?.path.hasSuffix("/auth/refresh") == true {
                relogio.definir(900)
                return .init(200, jsonAuthRefresh)
            }
            if pedido.value(forHTTPHeaderField: "Authorization") == "Bearer token-velho" {
                return .init(401, #"{"error":"expirado","request_id":"r9"}"#)
            }
            return .init(200, jsonAssinatura)
        }
        let instantes = RegistroInstantes()
        let sessao = sessaoDeTeste()
        let manager = NetworkManager(
            session: sessao,
            uploadSession: sessao,
            tokens: CofreEmMemoria(accessToken: "token-velho", refreshToken: "refresh-velho"),
            aoDeslogar: {},
            aoRecusarSessao: {},
            aoRenovarSessao: { id, ms in instantes.registrar(id, ms) },
            relogio: { relogio.agora }
        )

        _ = try await manager.obterAssinatura()

        #expect(instantes.itens.count == 1)
        #expect(instantes.itens.first?.0 == "u1")
        #expect(instantes.itens.first?.1 == 100)
    }

    /// Refresh recusado não avisa renovação nenhuma.
    @Test func refreshRecusadoNaoAvisaRenovacao() async {
        URLProtocolDeTeste.rotear { _ in
            .init(401, #"{"error":"token inválido","request_id":"r10"}"#)
        }
        let instantes = RegistroInstantes()
        let sessao = sessaoDeTeste()
        let manager = NetworkManager(
            session: sessao,
            uploadSession: sessao,
            tokens: CofreEmMemoria(accessToken: "token-velho", refreshToken: "refresh-velho"),
            aoDeslogar: {},
            aoRecusarSessao: {},
            aoRenovarSessao: { id, ms in instantes.registrar(id, ms) },
            relogio: { 1 }
        )

        await #expect(throws: APIError.self) { _ = try await manager.obterAssinatura() }

        #expect(instantes.itens.isEmpty)
    }

    @Test func soQuatrocentosEUmEQuatrocentosETresSaoRecusaDoRefresh() {
        func erro(_ status: Int) -> Error {
            APIError.serverError(message: "x", requestId: "r", statusCode: status)
        }
        #expect(refreshRecusadoPeloServidor(erro(401)))
        #expect(refreshRecusadoPeloServidor(erro(403)))
        #expect(!refreshRecusadoPeloServidor(erro(400)))
        #expect(!refreshRecusadoPeloServidor(erro(500)))
        #expect(!refreshRecusadoPeloServidor(URLError(.timedOut)))
        #expect(!refreshRecusadoPeloServidor(APIError.authentication))
    }

    // MARK: - (e) reenvio que volta 401 desloga; 500 não

    @Test func reenvioQueVolta401Desloga() async {
        URLProtocolDeTeste.rotear { pedido in
            let caminho = pedido.url?.path ?? ""
            if caminho.hasSuffix("/auth/refresh") {
                return .init(200, jsonAuthRefresh)
            }
            return .init(401, #"{"error":"ainda expirado","request_id":"r3"}"#)
        }
        let deslogar = RegistroDeslogar()
        let manager = managerDeTeste(aoDeslogar: { deslogar.registrar() })

        await #expect {
            _ = try await manager.obterAssinatura()
        } throws: { erro in
            guard case APIError.authentication = erro else { return false }
            return true
        }
        #expect(deslogar.chamadas == 1)
        #expect(URLProtocolDeTeste.pedidos(para: "/api/assinatura").count == 2)
    }

    @Test func reenvioQueVolta500NaoDesloga() async {
        URLProtocolDeTeste.rotear { pedido in
            let caminho = pedido.url?.path ?? ""
            if caminho.hasSuffix("/auth/refresh") {
                return .init(200, jsonAuthRefresh)
            }
            if pedido.value(forHTTPHeaderField: "Authorization") == "Bearer token-velho" {
                return .init(401, #"{"error":"expirado","request_id":"r4"}"#)
            }
            return .init(500, #"{"error":"falha interna","request_id":"r5"}"#)
        }
        let deslogar = RegistroDeslogar()
        let manager = managerDeTeste(aoDeslogar: { deslogar.registrar() })

        await #expect {
            _ = try await manager.obterAssinatura()
        } throws: { erro in
            guard let e = servidorErro(erro) else { return false }
            return e.status == 500
        }
        #expect(deslogar.chamadas == 0)
    }

    // MARK: - (f) 403 de assinatura não renova token

    @Test func assinaturaNecessariaNaoChamaRefresh() async {
        URLProtocolDeTeste.enfileirar(
            .init(403, #"{"error":"subscription_required","request_id":"r9"}"#)
        )
        let deslogar = RegistroDeslogar()
        let manager = managerDeTeste(aoDeslogar: { deslogar.registrar() })

        await #expect {
            _ = try await manager.obterAssinatura()
        } throws: { erro in
            guard case APIError.serverError = erro else { return false }
            return (erro as? APIError)?.assinaturaNecessaria == true
        }
        #expect(URLProtocolDeTeste.pedidos(para: "/auth/refresh").isEmpty)
        #expect(deslogar.chamadas == 0)
    }

    // MARK: - (g) formatos de data

    /// Os três formatos que o servidor manda: com fração, sem fração e UTC
    /// sem o fuso (`yyyy-MM-dd'T'HH:mm:ss`, lido como UTC).
    @Test(arguments: [
        ("2026-11-25T10:30:00.123Z", 123),
        ("2026-11-25T10:30:00Z", 0),
        ("2026-11-25T10:30:00", 0)
    ])
    func datasDecodificam(texto: String, milissegundos: Int) async throws {
        URLProtocolDeTeste.enfileirar(
            .init(200, #"[{"id":1,"client_id":"c1","data":"\#(texto)","saldo":10}]"#)
        )

        let dias = try await managerDeTeste().fetchDias(cicloId: 1)

        // Sem `data_local` (servidor antigo), o dia sai do instante pela regra
        // do servidor: 10:30Z é o próprio dia UTC (`docs/fuso-horario.md`).
        _ = milissegundos
        try #require(dias.count == 1)
        #expect(dias[0].diaCivil == DiaCivil.de("2026-11-25"))
    }

    /// Com `data_local`, ele é o dia, qualquer que seja o instante.
    @Test func dataLocalDaRespostaEhODia() async throws {
        URLProtocolDeTeste.enfileirar(
            .init(200, #"[{"id":1,"client_id":"c1","data":"2026-07-20T22:00:00Z","data_local":"2026-07-21","saldo":10}]"#)
        )

        let dias = try await managerDeTeste().fetchDias(cicloId: 1)

        try #require(dias.count == 1)
        #expect(dias[0].diaCivil == DiaCivil.de("2026-07-21"))
    }

    @Test func dataInvalidaLanca() async {
        URLProtocolDeTeste.enfileirar(
            .init(200, #"[{"id":1,"data":"25/11/2026","saldo":10}]"#)
        )

        await #expect(throws: DecodingError.self) {
            _ = try await managerDeTeste().fetchDias(cicloId: 1)
        }
    }

    // MARK: - (h) deleteAccount vai pela sessão de upload

    /// Apagar a conta pode demorar no servidor: o pedido precisa sair pela
    /// sessão de upload (90 s por espera, 300 s no total), não pela comum de
    /// 8 s — senão o app mostra erro com o servidor ainda apagando e a limpeza
    /// local da conta (exigência da Apple) não roda. Desde o #200 o tempo vem
    /// da sessão, não do pedido.
    @Test func deleteAccountSaiPelaSessaoDeUpload() async throws {
        URLProtocolDeTeste.enfileirar(.init(200))
        let manager = NetworkManager(
            session: sessaoDeTeste(marca: "comum"),
            uploadSession: sessaoDeTeste(marca: "upload"),
            tokens: CofreEmMemoria(accessToken: "token-velho", refreshToken: "refresh-velho"),
            aoDeslogar: {}
        )

        try await manager.deleteAccount()

        let pedidos = URLProtocolDeTeste.pedidos(para: "/auth/conta")
        try #require(pedidos.count == 1)
        #expect(pedidos[0].httpMethod == "DELETE")
        #expect(pedidos[0].value(forHTTPHeaderField: "X-Sessao-Teste") == "upload")
    }
}
