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

nonisolated enum ErroDeConexao {
    static let mensagem = "Sem conexão com a internet. O que você fizer fica salvo no iPhone e é enviado quando a conexão voltar."

    /// Códigos do `URLError` que querem dizer "não deu para falar com o
    /// servidor" (sem rede, rede caiu, servidor fora do alcance, tempo
    /// esgotado) — não um erro do pedido.
    private static let codigos: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut,
        .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
        .dataNotAllowed, .internationalRoamingOff, .callIsActive,
        .secureConnectionFailed,
    ]

    static func eh(_ error: Error) -> Bool {
        if let urlError = error as? URLError { return codigos.contains(urlError.code) }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return codigos.contains(URLError.Code(rawValue: nsError.code))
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
