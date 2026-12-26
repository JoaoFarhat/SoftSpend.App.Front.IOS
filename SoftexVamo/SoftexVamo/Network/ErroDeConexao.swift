//
//  ErroDeConexao.swift
//  SoftSpend
//
//  O app funciona sem internet (offline-first): falta de conexão não é erro
//  para o usuário. As leituras em segundo plano não abrem alerta, e a faixa
//  da `MainView` diz que está sem internet; o que foi feito fica no iPhone e
//  sobe quando a conexão voltar.
//

import Foundation

nonisolated enum TipoDeFalhaDeConexao: Equatable, Sendable {
    case semRede
    case servidorNaoRespondeu
}

nonisolated enum ErroDeConexao {
    static let mensagem = "Sem conexão com a internet. O que você fizer fica salvo no iPhone e é enviado quando a conexão voltar."

    /// Códigos do `URLError` que querem dizer "não deu para falar com o
    /// servidor", separados pelo tipo de falha — não um erro do pedido.
    private static let codigosSemRede: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
        .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
        .callIsActive,
    ]

    private static let codigosServidorNaoRespondeu: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .secureConnectionFailed,
    ]

    static func tipo(_ error: Error) -> TipoDeFalhaDeConexao? {
        guard let codigo = codigoDoErro(error) else { return nil }
        if codigosSemRede.contains(codigo) { return .semRede }
        if codigosServidorNaoRespondeu.contains(codigo) { return .servidorNaoRespondeu }
        return nil
    }

    static func eh(_ error: Error) -> Bool {
        tipo(error) != nil
    }

    private static func codigoDoErro(_ error: Error) -> URLError.Code? {
        if let urlError = error as? URLError { return urlError.code }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return nil }
        return URLError.Code(rawValue: nsError.code)
    }
}

/// Texto da faixa sobre a barra de abas: sem internet, com ou sem alterações
/// esperando; com internet, só as alterações esperando. `nil` = sem faixa.
nonisolated func textoAvisoDeEnvio(semInternet: Bool, pendentes: Int) -> String? {
    if semInternet {
        guard pendentes > 0 else { return "Sem internet" }
        let salvas = pendentes == 1 ? "1 alteração salva no iPhone" : "\(pendentes) alterações salvas no iPhone"
        return "Sem internet · \(salvas)"
    }
    return pendentes > 0 ? textoAlteracoesAguardando(pendentes) : nil
}
