//
//  NetworkManager.swift
//  SoftexVamo
//
//  Created by Gabriel fontes on 26/03/26.
//

import Foundation
import Combine
import os
import UIKit

/// Esperas entre as tentativas de `/auth/refresh` quando a falha é transitória:
/// 1 s antes da 2ª tentativa e 3 s antes da 3ª (3 tentativas no total).
/// Tudo cabe com folga na janela de 60 s em que o servidor aceita a réplica
/// do mesmo refresh token (ver `docs/refresh-token-janela-tolerancia.md`).
nonisolated let esperasRefreshTransitorio: [Duration] = [.seconds(1), .seconds(3)]

/// Falha que vale repetir o refresh: rede (timeout, sem conexão) ou 5xx.
/// 401/403 e qualquer outro erro significam que o token não vale mais.
/// `URLError(.cancelled)` não repete: quem cancelou não quer nova tentativa.
nonisolated func ehFalhaTransitoriaDeRefresh(_ error: Error) -> Bool {
    if let urlError = error as? URLError {
        return urlError.code != .cancelled
    }
    if case APIError.serverError(_, _, let statusCode) = error {
        return statusCode >= 500
    }
    return false
}

/// Falha do refresh que derruba a sessão. O `429` não desloga: o limitador
/// do `/auth/refresh` recusa antes de a rota trocar o token, então o mesmo
/// refresh token continua valendo e pode ser reenviado depois sem virar
/// reuso — quem chamou recebe o próprio 429 (o `SyncActor` o trata como
/// limite por minuto). Cancelamento (`CancellationError`, `URLError(.cancelled)`)
/// também não desloga: a pessoa cancelou a operação, o login não ficou
/// inválido. Qualquer outro erro desloga como antes.
nonisolated func deveDeslogarAposFalhaDeRefresh(_ error: Error) -> Bool {
    if error is CancellationError { return false }
    // A conta do aparelho mudou durante a renovação: a falha é da sessão
    // antiga, não da que está logada agora.
    if case APIError.sessaoTrocada = error { return false }
    // Refresh token ilegível agora (iPhone trancado): ele continua no
    // Keychain e volta quando a tela abrir.
    if case APIError.chaveIndisponivel = error { return false }
    // Login ilegível de vez: o logout local vem do `makeRequest`/dos ramos
    // de leitura, uma vez só — não de cada pedido em voo (§2.2).
    if case APIError.loginIlegivel = error { return false }
    if let urlError = error as? URLError, urlError.code == .cancelled { return false }
    if case APIError.serverError(_, _, let statusCode) = error {
        return statusCode != 429
    }
    return true
}

/// O servidor respondeu e recusou o refresh token (401/403) — diferente de
/// rede ou 5xx esgotando as tentativas, que também deslogam mas não dizem
/// nada sobre a conta. Só esta recusa confirma uma exclusão de conta que
/// ficou sem resposta (docs/exclusao-de-conta.md).
nonisolated func refreshRecusadoPeloServidor(_ error: Error) -> Bool {
    guard case APIError.serverError(_, _, let statusCode) = error else { return false }
    return statusCode == 401 || statusCode == 403
}

/// Executa `operacao` e, se falhar de forma transitória, repete após cada
/// espera de `esperas` (no máximo `esperas.count` repetições). Erro não
/// transitório ou o erro da última tentativa é propagado.
///
/// A operação deve reenviar sempre o MESMO refresh token: guardar o token
/// para tentar mais tarde não é seguro, porque depois de 60 s a réplica vira
/// reuso e o servidor derruba todas as sessões do usuário.
nonisolated func repetindoSeTransitorio<T: Sendable>(
    esperas: [Duration],
    ehTransitorio: @Sendable (Error) -> Bool = ehFalhaTransitoriaDeRefresh,
    dormir: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    operacao: @Sendable () async throws -> T
) async throws -> T {
    var esperasRestantes = esperas[...]
    while true {
        do {
            return try await operacao()
        } catch {
            guard ehTransitorio(error), let espera = esperasRestantes.popFirst() else {
                throw error
            }
            try await dormir(espera)
        }
    }
}

/// Renova o token e reenvia o pedido com o token novo — o reenvio fica FORA
/// do `catch` do refresh: falha dele (timeout, sem rede, 404, 422, 500,
/// cancelamento) sobe intacta sem deslogar, porque o login renovado
/// continua válido.
///
/// Falha do refresh, sim, pode derrubar a sessão: o refresh token não vale
/// mais (401/403) ou a rede/servidor falhou nas 3 tentativas do refresher.
/// Não adianta chamar `/auth/logout`, e o token antigo não é guardado:
/// passados 60 s, reenviá-lo seria reuso. `deveDeslogarAposFalhaDeRefresh`
/// guarda as exceções (429 do limitador, cancelamento): o erro sobe intacto
/// para quem chamou, sem logout e sem apagar os tokens.
nonisolated func renovandoEReenviando<T: Sendable>(
    renovar: @Sendable () async throws -> String,
    reenviar: @Sendable (String) async throws -> T,
    deslogar: @Sendable () -> Void
) async throws -> T {
    let token: String
    do {
        token = try await renovar()
    } catch {
        guard deveDeslogarAposFalhaDeRefresh(error) else {
            throw error
        }
        deslogar()
        throw APIError.authentication
    }
    return try await reenviar(token)
}

/// Onde o `NetworkManager` lê e grava os tokens da sessão. Existe para o
/// `execute` poder ser testado sem mexer no Keychain: em produção a
/// implementação é o `CofreDeTokensKeychain` (delega para o
/// `KeychainManager`); nos testes, um cofre em memória.
///
/// `lerAccessToken`/`lerRefreshToken` devolvem `nil` tanto sem token quanto
/// com o Keychain trancado. `buscarAccessToken`/`buscarRefreshToken` separam
/// os dois (`ResultadoLeituraToken`, o mesmo contrato do `ArmazemDeChave`):
/// com `.indisponivel` (iPhone trancado — os tokens são
/// `WhenUnlockedThisDeviceOnly`) o pedido não sai e ninguém é deslogado.
nonisolated protocol CofreDeTokens: Sendable {
    func lerAccessToken() -> String?
    func lerRefreshToken() -> String?
    func buscarAccessToken() -> ResultadoLeituraToken
    func buscarRefreshToken() -> ResultadoLeituraToken
    /// `.gravou` ou `.recusou(OSStatus)` (§1 de docs/keychain-login.md): na
    /// renovação a recusa manda o par novo para a memória.
    func gravarAccessToken(_ token: String) -> ResultadoGravacaoToken
    func gravarRefreshToken(_ token: String) -> ResultadoGravacaoToken
    func apagarTokens()
}

/// Cofre que só sabe `String?` nunca está trancado: `nil` é `.naoExiste`.
nonisolated extension CofreDeTokens {
    func buscarAccessToken() -> ResultadoLeituraToken { ResultadoLeituraToken(lerAccessToken()) }
    func buscarRefreshToken() -> ResultadoLeituraToken { ResultadoLeituraToken(lerRefreshToken()) }
}

/// `CofreDeTokens` padrão do app: cada chamada delega para o
/// `KeychainManager`, que continua lendo/gravando no mesmo lugar de antes.
nonisolated struct CofreDeTokensKeychain: CofreDeTokens {
    /// `false` quando o iPhone está claramente destrancado (app ativo e dados
    /// protegidos disponíveis): aí um `.indisponivel` da leitura vira
    /// `.ilegivel`, porque a espera do desbloqueio não ajudaria (§2.1 de
    /// docs/keychain-login.md). Padrão: dados protegidos indisponíveis OU
    /// app fora do primeiro plano.
    private let iPhoneProvavelmenteTrancado: @Sendable () -> Bool

    init(
        iPhoneProvavelmenteTrancado: @escaping @Sendable () -> Bool = CofreDeTokensKeychain.trancadoPorPadrao
    ) {
        self.iPhoneProvavelmenteTrancado = iPhoneProvavelmenteTrancado
    }

    /// `applicationState` só pode ser lido na thread principal: fora dela a
    /// resposta segue "provavelmente trancado", que é o caminho conservador
    /// (o pedido espera o desbloqueio em vez de declarar o login ilegível).
    /// Não é `private` porque é o valor padrão do `init`.
    static func trancadoPorPadrao() -> Bool {
        guard Thread.isMainThread else { return true }
        return MainActor.assumeIsolated {
            !UIApplication.shared.isProtectedDataAvailable
                || UIApplication.shared.applicationState != .active
        }
    }

    func lerAccessToken() -> String? { KeychainManager.getAccessToken() }
    func lerRefreshToken() -> String? { KeychainManager.getRefreshToken() }
    func buscarAccessToken() -> ResultadoLeituraToken {
        ajustarLeituraAoEstadoDoIPhone(
            KeychainManager.lerAccessToken(),
            iPhoneProvavelmenteTrancado: iPhoneProvavelmenteTrancado()
        )
    }
    func buscarRefreshToken() -> ResultadoLeituraToken {
        ajustarLeituraAoEstadoDoIPhone(
            KeychainManager.lerRefreshToken(),
            iPhoneProvavelmenteTrancado: iPhoneProvavelmenteTrancado()
        )
    }
    func gravarAccessToken(_ token: String) -> ResultadoGravacaoToken {
        KeychainManager.saveAccessToken(token)
    }
    func gravarRefreshToken(_ token: String) -> ResultadoGravacaoToken {
        KeychainManager.saveRefreshToken(token)
    }
    func apagarTokens() { KeychainManager.deleteAllTokens() }
}

/// O `sub` (id do usuário) do payload de um JWT. Lê só o meio do token
/// (base64url) e **não confere a assinatura**: serve apenas para o app saber
/// se dois tokens são da mesma conta, nunca para autorizar nada. Token
/// ilegível ou sem `sub` devolve `nil`.
nonisolated func subDoJWT(_ token: String) -> String? {
    let partes = token.split(separator: ".", omittingEmptySubsequences: false)
    guard partes.count == 3 else { return nil }
    var base64 = partes[1]
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let resto = base64.count % 4
    if resto == 1 { return nil }
    if resto > 0 {
        base64 += String(repeating: "=", count: 4 - resto)
    }
    guard let dados = Data(base64Encoded: base64),
          let objeto = (try? JSONSerialization.jsonObject(with: dados)) as? [String: Any],
          let sub = objeto["sub"] as? String,
          !sub.isEmpty else {
        return nil
    }
    return sub
}

/// O que fazer com um `401` de um pedido que podia renovar o token.
nonisolated enum DecisaoApos401: Equatable, Sendable {
    /// O cofre ainda tem o token enviado: renovar e reenviar, como sempre.
    case renovar
    /// Outra renovação da MESMA conta já trocou o token: reenviar uma vez
    /// com o token atual, sem renovar de novo.
    case reenviarCom(String)
    /// A conta mudou (outro `sub`, token ilegível ou ninguém logado): o
    /// pedido não sai de novo com o login de outra conta.
    case sessaoTrocada
}

/// Compara o token que foi no pedido (`tokenEnviado`, sem o "Bearer ") com o
/// que está no cofre agora (`tokenAtual`). Sem isso, um pedido de A que
/// volta 401 depois de A sair e B entrar renovava o login de B e era
/// reenviado com ele — o `POST /ciclos` de A criava a viagem na conta de B.
nonisolated func decidirApos401(tokenEnviado: String?, tokenAtual: String?) -> DecisaoApos401 {
    if tokenEnviado == tokenAtual { return .renovar }
    guard let tokenEnviado, let tokenAtual,
          let subEnviado = subDoJWT(tokenEnviado),
          let subAtual = subDoJWT(tokenAtual),
          subEnviado == subAtual else {
        return .sessaoTrocada
    }
    return .reenviarCom(tokenAtual)
}

/// O token de um cabeçalho `Authorization: Bearer <token>`.
nonisolated func tokenDoCabecalho(_ valor: String?) -> String? {
    guard let valor, valor.hasPrefix("Bearer ") else { return nil }
    return String(valor.dropFirst("Bearer ".count))
}

/// O cofre ainda tem `refreshToken`? `busca` já vem lida (pendente primeiro,
/// §1.1). Trancado (`.indisponivel`) lança `.chaveIndisponivel`; ilegível de
/// vez (`.ilegivel`) lança `.loginIlegivel` — lança, não grava, não desloga
/// (o próximo pedido cai no ramo do `.ilegivel`, §2.2); outro token, ou
/// nenhum, lança `.sessaoTrocada`.
nonisolated private func conferirMesmaSessao(_ busca: ResultadoLeituraToken, refreshToken: String) throws {
    switch busca {
    case .indisponivel:
        throw APIError.chaveIndisponivel
    case .ilegivel:
        throw APIError.loginIlegivel
    case .achou(let atual) where atual == refreshToken:
        return
    case .achou, .naoExiste:
        throw APIError.sessaoTrocada
    }
}

/// Par de tokens renovado que o Keychain recusou gravar (§1.1 de
/// docs/keychain-login.md). O servidor já trocou o refresh: se o par novo
/// se perder, o refresh antigo do Keychain morreu no servidor e a sessão
/// acaba junto. Enquanto está pendente ele é "o cofre" para leitura e para
/// a comparação de sessão, e só se perde no logout, na troca de conta e no
/// `deleteAccount`. Só memória: nunca vai para disco, log ou `UserDefaults`.
nonisolated struct ParDeTokensPendente: Equatable, Sendable {
    let refreshToken: String
    let accessToken: String
}

private actor TokenRefresher {
    /// A renovação em voo e o refresh token que ela enviou.
    private var emVoo: (refreshToken: String, task: Task<AuthResponse, Error>)?

    /// A última renovação que deu certo: o refresh token enviado e a
    /// resposta. Um pedido que leu o par logo antes dessa renovação gravar
    /// (com o refresh já trocado) e chega aqui depois de ela sair de
    /// `emVoo` recebe a mesma resposta — senão renovaria de novo com um
    /// refresh trocado e cairia num `.sessaoTrocada` falso, na mesma conta.
    /// Só vale enquanto o cofre ainda tem o refresh dessa resposta (depois
    /// de um logout ou de outra renovação, não serve mais).
    private var ultima: (refreshEnviado: String, resposta: AuthResponse)?

    /// `manager` é o `NetworkManager` dono do refresher — injetado na chamada
    /// (e não no `init`) porque o refresher é criado junto com o manager,
    /// quando ainda não existe `self` para passar. Antes o refresh ia sempre
    /// pelo `NetworkManager.shared`, o que impedia testar o fluxo.
    ///
    /// `refreshToken` é o refresh token da sessão do pedido que levou o 401,
    /// lido pelo `execute` junto com a comparação do access token (antes o
    /// refresher lia o cofre por conta própria, depois de um salto de actor,
    /// e podia renovar a conta que entrou nesse meio-tempo).
    func refresh(atravesDe manager: NetworkManager, refreshToken: String?) async throws -> AuthResponse {
        guard let refreshToken else {
            throw APIError.authentication
        }

        // Antes de uma nova renovação vale tentar gravar o par pendente de
        // novo (§1.1, regra 4 — junto com o começo de cada pedido e a volta
        // para o primeiro plano).
        manager.tentarGravarParPendente()

        if let emVoo {
            // A renovação em voo é de outra sessão: o resultado dela não
            // serve para este pedido.
            guard emVoo.refreshToken == refreshToken else {
                throw APIError.sessaoTrocada
            }
            return try await emVoo.task.value
        }

        if let ultima, ultima.refreshEnviado == refreshToken,
           manager.buscarRefreshToken() == .achou(ultima.resposta.refreshToken) {
            return ultima.resposta
        }

        // Todas as tentativas reenviam este mesmo token.
        let task = Task {
            let response: AuthResponse
            // Relógio monotônico, o mesmo do `AuthService`: o instante é
            // comparado com o fim do último DELETE /auth/conta.
            let inicio = manager.agoraMonotonicoMs()
            do {
                response = try await repetindoSeTransitorio(esperas: esperasRefreshTransitorio) {
                    try await manager.refreshAccessToken(refreshToken: refreshToken)
                }
            } catch {
                // A conta mudou enquanto a renovação estava fora: a falha
                // é da sessão antiga e não pode deslogar a nova. Cofre
                // trancado nesse meio-tempo: `.chaveIndisponivel`, sem logout.
                try conferirMesmaSessao(manager.buscarRefreshToken(), refreshToken: refreshToken)
                throw error
            }
            // Costura de teste (no app, não faz nada): o ponto entre a
            // chegada da resposta e a gravação, onde um "Sair" pode cair.
            await manager.antesDeGravarParRenovado()
            // Só grava se o cofre ainda é da sessão que renovou: senão os
            // tokens de A iriam por cima dos de B (ou de volta depois do
            // logout de A). Trancado agora, também não daria para gravar.
            // A conferência e a gravação são uma região só sob a trava do
            // par: o `encerrarTokens` do logout não cabe entre as duas.
            try manager.gravarParRenovado(
                ParDeTokensPendente(
                    refreshToken: response.refreshToken,
                    accessToken: response.accessToken
                ),
                seSessaoFor: refreshToken
            )
            // O servidor aceitou o refresh token: a conta existe
            // (docs/exclusao-de-conta.md — os refresh tokens saem junto com
            // a conta, então esta é a prova que um 2xx comum não dá).
            manager.avisarSessaoRenovada(userId: response.id, iniciadoEmMs: inicio)
            return response
        }

        emVoo = (refreshToken, task)

        do {
            let response = try await task.value
            emVoo = nil
            ultima = (refreshToken, response)
            return response
        } catch {
            emVoo = nil
            throw error
        }
    }
}

/// Só o `401` (sessão vencida) renova o token e, se não der, desloga. Qualquer
/// outro status, inclusive o `403 subscription_required` da assinatura
/// (`docs/assinatura.md` §3.1), volta como `APIError.serverError` sem mexer
/// na sessão.
nonisolated func deveRenovarToken(statusCode: Int, logout401: Bool) -> Bool {
    statusCode == 401 && logout401
}

final class NetworkManager: Sendable {

    /// O app de verdade liga também os avisos da exclusão de conta
    /// (docs/exclusao-de-conta.md); os managers de teste ficam sem eles.
    nonisolated static let shared = NetworkManager(
        aoRecusarSessao: {
            Task { @MainActor in AuthService.shared.logoutPorSessaoRecusada() }
        },
        aoRenovarSessao: { userId, iniciadoEmMs in
            Task { @MainActor in AuthService.shared.sessaoRenovada(userId: userId, iniciadoEmMs: iniciadoEmMs) }
        }
    )
    nonisolated private let logger = Logger(subsystem: "br.com.softspend", category: "NetworkManager")
    private nonisolated let refresher: TokenRefresher
    private nonisolated let session: URLSession

    /// Sessão dedicada a uploads de imagem (OCR/comprovantes) e a chamadas
    /// que podem demorar no servidor (o `DELETE /auth/conta`, por exemplo).
    /// O timeout é maior para não abortar envios de notas fiscais.
    private nonisolated let uploadSession: URLSession

    /// Onde os tokens da sessão são lidos e gravados (Keychain no app,
    /// cofre em memória nos testes).
    private nonisolated let tokens: any CofreDeTokens

    /// O que rodar quando a sessão morre de vez — no app, o logout sem
    /// revogar no servidor; nos testes, uma closure que só conta a chamada.
    private nonisolated let aoDeslogar: @Sendable () -> Void

    /// O que rodar quando a LEITURA do login morre de vez (`.ilegivel`): no
    /// app, o logout local que também deixa a mensagem na tela de entrada
    /// (§2.2 de docs/keychain-login.md); nos testes, conta a chamada como o
    /// `aoDeslogar`.
    private nonisolated let aoDeslogarPorLoginIlegivel: @Sendable () -> Void

    /// O logout quando o servidor **recusou** o refresh token
    /// (`refreshRecusadoPeloServidor`): no app, o logout que confirma uma
    /// exclusão de conta pendente. Sem valor no `init`, é o `aoDeslogar`.
    private nonisolated let aoRecusarSessao: @Sendable () -> Void

    /// Refresh aceito pelo servidor, com o `userId` da resposta e o instante
    /// (`relogio`, ms) em que a renovação começou: no app, prova que a conta
    /// existe e tira uma exclusão que ficou sem resposta. Sem valor no
    /// `init`, não faz nada.
    private nonisolated let aoRenovarSessao: @Sendable (String, Int64) -> Void

    /// Relógio monotônico em ms (`RelogioMonotonico.agoraMs` no app, o
    /// mesmo do `AuthService`); injetado nos testes.
    private nonisolated let relogio: @Sendable () -> Int64

    /// Par renovado que o Keychain recusou gravar, esperando nova tentativa
    /// (§1.1 de docs/keychain-login.md). Com pendente, as leituras o
    /// devolvem e o Keychain nem é consultado — lá dentro o refresh já
    /// trocado ia sabotar a sessão.
    private nonisolated let parPendente = OSAllocatedUnfairLock<ParDeTokensPendente?>(initialState: nil)

    /// Serializa tudo o que lê ou mexe no PAR de tokens de uma vez: a
    /// conferência + gravação do par renovado (`gravarParRenovado`), a
    /// retentativa do pendente (`tentarGravarParPendente`), a saída da conta
    /// (`encerrarTokens`) e a leitura do par no 401 (`lerParDaSessao`). Sem
    /// ela, uma retentativa que leu o pendente velho podia gravá-lo depois
    /// do par novo, uma renovação conferida antes do "Sair" gravava o par
    /// depois dele, e o 401 podia ler o access velho com o refresh novo.
    /// `NSLock` e não a trava do `parPendente`: fica segura durante a
    /// chamada ao Keychain. Não é recursiva: nada sob ela chama outra função
    /// que a pegue.
    private nonisolated let gravacaoDoPar = NSLock()

    /// Revoga no servidor o refresh de um par renovado que foi descartado
    /// porque a sessão acabou no meio. `nil` (o app): `POST /auth/logout`
    /// em segundo plano, o mesmo caminho da revogação do logout.
    private nonisolated let revogarRefreshDescartado: (@Sendable (String) -> Void)?

    /// Costura de teste entre a chegada da resposta do `/auth/refresh` e a
    /// gravação do par. No app não faz nada.
    private nonisolated let costuraAntesDeGravarPar: @Sendable () async -> Void

    /// Logout local por `.ilegivel` já disparado: vários pedidos em voo não
    /// deslogam várias vezes (§2.2). Zera numa leitura `.achou` — o login
    /// seguinte pode ilegibilizar de novo e precisa deslogar de novo.
    private nonisolated let jaDeslogouPorLoginIlegivel = OSAllocatedUnfairLock(initialState: false)

    /// Configuração das duas sessões do app: sem `waitsForConnectivity` e
    /// com o `InsecureSessionDelegate` (que só confia no certificado do
    /// `.local` em DEBUG). Nos testes as sessões são substituídas por uma
    /// `URLSession` de `URLProtocol` falso.
    nonisolated static func sessaoPadrao(
        timeoutRequisicao: TimeInterval,
        timeoutRecurso: TimeInterval
    ) -> URLSession {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeoutRequisicao
        config.timeoutIntervalForResource = timeoutRecurso
        return URLSession(
            configuration: config,
            delegate: InsecureSessionDelegate(),
            delegateQueue: nil
        )
    }

    nonisolated init(
        session: URLSession = NetworkManager.sessaoPadrao(timeoutRequisicao: 8, timeoutRecurso: 8),
        uploadSession: URLSession = NetworkManager.sessaoPadrao(timeoutRequisicao: 90, timeoutRecurso: 300),
        tokens: any CofreDeTokens = CofreDeTokensKeychain(),
        aoDeslogar: @escaping @Sendable () -> Void = {
            Task { @MainActor in AuthService.shared.logout(revogandoNoServidor: false) }
        },
        aoDeslogarPorLoginIlegivel: @escaping @Sendable () -> Void = {
            Task { @MainActor in AuthService.shared.logoutPorLoginIlegivel() }
        },
        aoRecusarSessao: (@Sendable () -> Void)? = nil,
        aoRenovarSessao: (@Sendable (String, Int64) -> Void)? = nil,
        relogio: @escaping @Sendable () -> Int64 = { RelogioMonotonico.agoraMs() },
        revogarRefreshDescartado: (@Sendable (String) -> Void)? = nil,
        antesDeGravarParRenovado: @escaping @Sendable () async -> Void = {}
    ) {
        self.revogarRefreshDescartado = revogarRefreshDescartado
        self.costuraAntesDeGravarPar = antesDeGravarParRenovado
        self.session = session
        self.uploadSession = uploadSession
        self.tokens = tokens
        self.aoDeslogar = aoDeslogar
        self.aoDeslogarPorLoginIlegivel = aoDeslogarPorLoginIlegivel
        self.aoRecusarSessao = aoRecusarSessao ?? aoDeslogar
        self.aoRenovarSessao = aoRenovarSessao ?? { _, _ in }
        self.relogio = relogio
        self.refresher = TokenRefresher()
    }

    private nonisolated let decoder = DatasDaAPI.decoder()
    private nonisolated let encoder = DatasDaAPI.encoder()

    // MARK: - Par pendente e `.ilegivel`

    /// Leitura de access/refresh para os pedidos: com par pendente ele é o
    /// cofre — o Keychain tem o refresh velho, já trocado, e não é
    /// consultado (§1.1, regra 3). A mesma leitura serve à comparação de
    /// sessão do `TokenRefresher`.
    nonisolated func buscarAccessToken() -> ResultadoLeituraToken {
        if let par = parPendente.withLock({ $0 }) { return .achou(par.accessToken) }
        return tokens.buscarAccessToken()
    }

    nonisolated func buscarRefreshToken() -> ResultadoLeituraToken {
        if let par = parPendente.withLock({ $0 }) { return .achou(par.refreshToken) }
        return tokens.buscarRefreshToken()
    }

    /// O par pendente, para os testes conferirem.
    nonisolated var parDeTokensPendente: ParDeTokensPendente? {
        parPendente.withLock { $0 }
    }

    /// Grava o par que o `TokenRefresher` acabou de receber (§1.1).
    ///
    /// Refresh antes do access: com o app fechado entre as duas gravações,
    /// o refresh antigo (já trocado no servidor) ficaria no cofre e, passado
    /// 1 minuto, reenviá-lo seria reuso — o servidor derrubaria todas as
    /// sessões do usuário. Recusou o refresh? O access nem tenta: o par
    /// antigo no Keychain continua consistente entre si (regra 1).
    ///
    /// - As duas gravaram: o par pendente de antes (de uma renovação cuja
    ///   gravação foi recusada) é descartado. O refresh dele já foi trocado
    ///   no servidor por este; se ficasse, as leituras seguiriam devolvendo
    ///   o refresh velho e o `tentarGravarParPendente` o regravaria por
    ///   cima do novo — reuso, todas as sessões derrubadas.
    /// - Alguma recusou: o servidor já trocou o refresh, então o par novo
    ///   não pode se perder — fica em memória no lugar do pendente anterior
    ///   e a renovação dá certo do mesmo jeito, sem erro e sem logout
    ///   (regra 2). O log leva o `status` — token nunca vai para log.
    ///
    /// Conferência e gravação são UMA região sob `gravacaoDoPar` — a mesma
    /// trava do `tentarGravarParPendente` e do `encerrarTokens`:
    ///
    /// - uma retentativa que já tinha lido o pendente velho não o grava
    ///   depois deste par;
    /// - um "Sair" não cabe entre a conferência e a gravação: ou a saída
    ///   vem antes (a conferência falha e nada é gravado) ou depois (ela
    ///   apaga este par e devolve o refresh dele para o logout revogar).
    ///
    /// `refreshEnviado` é o refresh token que a renovação mandou. Se o cofre
    /// já não o tem, lança como o `conferirMesmaSessao` (`.sessaoTrocada`,
    /// `.chaveIndisponivel`, `.loginIlegivel`) sem gravar nada. No
    /// `.sessaoTrocada` o par novo é descartado e o refresh dele revogado no
    /// servidor (`deveRevogarParDescartado`) — senão valeria 7 dias lá sem
    /// ninguém no aparelho para usá-lo.
    nonisolated func gravarParRenovado(_ par: ParDeTokensPendente, seSessaoFor refreshEnviado: String) throws {
        try gravacaoDoPar.withLock {
            do {
                try conferirMesmaSessao(buscarRefreshToken(), refreshToken: refreshEnviado)
            } catch APIError.sessaoTrocada {
                if deveRevogarParDescartado(par) {
                    logger.info("Par renovado descartado: a sessão acabou durante a renovação; revogando no servidor")
                    revogarNoServidor(par.refreshToken)
                } else {
                    logger.info("Par renovado descartado: outra renovação da mesma conta já gravou")
                }
                throw APIError.sessaoTrocada
            }
            gravarParSemTrava(par)
        }
    }

    /// Revogar o refresh do par descartado? Só se ele não é a sessão viva:
    ///
    /// - o cofre tem este mesmo refresh: não há o que descartar;
    /// - o cofre tem um access da MESMA conta (`sub` do JWT): foi outra
    ///   renovação ou uma réplica dentro da janela do servidor
    ///   (docs/refresh-token-janela-tolerancia.md), que emite o par na mesma
    ///   sessão — revogá-lo derrubaria a sessão que está em uso. Fica sem
    ///   revogar (ele expira sozinho).
    ///
    /// Cofre vazio (logout), outra conta ou `sub` ilegível: revoga.
    /// Chamado já sob `gravacaoDoPar`.
    nonisolated private func deveRevogarParDescartado(_ par: ParDeTokensPendente) -> Bool {
        if case .achou(let atual) = buscarRefreshToken(), atual == par.refreshToken {
            return false
        }
        if case .achou(let accessAtual) = buscarAccessToken(),
           let subAtual = subDoJWT(accessAtual),
           subAtual == subDoJWT(par.accessToken) {
            return false
        }
        return true
    }

    /// `POST /auth/logout` com o refresh, em segundo plano e sem esperar a
    /// resposta — o mesmo caminho da revogação do logout. O token não vai
    /// para log.
    nonisolated private func revogarNoServidor(_ refreshToken: String) {
        if let revogarRefreshDescartado {
            revogarRefreshDescartado(refreshToken)
            return
        }
        Task.detached { [self] in
            try? await logout(refreshToken: refreshToken)
        }
    }

    /// A costura de teste do `TokenRefresher` (no app, não faz nada).
    nonisolated func antesDeGravarParRenovado() async {
        await costuraAntesDeGravarPar()
    }

    /// Grava o par renovado já conferido. Só chamado sob `gravacaoDoPar`.
    nonisolated private func gravarParSemTrava(_ par: ParDeTokensPendente) {
        let gravacaoRefresh = tokens.gravarRefreshToken(par.refreshToken)
        var gravacaoAccess: ResultadoGravacaoToken = .gravou
        if gravacaoRefresh == .gravou {
            gravacaoAccess = tokens.gravarAccessToken(par.accessToken)
        }
        if gravacaoRefresh == .gravou && gravacaoAccess == .gravou {
            parPendente.withLock { $0 = nil }
            return
        }
        let status: OSStatus
        if case .recusou(let s) = gravacaoRefresh {
            status = s
        } else if case .recusou(let s) = gravacaoAccess {
            status = s
        } else {
            status = errSecSuccess
        }
        parPendente.withLock { $0 = par }
        logger.warning("Par de tokens renovado ficou só em memória: status \(status, privacy: .public)")
    }

    /// A saída da conta (toda saída de sessão do `AuthService`: sair, troca
    /// de conta, login ilegível, sessão recusada e exclusão de conta). Sob
    /// `gravacaoDoPar`, numa região só:
    ///
    /// 1. lê o refresh token atual (pendente primeiro, §1.1) — é o que o
    ///    logout revoga no servidor; lido aqui dentro, uma renovação que
    ///    grava logo antes entrega o refresh NOVO, nunca o antigo já
    ///    trocado (revogá-lo contaria como reuso);
    /// 2. descarta o par pendente;
    /// 3. apaga access e refresh do cofre.
    ///
    /// Uma renovação em voo que chegar depois não grava nada: a conferência
    /// dela acha o cofre vazio, descarta o par e o revoga. Uma retentativa
    /// do pendente que esperava a trava não acha mais o pendente.
    /// Devolve o refresh lido (`nil` se não havia um legível).
    @discardableResult
    nonisolated func encerrarTokens() -> String? {
        gravacaoDoPar.withLock {
            let refreshToken = buscarRefreshToken().token
            parPendente.withLock { $0 = nil }
            tokens.apagarTokens()
            return refreshToken
        }
    }

    /// Access e refresh lidos juntos sob `gravacaoDoPar` (o 401 do
    /// `execute`): uma renovação gravando no meio (refresh antes do access)
    /// não entrega o access velho com o refresh novo — o pedido renovaria
    /// com o refresh trocado e cairia num `.sessaoTrocada` falso.
    nonisolated private func lerParDaSessao() -> (access: ResultadoLeituraToken, refresh: ResultadoLeituraToken) {
        gravacaoDoPar.withLock {
            (buscarAccessToken(), buscarRefreshToken())
        }
    }

    /// Tenta gravar o par pendente de novo, na ordem da renovação (refresh
    /// → access). Chamado no começo de cada pedido (`makeRequest`), ao
    /// voltar para o primeiro plano (`SoftexVamoApp`) e antes de uma nova
    /// renovação (`TokenRefresher.refresh`) — §1.1, regra 4. Uma gravação
    /// recusada de novo segue em memória, sem erro e sem logout.
    ///
    /// O pendente é lido já dentro de `gravacaoDoPar`: se uma renovação
    /// gravou um par mais novo (e descartou este), não há o que gravar. A
    /// olhada antes da trava só poupa o caminho normal (sem pendente).
    nonisolated func tentarGravarParPendente() {
        guard parPendente.withLock({ $0 }) != nil else { return }
        gravacaoDoPar.withLock {
            guard let par = parPendente.withLock({ $0 }) else { return }
            guard tokens.gravarRefreshToken(par.refreshToken) == .gravou,
                  tokens.gravarAccessToken(par.accessToken) == .gravou else { return }
            parPendente.withLock { atual in
                if atual == par { atual = nil }
            }
        }
    }

    /// Descarta só o par pendente, sob a mesma trava. A saída da conta usa o
    /// `encerrarTokens`, que também apaga o cofre (§1.1, regra 5).
    nonisolated func descartarParDeTokensPendente() {
        gravacaoDoPar.withLock {
            parPendente.withLock { $0 = nil }
        }
    }

    /// Chamado pelo `TokenRefresher` quando o servidor aceitou o refresh.
    nonisolated func avisarSessaoRenovada(userId: String, iniciadoEmMs: Int64) {
        aoRenovarSessao(userId, iniciadoEmMs)
    }

    /// O instante em que o `TokenRefresher` começa a renovação.
    nonisolated func agoraMonotonicoMs() -> Int64 {
        relogio()
    }

    /// `.ilegivel` na leitura: o login deste aparelho não volta com o
    /// desbloqueio, então o app desloga localmente — sem revogar no
    /// servidor (não foi o refresh que falhou) — e a pessoa entra de novo
    /// (§2.2). Uma vez por sessão ilegível: `jaDeslogouPorLoginIlegivel`
    /// segura os outros pedidos em voo.
    nonisolated private func deslogarPorLoginIlegivel() {
        let chamar = jaDeslogouPorLoginIlegivel.withLock { ja -> Bool in
            if ja { return false }
            ja = true
            return true
        }
        if chamar { aoDeslogarPorLoginIlegivel() }
    }

    nonisolated private func makeRequest(
        url: URL,
        method: String = "GET",
        body: Data? = nil,
        contentType: String = "application/json",
        includeToken: Bool = true
    ) throws -> URLRequest {
        // Par pendente aguardando gravação? O começo de cada pedido é uma
        // das horas de tentar de novo (§1.1, regra 4) — custo zero sem
        // pendente.
        tentarGravarParPendente()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body

        if body != nil {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        if includeToken {
            switch buscarAccessToken() {
            case .achou(let token):
                // Voltou a ler: a sessão ilegível acabou (a pessoa entrou de
                // novo) e um `.ilegivel` futuro precisa deslogar de novo.
                jaDeslogouPorLoginIlegivel.withLock { $0 = false }
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            case .naoExiste:
                // Sem login: o pedido sai sem token, o 401 leva ao refresh e,
                // sem refresh token, ao logout — como sempre foi.
                break
            case .indisponivel(let status):
                // iPhone trancado: mandar sem token daria 401 e logout. O
                // pedido não sai; a sessão fica e o envio tenta de novo depois.
                logger.info("makeRequest: token ilegível agora (status \(status, privacy: .public)), pedido não enviado")
                throw APIError.chaveIndisponivel
            case .ilegivel(let status):
                // Não volta com o desbloqueio: logout local (uma vez só) e a
                // pessoa entra de novo (§2.2).
                logger.error("makeRequest: token ilegível de vez (status \(status, privacy: .public)) — logout local")
                deslogarPorLoginIlegivel()
                throw APIError.loginIlegivel
            }
        }

        return request
    }

    @discardableResult
    nonisolated private func execute(
        _ request: URLRequest,
        logout401: Bool = true,
        session: URLSession,
        allowRefresh: Bool = true,
        refreshDaSessao: String? = nil,
        mensagem422: @Sendable ([String]?) -> String? = CampoRecusado.mensagem
    ) async throws -> Data {
        logger.info("execute: \(request.httpMethod ?? "?", privacy: .private) \(request.url?.absoluteString ?? "?", privacy: .private)")
        // O `Authorization` que vai neste pedido: no 401, decide se o cofre
        // ainda é da mesma sessão (`decidirApos401`).
        let tokenEnviado = tokenDoCabecalho(request.value(forHTTPHeaderField: "Authorization"))
        // Pedido que não renova (o reenvio): o refresh token da sessão com
        // que ele saiu. No 401, só desloga se o cofre ainda tem esse.
        let sessaoDoPedido = allowRefresh ? nil : (refreshDaSessao ?? buscarRefreshToken().token)
        let start = Date()

        // Sem corrida contra Task.sleep: o teto total do pedido já é o
        // `timeoutIntervalForResource` da sessão (8 s na comum, 300 s na de
        // upload). O teto extra de 90 s cortava relatórios e envios longos.
        let (data, response) = try await session.data(for: request)

        let duration = Date().timeIntervalSince(start)
        logger.info("execute: completed in \(duration, privacy: .public)s")

        guard let http = response as? HTTPURLResponse else {
            throw APIError.unknown
        }

        logger.info("execute: status \(http.statusCode, privacy: .public) for \(request.url?.absoluteString ?? "?", privacy: .private)")

        if deveRenovarToken(statusCode: http.statusCode, logout401: logout401) {
            guard allowRefresh else {
                // 401 do reenvio: a sessão que falhou é a do pedido. Se o
                // cofre já tem outra (a conta mudou no meio), não desloga
                // quem está logado agora. Cofre trancado: não dá para saber,
                // e não desloga.
                let refreshAgora = buscarRefreshToken()
                if case .indisponivel = refreshAgora {
                    throw APIError.chaveIndisponivel
                }
                if case .ilegivel = refreshAgora {
                    // O Keychain recusou a leitura de vez: não é a API
                    // recusando o token, é o login local que acabou (§2.2).
                    deslogarPorLoginIlegivel()
                    throw APIError.loginIlegivel
                }
                guard refreshAgora.token == sessaoDoPedido else {
                    throw APIError.sessaoTrocada
                }
                aoDeslogar()
                throw APIError.authentication
            }

            // Lidos juntos, sem `await` no meio e sob a trava do par: o
            // refresh token entregue ao refresher é da mesma sessão do
            // access token comparado, mesmo com uma renovação gravando agora.
            let (buscaAccess, buscaRefresh) = lerParDaSessao()
            // iPhone trancado (ex.: a tela apagou no meio de um envio longo):
            // sem o refresh token não dá para renovar, mas ele continua no
            // Keychain. Não chama o `/auth/refresh` e não desloga — antes o
            // `nil` daqui virava `.authentication` e a pessoa caía no login.
            if case .indisponivel = buscaAccess { throw APIError.chaveIndisponivel }
            if case .indisponivel = buscaRefresh { throw APIError.chaveIndisponivel }
            // `.ilegivel`: o desbloqueio não resolve — logout local uma vez
            // e a pessoa entra de novo (§2.2).
            if case .ilegivel = buscaAccess {
                deslogarPorLoginIlegivel()
                throw APIError.loginIlegivel
            }
            if case .ilegivel = buscaRefresh {
                deslogarPorLoginIlegivel()
                throw APIError.loginIlegivel
            }
            let tokenAtual = buscaAccess.token
            let refreshAtual = buscaRefresh.token

            switch decidirApos401(tokenEnviado: tokenEnviado, tokenAtual: tokenAtual) {
            case .sessaoTrocada:
                // Sem renovar, sem reenviar e sem deslogar: o pedido era de
                // outra conta.
                throw APIError.sessaoTrocada

            case .reenviarCom(let token):
                // Outra renovação da mesma conta já trocou o token.
                return try await reenviarUmaVez(
                    request, token: token, refreshDaSessao: refreshAtual,
                    session: session, mensagem422: mensagem422
                )

            case .renovar:
                // O refresh token que a renovação devolveu: é a sessão do
                // reenvio (o 401 dele só desloga se o cofre ainda a tem).
                let refreshRenovado = OSAllocatedUnfairLock<String?>(initialState: nil)
                // O servidor respondeu recusando o refresh (e não só rede/5xx):
                // o logout vai pelo `aoRecusarSessao`.
                let recusadoPeloServidor = OSAllocatedUnfairLock(initialState: false)
                // O reenvio com o token novo roda fora do catch do refresh:
                // falha dele não é falha de login e não desloga.
                return try await renovandoEReenviando(
                    renovar: { [self] in
                        let par: AuthResponse
                        do {
                            par = try await refresher.refresh(atravesDe: self, refreshToken: refreshAtual)
                        } catch {
                            if refreshRecusadoPeloServidor(error) {
                                recusadoPeloServidor.withLock { $0 = true }
                            }
                            throw error
                        }
                        refreshRenovado.withLock { $0 = par.refreshToken }
                        return par.accessToken
                    },
                    reenviar: { [self] token in
                        try await reenviarUmaVez(
                            request, token: token,
                            refreshDaSessao: refreshRenovado.withLock { $0 },
                            session: session, mensagem422: mensagem422
                        )
                    },
                    deslogar: { [self] in
                        // A conta mudou entre a falha e aqui: não desloga a nova.
                        // Cofre trancado agora (`.indisponivel` nunca é igual):
                        // também não.
                        guard buscarRefreshToken() == ResultadoLeituraToken(refreshAtual) else { return }
                        if recusadoPeloServidor.withLock({ $0 }) {
                            aoRecusarSessao()
                        } else {
                            aoDeslogar()
                        }
                    }
                )
            }
        }

        guard 200...299 ~= http.statusCode else {
            let decoded = try? decoder.decode(APIErrorResponse.self, from: data)
            // O 422 de validação traz `campos` com o que o servidor recusou:
            // a frase gravada no item diz o que editar em vez do genérico
            // "Dados de entrada invalidos". Sem `campos` nada muda — o
            // `total_da_viagem_acima_do_limite` (#166), que não traz a chave,
            // segue com a frase própria do `errorDescription`.
            let message = (http.statusCode == 422 ? mensagem422(decoded?.campos) : nil)
                ?? decoded?.error
                ?? "Erro no servidor"
            let requestId = decoded?.request_id ?? "-"
            throw APIError.serverError(message: message, requestId: requestId, statusCode: http.statusCode)
        }

        return data
    }

    /// Reenvia `request` uma vez com `token`, sem nova renovação. O 401 dele
    /// desloga só se o cofre ainda tem `refreshDaSessao`.
    nonisolated private func reenviarUmaVez(
        _ request: URLRequest,
        token: String,
        refreshDaSessao: String?,
        session: URLSession,
        mensagem422: @Sendable ([String]?) -> String?
    ) async throws -> Data {
        var retryRequest = request
        retryRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await execute(
            retryRequest,
            logout401: true,
            session: session,
            allowRefresh: false,
            refreshDaSessao: refreshDaSessao,
            mensagem422: mensagem422
        )
    }

    @discardableResult
    nonisolated private func execute(
        _ request: URLRequest,
        logout401: Bool = true,
        allowRefresh: Bool = true,
        mensagem422: @Sendable ([String]?) -> String? = CampoRecusado.mensagem
    ) async throws -> Data {
        try await execute(request, logout401: logout401, session: session, allowRefresh: allowRefresh, mensagem422: mensagem422)
    }

    @discardableResult
    nonisolated private func executeUpload(
        _ request: URLRequest,
        logout401: Bool = true,
        allowRefresh: Bool = true,
        mensagem422: @Sendable ([String]?) -> String? = CampoRecusado.mensagem
    ) async throws -> Data {
        try await execute(request, logout401: logout401, session: uploadSession, allowRefresh: allowRefresh, mensagem422: mensagem422)
    }

    /// URL do `GET /usuario/ciclos/resumo`. Função pura para o teste conferir
    /// os parâmetros (`compartilhadas=true` só quando pedido: sem ele o
    /// servidor devolve só as viagens próprias, como sempre).
    nonisolated static func urlResumoCiclos(
        base: String, antesDe: Int?, skip: Int, limit: Int, compartilhadas: Bool
    ) -> URL? {
        guard var components = URLComponents(string: "\(base)/usuario/ciclos/resumo") else {
            return nil
        }
        var queryItems = [
            URLQueryItem(name: "skip", value: String(skip)),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        if let antesDe {
            queryItems.append(URLQueryItem(name: "antes_de", value: String(antesDe)))
        }
        if compartilhadas {
            queryItems.append(URLQueryItem(name: "compartilhadas", value: "true"))
        }
        components.queryItems = queryItems
        return components.url
    }

    nonisolated func fetchCicloResumo(
        antesDe: Int? = nil, skip: Int = 0, limit: Int = 5, compartilhadas: Bool = true
    ) async throws -> [CicloSoftex] {
        guard let url = Self.urlResumoCiclos(
            base: APIConfig.shared.baseURL, antesDe: antesDe, skip: skip, limit: limit,
            compartilhadas: compartilhadas
        ) else {
            throw URLError(.badURL)
        }
        let response = try decoder.decode([CicloResponse].self, from: try await execute(makeRequest(url: url)))
        return response.map { CicloSoftex(from: $0) }
    }

    // MARK: Viagem compartilhada (docs/viagem-compartilhada.md do servidor, §8.3)

    /// `POST /ciclos/{id}/convites` (só o dono, com assinatura): gera um
    /// código novo e cancela os abertos. O código só existe nesta resposta:
    /// nunca vai para log.
    nonisolated func gerarConvite(cicloId: Int) async throws -> ConviteResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)/convites") else {
            throw URLError(.badURL)
        }
        let dados = try await execute(makeRequest(url: url, method: "POST"))
        return try decoder.decode(ConviteResponse.self, from: dados)
    }

    /// `DELETE /ciclos/{id}/convites` (só o dono; não exige assinatura):
    /// cancela os códigos abertos.
    nonisolated func cancelarConvites(cicloId: Int) async throws {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)/convites") else {
            throw URLError(.badURL)
        }
        try await execute(makeRequest(url: url, method: "DELETE"))
    }

    /// `POST /convites/aceitar {codigo}`: entra na viagem e a devolve (com
    /// `papel`, `membros` e os dias). Código errado, vencido ou usado: o
    /// mesmo `400 invalid_invite_code`.
    nonisolated func aceitarConvite(codigo: String) async throws -> CicloSoftex {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/convites/aceitar") else {
            throw URLError(.badURL)
        }
        let corpo = try encoder.encode(AceitarConviteRequest(codigo: codigo))
        let dados = try await execute(makeRequest(url: url, method: "POST", body: corpo))
        return CicloSoftex(from: try decoder.decode(CicloResponse.self, from: dados))
    }

    /// `GET /ciclos/{id}/participantes` (dono ou convidado): os membros da
    /// viagem, dono primeiro.
    nonisolated func fetchMembros(cicloId: Int) async throws -> [MembroDaViagem] {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)/participantes") else {
            throw URLError(.badURL)
        }
        let dados = try await execute(makeRequest(url: url))
        return try decoder.decode([MembroDaViagem].self, from: dados)
    }

    /// `DELETE /ciclos/{id}/participantes/{user_id}`: o dono remove qualquer
    /// convidado; o convidado só a si (sair da viagem).
    nonisolated func removerMembro(cicloId: Int, userId: String) async throws {
        guard let url = Self.urlMembro(base: APIConfig.shared.baseURL, cicloId: cicloId, userId: userId) else {
            throw URLError(.badURL)
        }
        try await execute(makeRequest(url: url, method: "DELETE"))
    }

    /// URL do `DELETE` de um membro, com o id escapado no caminho.
    nonisolated static func urlMembro(base: String, cicloId: Int, userId: String) -> URL? {
        guard !userId.isEmpty,
              let id = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) else {
            return nil
        }
        return URL(string: "\(base)/ciclos/\(cicloId)/participantes/\(id)")
    }

    nonisolated func fetchCicloById(cicloId: Int) async throws -> CicloSoftex {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)") else {
            throw URLError(.badURL)
        }
        let response = try decoder.decode(CicloResponse.self, from: try await execute(makeRequest(url: url)))
        return CicloSoftex(from: response)
    }

    nonisolated func fetchDias(cicloId: Int, skip: Int = 0, limit: Int = 20) async throws -> [DiaSoftex] {
        guard var components = URLComponents(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)/dias") else {
            throw URLError(.badURL)
        }
        components.queryItems = [
            URLQueryItem(name: "skip", value: String(skip)),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        let response = try decoder.decode([DiaSoftexResponse].self, from: try await execute(makeRequest(url: url)))
        return response.map { DiaSoftex(from: $0) }
    }

    nonisolated func postCiclo(request: CicloCreateRequest) async throws -> CicloSoftex {
        logger.info("postCiclo: client_id=\(request.client_id ?? "nil", privacy: .private) titulo=\(request.titulo, privacy: .private)")
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos") else {
            throw URLError(.badURL)
        }
        let req = try makeRequest(url: url, method: "POST", body: encoder.encode(request))
        let response = try decoder.decode(CicloResponse.self, from: try await execute(req))
        return CicloSoftex(from: response)
    }

    nonisolated func putCiclo(cicloId: Int, request: CicloUpdateRequest) async throws -> CicloSoftex {
        logger.info("putCiclo: cicloId=\(cicloId, privacy: .public) titulo=\(request.titulo, privacy: .private)")
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)") else {
            throw URLError(.badURL)
        }
        let req = try makeRequest(url: url, method: "PUT", body: encoder.encode(request))
        let response = try decoder.decode(CicloResponse.self, from: try await execute(req))
        return CicloSoftex(from: response)
    }

    nonisolated func deleteCiclo(cicloId: Int) async throws {
        logger.info("deleteCiclo: cicloId=\(cicloId, privacy: .public)")
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)") else {
            throw URLError(.badURL)
        }

        try await execute(makeRequest(url: url, method: "DELETE"))
    }

    nonisolated func postDiasLote(cicloId: Int, dias: [DiaLoteRequest]) async throws -> [DiaSoftex] {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)/dias/lote") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(url: url, method: "POST", body: encoder.encode(dias))
        let response = try decoder.decode([DiaSoftexResponse].self, from: try await execute(request))
        return response.map { DiaSoftex(from: $0) }
    }

    nonisolated func deleteDia(diaId: Int) async throws {
        logger.info("deleteDia: diaId=\(diaId, privacy: .public)")
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/dias/\(diaId)") else {
            throw URLError(.badURL)
        }
        try await execute(makeRequest(url: url, method: "DELETE"))
    }

    nonisolated func postGasto(request: GastoCreateRequest) async throws -> GastosDia {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/dias/\(request.dia_id)/gastos") else {
            throw URLError(.badURL)
        }
        let req = try makeRequest(url: url, method: "POST", body: encoder.encode(request))
        let response = try decoder.decode(GastosDiaResponse.self, from: try await execute(req))
        return GastosDia(from: response)
    }

    nonisolated func putGasto(gastoId: Int, request: GastoUpdateRequest) async throws -> GastosDia {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/gastos/\(gastoId)") else {
            throw URLError(.badURL)
        }
        let req = try makeRequest(url: url, method: "PUT", body: encoder.encode(request))
        let response = try decoder.decode(GastosDiaResponse.self, from: try await execute(req))
        return GastosDia(from: response)
    }

    nonisolated func deleteGasto(gastoId: Int) async throws {
        logger.info("deleteGasto: gastoId=\(gastoId, privacy: .public)")
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/gastos/\(gastoId)") else {
            throw URLError(.badURL)
        }
        try await execute(makeRequest(url: url, method: "DELETE"))
    }

    /// Monta um `multipart/form-data` com campos de texto opcionais e um
    /// arquivo. O `filename="..."` vai sem `"`, `\r` e `\n`: um nome escolhido
    /// pela pessoa (`fatura "nov".pdf`) quebraria o cabeçalho da parte e o
    /// servidor leria outro nome ou recusaria o arquivo.
    nonisolated private func makeMultipartUploadRequest(
        url: URL,
        campoArquivo: String,
        arquivo: Data,
        nomeArquivo: String,
        mime: String,
        campos: [(String, String)] = []
    ) throws -> URLRequest {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        for (nome, valor) in campos {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(nome)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(valor)\r\n".data(using: .utf8)!)
        }
        let nomeSeguro = nomeArquivo.filter { $0 != "\"" && $0 != "\r" && $0 != "\n" }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"\(campoArquivo)\"; filename=\"\(nomeSeguro)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(arquivo)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        return try makeRequest(url: url, method: "POST", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    nonisolated private func makeImageUploadRequest(
        url: URL,
        imageData: Data,
        mime: String = "image/jpeg"
    ) throws -> URLRequest {
        // O backend valida os magic bytes, então o Content-Type da parte precisa
        // corresponder ao conteúdo real (JPEG ou PDF).
        let nomeArquivo = mime == "application/pdf" ? "comprovante.pdf" : "comprovante.jpg"
        return try makeMultipartUploadRequest(
            url: url,
            campoArquivo: "imagem",
            arquivo: imageData,
            nomeArquivo: nomeArquivo,
            mime: mime
        )
    }

    nonisolated func extrairGastoDeImagem(imageData: Data) async throws -> GastoExtraidoResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/gastos/extrair") else {
            throw URLError(.badURL)
        }

        let request = try makeImageUploadRequest(url: url, imageData: imageData)

        return try decoder.decode(GastoExtraidoResponse.self, from: try await executeUpload(request))
    }

    nonisolated func uploadComprovante(
        gastoId: Int,
        imageData: Data,
        mime: String = "image/jpeg"
    ) async throws -> GastosDia {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/gastos/\(gastoId)/comprovante") else {
            throw URLError(.badURL)
        }

        let request = try makeImageUploadRequest(url: url, imageData: imageData, mime: mime)

        let response = try decoder.decode(GastosDiaResponse.self, from: try await executeUpload(request))
        return GastosDia(from: response)
    }

    /// Baixa o relatório de gastos de um ciclo.
    nonisolated func exportarCiclo(
        cicloId: Int,
        formato: ExportFormato,
        comprovantes: ExportComprovantes = .imagem
    ) async throws -> Data {
        guard var components = URLComponents(string: "\(APIConfig.shared.baseURL)/ciclos/\(cicloId)/export") else {
            throw URLError(.badURL)
        }
        components.queryItems = [
            URLQueryItem(name: "formato", value: formato.rawValue),
            URLQueryItem(name: "comprovantes", value: comprovantes.rawValue)
        ]
        guard let url = components.url else {
            throw URLError(.badURL)
        }

        return try await executeUpload(makeRequest(url: url))
    }

    nonisolated func deleteComprovante(gastoId: Int) async throws -> GastosDia {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/gastos/\(gastoId)/comprovante") else {
            throw URLError(.badURL)
        }

        let response = try decoder.decode(GastosDiaResponse.self, from: try await execute(makeRequest(url: url, method: "DELETE")))
        return response.toGastosDia()
    }

    nonisolated func fetchFeatures() async throws -> FeaturesResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/features") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(FeaturesResponse.self, from: try await execute(makeRequest(url: url)))
    }

    nonisolated func fetchOpenFinanceConnections() async throws -> [OpenFinanceConnectionResponse] {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/connections") else {
            throw URLError(.badURL)
        }
        return try decoder.decode([OpenFinanceConnectionResponse].self, from: try await execute(makeRequest(url: url)))
    }

    nonisolated func sincronizarOpenFinanceItem(itemId: String) async throws -> ImportacaoOpenFinanceResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/items/\(itemId)/sync") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(
            ImportacaoOpenFinanceResponse.self,
            from: try await executeUpload(makeRequest(url: url, method: "POST"))
        )
    }

    nonisolated func fetchOpenFinanceCards() async throws -> [CreditCardAccountResponse] {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/cards") else {
            throw URLError(.badURL)
        }
        return try decoder.decode([CreditCardAccountResponse].self, from: try await execute(makeRequest(url: url)))
    }

    nonisolated func fetchOpenFinanceBills(cartaoId: Int) async throws -> [CreditCardBillResponse] {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/cards/\(cartaoId)/bills") else {
            throw URLError(.badURL)
        }
        return try decoder.decode([CreditCardBillResponse].self, from: try await execute(makeRequest(url: url)))
    }

    nonisolated func fetchOpenFinanceBill(faturaId: Int) async throws -> CreditCardBillDetailResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/bills/\(faturaId)") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(CreditCardBillDetailResponse.self, from: try await execute(makeRequest(url: url)))
    }

    nonisolated func fetchOpenFinanceTransactions(cartaoId: Int) async throws -> [CreditCardTransactionResponse] {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/cards/\(cartaoId)/transactions") else {
            throw URLError(.badURL)
        }
        return try decoder.decode([CreditCardTransactionResponse].self, from: try await execute(makeRequest(url: url)))
    }

    nonisolated func fetchOpenFinanceMatches() async throws -> [ExpenseTransactionMatchResponse] {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/matches") else {
            throw URLError(.badURL)
        }
        return try decoder.decode([ExpenseTransactionMatchResponse].self, from: try await execute(makeRequest(url: url)))
    }

    nonisolated func confirmarOpenFinanceMatch(matchId: Int) async throws -> ExpenseTransactionMatchResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/matches/\(matchId)/confirm") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(
            ExpenseTransactionMatchResponse.self,
            from: try await execute(makeRequest(url: url, method: "POST"))
        )
    }

    nonisolated func removerOpenFinanceMatch(matchId: Int) async throws -> ExpenseTransactionMatchResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/open-finance/matches/\(matchId)") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(
            ExpenseTransactionMatchResponse.self,
            from: try await execute(makeRequest(url: url, method: "DELETE"))
        )
    }

    // MARK: - Fatura importada por arquivo (§2)

    /// Multipart da `POST /api/faturas/ler`: `arquivo` + os campos de texto
    /// `senha?` e `ciclo_id?`. A senha do PDF só vive nesta requisição.
    nonisolated private func makeFaturaUploadRequest(
        url: URL,
        arquivo: Data,
        nomeArquivo: String,
        mime: String,
        senha: String?,
        cicloId: Int?
    ) throws -> URLRequest {
        var campos: [(String, String)] = []
        if let senha, !senha.isEmpty { campos.append(("senha", senha)) }
        if let cicloId { campos.append(("ciclo_id", String(cicloId))) }
        return try makeMultipartUploadRequest(
            url: url,
            campoArquivo: "arquivo",
            arquivo: arquivo,
            nomeArquivo: nomeArquivo,
            mime: mime,
            campos: campos
        )
    }

    /// Só leitura (o servidor não grava nada). A IA pode demorar: sobe pela
    /// `uploadSession`, com teto de 300 s no total (§2.5).
    nonisolated func lerFatura(
        arquivo: Data,
        nomeArquivo: String,
        tipo: ArquivoFatura.Tipo,
        senha: String?,
        cicloId: Int?
    ) async throws -> FaturaLida {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/faturas/ler") else {
            throw URLError(.badURL)
        }
        let request = try makeFaturaUploadRequest(
            url: url, arquivo: arquivo, nomeArquivo: nomeArquivo,
            mime: tipo.mime, senha: senha, cicloId: cicloId
        )
        return try decoder.decode(FaturaLida.self, from: try await executeUpload(request))
    }

    /// Grava a fatura e as compras mantidas na conferência (idempotente no
    /// servidor) e roda a conciliação. Devolve a fatura com as transações e
    /// os vínculos já com id.
    nonisolated func gravarFatura(_ lida: FaturaLida) async throws -> CreditCardBillDetailResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/faturas") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(url: url, method: "POST", body: encoder.encode(lida))
        return try decoder.decode(CreditCardBillDetailResponse.self, from: try await executeUpload(request))
    }

    /// Concilia de novo depois que os gastos criados na conferência subiram.
    nonisolated func conciliarFatura(faturaId: Int) async throws -> CreditCardBillDetailResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/faturas/\(faturaId)/conciliar") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(
            CreditCardBillDetailResponse.self,
            from: try await execute(makeRequest(url: url, method: "POST"))
        )
    }

    nonisolated func confirmarMatchFatura(matchId: Int) async throws -> ExpenseTransactionMatchResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/faturas/matches/\(matchId)/confirm") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(
            ExpenseTransactionMatchResponse.self,
            from: try await execute(makeRequest(url: url, method: "POST"))
        )
    }

    nonisolated func removerMatchFatura(matchId: Int) async throws -> ExpenseTransactionMatchResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/faturas/matches/\(matchId)") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(
            ExpenseTransactionMatchResponse.self,
            from: try await execute(makeRequest(url: url, method: "DELETE"))
        )
    }

    // MARK: - Assinatura (docs/assinatura.md §2.3)

    nonisolated func obterAssinatura() async throws -> AssinaturaResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/assinatura") else {
            throw URLError(.badURL)
        }
        return try decoder.decode(AssinaturaResponse.self, from: try await execute(makeRequest(url: url)))
    }

    // MARK: - Cotação sugerida (gasto em outra moeda)

    /// `GET /cotacao/{moeda}`: cotação do Banco Central sugerida para o gasto
    /// em outra moeda. Só aceita código ISO de 3 letras maiúsculas — nada que
    /// venha de fora entra no caminho do endereço.
    nonisolated func cotacao(moeda: String) async throws -> CotacaoSugerida {
        guard moeda.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil,
              let url = URL(string: "\(APIConfig.shared.baseURL)/cotacao/\(moeda)") else {
            throw URLError(.badURL)
        }
        let resposta = try decoder.decode(CotacaoResponse.self, from: try await execute(makeRequest(url: url)))
        guard let cotacao = resposta.cotacao, cotacao > 0 else {
            throw URLError(.cannotParseResponse)
        }
        if let moedaResposta = resposta.moeda, moedaResposta.uppercased() != moeda {
            throw URLError(.cannotParseResponse)
        }
        return CotacaoSugerida(moeda: moeda, cotacao: cotacao, data: resposta.data)
    }

    nonisolated func enviarTransacaoAssinatura(jws: String) async throws -> AssinaturaResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/api/assinatura/transacoes") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(
            url: url,
            method: "POST",
            body: encoder.encode(TransacaoAssinaturaRequest(jws: jws))
        )
        // O servidor verifica o JWS e pode consultar a Apple: 8 s é pouco.
        return try decoder.decode(AssinaturaResponse.self, from: try await executeUpload(request))
    }

    nonisolated func login(dados: LoginRequest) async throws -> AuthResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/auth/login") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(
            url: url,
            method: "POST",
            body: encoder.encode(dados),
            includeToken: false
        )
        return try decoder.decode(
            AuthResponse.self,
            from: try await execute(request, logout401: false, mensagem422: CampoRecusado.mensagemConta)
        )
    }

    nonisolated func register(dados: RegisterRequest) async throws -> AuthResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/auth/register") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(
            url: url,
            method: "POST",
            body: encoder.encode(dados),
            includeToken: false
        )
        return try decoder.decode(
            AuthResponse.self,
            from: try await execute(request, logout401: false, mensagem422: CampoRecusado.mensagemConta)
        )
    }

    nonisolated func refreshAccessToken(refreshToken: String) async throws -> AuthResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/auth/refresh") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(
            url: url,
            method: "POST",
            body: encoder.encode(RefreshTokenRequest(refreshToken: refreshToken)),
            includeToken: false
        )
        return try decoder.decode(AuthResponse.self, from: try await execute(request, logout401: false))
    }

    nonisolated func logout(refreshToken: String) async throws {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/auth/logout") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(
            url: url,
            method: "POST",
            body: encoder.encode(LogoutRequest(refreshToken: refreshToken)),
            includeToken: false
        )
        try await execute(request, logout401: false)
    }

    nonisolated func deleteAccount() async throws {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/auth/conta") else {
            throw URLError(.badURL)
        }
        // Apagar a conta demora no servidor (apaga viagens, dias, gastos e
        // comprovantes em cascata): vai pela sessão de 90 s. Com os 8 s de
        // antes o app estourava com o servidor ainda apagando, mostrava erro
        // e a limpeza local (`apagarDadosLocais`, exigência da Apple) não
        // rodava.
        try await executeUpload(makeRequest(url: url, method: "DELETE"))
    }

    // MARK: Esqueci minha senha (`RedefinicaoSenhaAPI`)

    nonisolated func pedirCodigoRedefinicao(email: String) async throws -> EsqueciSenhaResponse {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/auth/senha/esqueci") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(
            url: url,
            method: "POST",
            body: try encoder.encode(EsqueciSenhaRequest(email: email)),
            includeToken: false
        )
        return try decoder.decode(EsqueciSenhaResponse.self, from: try await execute(request, logout401: false))
    }

    nonisolated func redefinirSenha(email: String, codigo: String, novaSenha: String) async throws {
        guard let url = URL(string: "\(APIConfig.shared.baseURL)/auth/senha/redefinir") else {
            throw URLError(.badURL)
        }
        let request = try makeRequest(
            url: url,
            method: "POST",
            body: try encoder.encode(RedefinirSenhaRequest(email: email, codigo: codigo, novaSenha: novaSenha)),
            includeToken: false
        )
        try await execute(request, logout401: false)
    }
}

final class InsecureSessionDelegate: NSObject, URLSessionDelegate, Sendable {

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        #if DEBUG
        if APIConfig.shared.current == .local,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
        #else
        completionHandler(.performDefaultHandling, nil)
        #endif
    }
}
