import Testing
import Foundation
import Security
@testable import SoftSpend

// A renovação do login não grava tokens depois de a pessoa sair, e uma
// leitura do par no meio da gravação não vira `.sessaoTrocada` falso
// (AGENTS.md, "Troca de conta no meio do envio"; mesma tarefa no Android).
//
// - A conferência da sessão e a gravação do par renovado são uma região só
//   sob a trava do par (`gravarParRenovado(_:seSessaoFor:)`).
// - `encerrarTokens()` (toda saída de sessão do `AuthService`) lê o refresh,
//   descarta o pendente e apaga o cofre sob a mesma trava.
// - Par descartado porque a sessão acabou: o refresh dele é revogado.
// - O 401 lê access e refresh juntos sob a trava.
//
// `URLProtocol` e cofre próprios deste arquivo (estado estático: a suíte é
// `.serialized`), como em `SessaoTrocadaRedeTests`. O "Sair" no meio entra
// pela costura `antesDeGravarParRenovado` do `NetworkManager`, que roda entre
// a chegada da resposta do `/auth/refresh` e a gravação.

// MARK: - Apoio

/// `URLProtocol` falso desta suíte: grava cada pedido e responde pela `rota`.
nonisolated final class URLProtocolLogoutNaRenovacao: URLProtocol {

    nonisolated private final class Estado: @unchecked Sendable {
        let lock = NSLock()
        var pedidos: [URLRequest] = []
        var rota: (@Sendable (URLRequest) -> (Int, String))?
    }

    nonisolated private static let estado = Estado()

    nonisolated static func pedidos(para sufixoDeCaminho: String) -> [URLRequest] {
        estado.lock.withLock { estado.pedidos }
            .filter { $0.url?.path.hasSuffix(sufixoDeCaminho) == true }
    }

    nonisolated static func rotear(_ rota: @escaping @Sendable (URLRequest) -> (Int, String)) {
        estado.lock.withLock {
            estado.pedidos = []
            estado.rota = rota
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let rota = Self.estado.lock.withLock { () -> (@Sendable (URLRequest) -> (Int, String))? in
            Self.estado.pedidos.append(request)
            return Self.estado.rota
        }
        guard let rota, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, corpo) = rota(request)
        guard let http = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(corpo.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Cofre em memória com gravação recusável e um gancho chamado DEPOIS de
/// ler o access token e ANTES de devolvê-lo, fora da trava do cofre — o
/// gancho pode dormir para outra tarefa gravar "no meio da leitura".
nonisolated private final class CofreDaRenovacao: CofreDeTokens, @unchecked Sendable {
    private let lock = NSLock()
    private var _access: String?
    private var _refresh: String?
    private var _gravacoes: [String] = []
    private var _recusarGravacao: OSStatus?
    private var _aoLerAccess: (@Sendable () -> Void)?

    init(access: String?, refresh: String?) {
        _access = access
        _refresh = refresh
    }

    var access: String? { lock.withLock { _access } }
    var refresh: String? { lock.withLock { _refresh } }
    /// "refresh:<token>" e "access:<token>", na ordem em que foram gravados.
    var gravacoes: [String] { lock.withLock { _gravacoes } }

    var recusarGravacao: OSStatus? {
        get { lock.withLock { _recusarGravacao } }
        set { lock.withLock { _recusarGravacao = newValue } }
    }

    var aoLerAccess: (@Sendable () -> Void)? {
        get { lock.withLock { _aoLerAccess } }
        set { lock.withLock { _aoLerAccess = newValue } }
    }

    /// Outra renovação ou outra conta mexeu no cofre (fora do registro).
    func trocar(access: String?, refresh: String?) {
        lock.withLock {
            _access = access
            _refresh = refresh
        }
    }

    func buscarAccessToken() -> ResultadoLeituraToken {
        let (lido, gancho) = lock.withLock { (ResultadoLeituraToken(_access), _aoLerAccess) }
        gancho?()
        return lido
    }

    func buscarRefreshToken() -> ResultadoLeituraToken {
        lock.withLock { ResultadoLeituraToken(_refresh) }
    }

    func lerAccessToken() -> String? { buscarAccessToken().token }
    func lerRefreshToken() -> String? { buscarRefreshToken().token }

    func gravarAccessToken(_ token: String) -> ResultadoGravacaoToken {
        lock.withLock {
            if let recusa = _recusarGravacao { return .recusou(recusa) }
            _access = token
            _gravacoes.append("access:\(token)")
            return .gravou
        }
    }

    func gravarRefreshToken(_ token: String) -> ResultadoGravacaoToken {
        lock.withLock {
            if let recusa = _recusarGravacao { return .recusou(recusa) }
            _refresh = token
            _gravacoes.append("refresh:\(token)")
            return .gravou
        }
    }

    func apagarTokens() {
        lock.withLock {
            _access = nil
            _refresh = nil
        }
    }
}

/// Caixa com trava para dividir um valor entre tarefas.
nonisolated private final class Caixa<Valor>: @unchecked Sendable {
    private let lock = NSLock()
    private var _valor: Valor

    init(_ valor: Valor) { _valor = valor }

    var valor: Valor {
        get { lock.withLock { _valor } }
        set { lock.withLock { _valor = newValue } }
    }

    /// Troca o valor e devolve o anterior, numa operação só.
    func trocar(por novo: Valor) -> Valor {
        lock.withLock {
            let anterior = _valor
            _valor = novo
            return anterior
        }
    }
}

/// Refresh tokens que o `NetworkManager` mandou revogar.
nonisolated private final class Revogacoes: @unchecked Sendable {
    private let lock = NSLock()
    private var _tokens: [String] = []
    var tokens: [String] { lock.withLock { _tokens } }
    func registrar(_ token: String) { lock.withLock { _tokens.append(token) } }
}

nonisolated private final class Deslogadas: @unchecked Sendable {
    private let lock = NSLock()
    private var _vezes = 0
    var vezes: Int { lock.withLock { _vezes } }
    func registrar() { lock.withLock { _vezes += 1 } }
}

/// JWT falso com o `sub` pedido (assinatura lixo: o app não a confere).
nonisolated private func jwtDeTeste(sub: String, n: Int) -> String {
    func base64url(_ texto: String) -> String {
        Data(texto.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    let cabecalho = base64url(#"{"alg":"HS256","typ":"JWT"}"#)
    let payload = base64url(#"{"sub":"\#(sub)","n":\#(n),"exp":4102444800}"#)
    return "\(cabecalho).\(payload).assinatura-falsa"
}

nonisolated private let accessA1 = jwtDeTeste(sub: "A", n: 1)
nonisolated private let accessA2 = jwtDeTeste(sub: "A", n: 2)
nonisolated private let accessA3 = jwtDeTeste(sub: "A", n: 3)

/// Resposta do `/auth/refresh` com o par novo (A2, refresh-R2).
nonisolated private let jsonRenovadoR2 = #"{"id":"A","nome":"A","username":"a","email":"a@x.com","access_token":"\#(accessA2)","refresh_token":"refresh-R2","expires_in":3600,"token_type":"bearer"}"#

nonisolated private let jsonAssinatura = #"{"status":"active","tem_acesso":true,"expira_em":null,"produto":null,"app_account_token":"token-teste"}"#

/// Rota padrão: o access A1 venceu (401), o `/auth/refresh` devolve o par
/// R2/A2, o `/auth/logout` responde 200 e qualquer outro token passa.
nonisolated private func rotearRenovacaoDeA1() {
    URLProtocolLogoutNaRenovacao.rotear { pedido in
        let caminho = pedido.url?.path ?? ""
        if caminho.hasSuffix("/auth/refresh") { return (200, jsonRenovadoR2) }
        if caminho.hasSuffix("/auth/logout") { return (200, "{}") }
        if pedido.value(forHTTPHeaderField: "Authorization") == "Bearer \(accessA1)" {
            return (401, #"{"error":"expirado","request_id":"r-exp"}"#)
        }
        return (200, jsonAssinatura)
    }
}

/// O corpo de um pedido gravado pelo `URLProtocol` (a `URLSession` costuma
/// entregá-lo como `httpBodyStream`).
nonisolated func corpoDoPedidoGravado(_ pedido: URLRequest) -> String {
    if let dados = pedido.httpBody { return String(decoding: dados, as: UTF8.self) }
    guard let stream = pedido.httpBodyStream else { return "" }
    stream.open()
    defer { stream.close() }
    var dados = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let lidos = stream.read(&buffer, maxLength: buffer.count)
        if lidos <= 0 { break }
        dados.append(buffer, count: lidos)
    }
    return String(decoding: dados, as: UTF8.self)
}

/// Espera (até ~3 s) a condição valer. Devolve se valeu.
@discardableResult
nonisolated func esperarCondicao(_ condicao: @Sendable () -> Bool) async -> Bool {
    for _ in 0..<300 {
        if condicao() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condicao()
}

nonisolated private func ehSessaoTrocada(_ erro: Error) -> Bool {
    guard case APIError.sessaoTrocada = erro else { return false }
    return true
}

// MARK: - Testes

@Suite(.serialized)
struct LogoutDuranteRenovacaoTests {

    /// `revogacoes == nil` usa a revogação do app (`POST /auth/logout`).
    nonisolated private func rede(
        cofre: CofreDaRenovacao,
        deslogadas: Deslogadas = Deslogadas(),
        revogacoes: Revogacoes? = nil,
        antesDeGravar: @escaping @Sendable () async -> Void = {}
    ) -> NetworkManager {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolLogoutNaRenovacao.self]
        let sessao = URLSession(configuration: config)
        var revogar: (@Sendable (String) -> Void)? = nil
        if let revogacoes {
            revogar = { revogacoes.registrar($0) }
        }
        return NetworkManager(
            session: sessao,
            uploadSession: sessao,
            tokens: cofre,
            aoDeslogar: { deslogadas.registrar() },
            aoDeslogarPorLoginIlegivel: { deslogadas.registrar() },
            revogarRefreshDescartado: revogar,
            antesDeGravarParRenovado: antesDeGravar
        )
    }

    // MARK: Sair entre a resposta e a gravação

    /// Caso do bug: a resposta do `/auth/refresh` (R2/A2) chega, a pessoa
    /// toca em "Sair" (o `encerrarTokens`, em outra tarefa) e só então a
    /// renovação tenta gravar. Nada é gravado, o pendente fica vazio e o R2
    /// é revogado no servidor pelo mesmo `POST /auth/logout` do logout.
    @Test func sairAntesDaGravacaoNaoGravaERevogaOR2() async throws {
        rotearRenovacaoDeA1()
        let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
        let deslogadas = Deslogadas()
        let caixaDaRede = Caixa<NetworkManager?>(nil)
        let refreshDaSaida = Caixa<String?>(nil)
        let jaSaiu = Caixa(false)
        let nm = rede(cofre: cofre, deslogadas: deslogadas, antesDeGravar: {
            guard !jaSaiu.trocar(por: true), let manager = caixaDaRede.valor else { return }
            let lido = await Task.detached { manager.encerrarTokens() }.value
            refreshDaSaida.valor = lido
        })
        caixaDaRede.valor = nm

        await #expect {
            _ = try await nm.obterAssinatura()
        } throws: { ehSessaoTrocada($0) }

        // A saída leu (e o logout revogaria) o R1, o que estava no cofre.
        #expect(refreshDaSaida.valor == "refresh-R1")
        // Nada da renovação ficou no aparelho.
        #expect(cofre.access == nil)
        #expect(cofre.refresh == nil)
        #expect(cofre.gravacoes.isEmpty)
        #expect(nm.parDeTokensPendente == nil)
        // A retentativa do pendente (primeiro plano, próximo pedido) não
        // traz nada de volta.
        nm.tentarGravarParPendente()
        #expect(cofre.refresh == nil)
        #expect(cofre.gravacoes.isEmpty)
        // O pedido não sai de novo e ninguém é deslogado por causa dele.
        #expect(URLProtocolLogoutNaRenovacao.pedidos(para: "/api/assinatura").count == 1)
        #expect(deslogadas.vezes == 0)

        // O R2 é revogado em segundo plano.
        let chegou = await esperarCondicao {
            !URLProtocolLogoutNaRenovacao.pedidos(para: "/auth/logout").isEmpty
        }
        try #require(chegou)
        let revogacoes = URLProtocolLogoutNaRenovacao.pedidos(para: "/auth/logout")
        #expect(revogacoes.count == 1)
        #expect(revogacoes.first.map(corpoDoPedidoGravado)?.contains("refresh-R2") == true)
        #expect(revogacoes.first.map(corpoDoPedidoGravado)?.contains("refresh-R1") == false)
    }

    /// O mesmo com o Keychain recusando a gravação: o par não vira pendente
    /// depois da saída.
    @Test func sairAntesDaGravacaoRecusadaNaoDeixaPendente() async {
        rotearRenovacaoDeA1()
        let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
        cofre.recusarGravacao = errSecInteractionNotAllowed
        let revogacoes = Revogacoes()
        let caixaDaRede = Caixa<NetworkManager?>(nil)
        let jaSaiu = Caixa(false)
        let nm = rede(cofre: cofre, revogacoes: revogacoes, antesDeGravar: {
            guard !jaSaiu.trocar(por: true), let manager = caixaDaRede.valor else { return }
            _ = await Task.detached { manager.encerrarTokens() }.value
        })
        caixaDaRede.valor = nm

        await #expect {
            _ = try await nm.obterAssinatura()
        } throws: { ehSessaoTrocada($0) }

        #expect(nm.parDeTokensPendente == nil)
        #expect(cofre.access == nil)
        #expect(cofre.refresh == nil)
        #expect(revogacoes.tokens == ["refresh-R2"])
        // O Keychain volta a gravar: a retentativa não tem o que gravar.
        cofre.recusarGravacao = nil
        nm.tentarGravarParPendente()
        #expect(cofre.gravacoes.isEmpty)
    }

    /// Par já pendente (o Keychain recusou a gravação) e a pessoa sai: a
    /// saída devolve o refresh NOVO (do pendente) para o logout revogar,
    /// descarta o pendente e apaga o cofre — e uma retentativa correndo junto
    /// nunca regrava o par depois da saída.
    @Test func sairComParPendenteNaoDeixaNadaParaRegravar() async throws {
        rotearRenovacaoDeA1()
        let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
        cofre.recusarGravacao = errSecInteractionNotAllowed
        let revogacoes = Revogacoes()
        let nm = rede(cofre: cofre, revogacoes: revogacoes)

        _ = try await nm.obterAssinatura()
        try #require(nm.parDeTokensPendente == ParDeTokensPendente(
            refreshToken: "refresh-R2", accessToken: accessA2
        ))

        // O Keychain volta a gravar e a retentativa corre junto com a saída.
        cofre.recusarGravacao = nil
        let retentativa = Task.detached { nm.tentarGravarParPendente() }
        let saida = Task.detached { nm.encerrarTokens() }
        _ = await retentativa.value
        let lido = await saida.value

        // Pendente primeiro (ou o R2 já gravado): nunca o R1, já trocado.
        #expect(lido == "refresh-R2")
        #expect(nm.parDeTokensPendente == nil)
        #expect(cofre.access == nil)
        #expect(cofre.refresh == nil)
        nm.tentarGravarParPendente()
        #expect(cofre.refresh == nil)
        // Nenhuma revogação pelo caminho da renovação: quem revoga é o logout.
        #expect(revogacoes.tokens.isEmpty)
    }

    /// A saída corre de verdade junto com a gravação (sem esperar): qualquer
    /// que seja a ordem, o aparelho termina sem tokens e o R2 é revogado —
    /// pela renovação (saída antes) ou pelo logout, que recebe o R2 do
    /// `encerrarTokens` (saída depois).
    @Test func sairCorrendoJuntoComAGravacaoSempreTerminaSemTokens() async {
        for _ in 0..<20 {
            rotearRenovacaoDeA1()
            let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
            let revogacoes = Revogacoes()
            let caixaDaRede = Caixa<NetworkManager?>(nil)
            let saida = Caixa<Task<String?, Never>?>(nil)
            let nm = rede(cofre: cofre, revogacoes: revogacoes, antesDeGravar: {
                guard saida.valor == nil, let manager = caixaDaRede.valor else { return }
                saida.valor = Task.detached { manager.encerrarTokens() }
            })
            caixaDaRede.valor = nm

            _ = try? await nm.obterAssinatura()
            let lido = await saida.valor?.value

            #expect(cofre.access == nil)
            #expect(cofre.refresh == nil)
            #expect(nm.parDeTokensPendente == nil)
            let r2Revogado = revogacoes.tokens.contains("refresh-R2") || lido == "refresh-R2"
            #expect(r2Revogado)
        }
    }

    // MARK: Outra renovação da mesma conta

    /// Entre a resposta e a gravação, outra renovação da MESMA conta já
    /// gravou outro par (ou foi uma réplica dentro da janela do servidor, na
    /// mesma sessão): o par desta é descartado, mas não revogado — revogar
    /// derrubaria a sessão em uso.
    @Test func outraRenovacaoDaMesmaContaNaoRevoga() async {
        rotearRenovacaoDeA1()
        let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
        let revogacoes = Revogacoes()
        let jaTrocou = Caixa(false)
        let nm = rede(cofre: cofre, revogacoes: revogacoes, antesDeGravar: {
            guard !jaTrocou.trocar(por: true) else { return }
            cofre.trocar(access: accessA3, refresh: "refresh-R3")
        })

        _ = try? await nm.obterAssinatura()

        #expect(revogacoes.tokens.isEmpty)
        #expect(cofre.access == accessA3)
        #expect(cofre.refresh == "refresh-R3")
        #expect(cofre.gravacoes.isEmpty)
    }

    // MARK: Leitura do par no 401

    /// Dois pedidos levam 401 com A1. O 1º renova; a resposta (R2/A2) chega
    /// e a gravação acontece enquanto o 2º lê o access no seu 401 (o gancho
    /// do cofre dorme no meio da leitura). Sem a trava, o 2º lia A1 com R2,
    /// renovava de novo com o R2 (ou caía num `.sessaoTrocada` falso). Com
    /// ela, lê A1/R1 e aproveita a renovação do 1º: os dois terminam com o
    /// reenvio em A2 e o `/auth/refresh` sai uma vez só.
    @Test func doisQuatrocentosEUmComGravacaoNoMeioDaLeituraReenviamOSegundo() async throws {
        rotearRenovacaoDeA1()
        let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
        let revogacoes = Revogacoes()
        let primeiroNaCostura = Caixa(false)
        let segundoLendo = Caixa(false)
        let leiturasDepois = Caixa(0)

        cofre.aoLerAccess = {
            guard primeiroNaCostura.valor, !segundoLendo.valor else { return }
            leiturasDepois.valor += 1
            // 1ª leitura: o `makeRequest` do 2º pedido. 2ª: o 401 dele.
            guard leiturasDepois.valor == 2 else { return }
            segundoLendo.valor = true
            // A renovação do 1º segue enquanto esta leitura "não terminou".
            Thread.sleep(forTimeInterval: 0.3)
        }
        let nm = rede(cofre: cofre, revogacoes: revogacoes, antesDeGravar: {
            guard !primeiroNaCostura.trocar(por: true) else { return }
            await esperarCondicao { segundoLendo.valor }
        })

        let primeiro = Task { try await nm.obterAssinatura() }
        let primeiroParou = await esperarCondicao { primeiroNaCostura.valor }
        try #require(primeiroParou)
        let segundo = Task { try await nm.obterAssinatura() }

        let r1 = try await primeiro.value
        let r2 = try await segundo.value
        #expect(r1.temAcesso)
        #expect(r2.temAcesso)

        #expect(segundoLendo.valor)
        #expect(URLProtocolLogoutNaRenovacao.pedidos(para: "/auth/refresh").count == 1)
        let pedidos = URLProtocolLogoutNaRenovacao.pedidos(para: "/api/assinatura")
        try #require(pedidos.count == 4)
        let comA2 = pedidos.filter {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(accessA2)"
        }
        #expect(comA2.count == 2)
        #expect(cofre.gravacoes == ["refresh:refresh-R2", "access:\(accessA2)"])
        #expect(revogacoes.tokens.isEmpty)
    }

    // MARK: Renovação normal

    @Test func renovacaoNormalGravaComoAntes() async throws {
        rotearRenovacaoDeA1()
        let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
        let revogacoes = Revogacoes()
        let deslogadas = Deslogadas()
        let nm = rede(cofre: cofre, deslogadas: deslogadas, revogacoes: revogacoes)

        let assinatura = try await nm.obterAssinatura()

        #expect(assinatura.temAcesso)
        #expect(cofre.gravacoes == ["refresh:refresh-R2", "access:\(accessA2)"])
        #expect(nm.parDeTokensPendente == nil)
        #expect(revogacoes.tokens.isEmpty)
        #expect(deslogadas.vezes == 0)
        let pedidos = URLProtocolLogoutNaRenovacao.pedidos(para: "/api/assinatura")
        try #require(pedidos.count == 2)
        #expect(pedidos[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(accessA2)")
    }

    // MARK: AuthService

    /// Toda saída de sessão do `AuthService` passa pelo `encerrarTokens` do
    /// manager: o cofre esvazia e o refresh lido vai para a revogação.
    @MainActor
    @Test func logoutDoAuthServiceEncerraOsTokensDoManager() {
        let cofre = CofreDaRenovacao(access: accessA1, refresh: "refresh-R1")
        let nm = rede(cofre: cofre, revogacoes: Revogacoes())
        let auth = AuthService.deTeste()
        var revogadas: [String] = []
        auth.encerrarTokens = { nm.encerrarTokens() }
        auth.revogarSessaoNoServidor = { revogadas.append($0) }
        auth.apagarResumoDoWidget = {}
        auth.desligarBloqueio = {}
        auth.encerrarSync = {}

        auth.logout()

        #expect(revogadas == ["refresh-R1"])
        #expect(cofre.access == nil)
        #expect(cofre.refresh == nil)
        #expect(nm.parDeTokensPendente == nil)
    }
}
