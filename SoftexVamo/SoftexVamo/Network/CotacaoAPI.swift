//
//  CotacaoAPI.swift
//  SoftexVamo
//

import Foundation

/// Cotação sugerida pelo servidor para lançar um gasto em outra moeda:
/// reais por 1 unidade da moeda (`cotacao`), do Banco Central, sem IOF.
nonisolated struct CotacaoSugerida: Equatable, Sendable {
    let moeda: String
    let cotacao: Decimal
    /// Dia da cotação (`"yyyy-MM-dd"`), quando o servidor diz.
    let data: String?
}

/// Busca da cotação sugerida (`GET /cotacao/{moeda}`), e só ela.
///
/// Existe para o `RascunhoGasto` ser testado com uma API falsa
/// (`SoftSpendTests/FakeCotacaoAPI.swift`), como o `ListasAPI` faz pelo
/// `CiclosViewModel`. Em produção quem implementa é o `NetworkManager`.
/// Qualquer erro (sem internet, 404 de moeda sem cotação, 503 do Banco
/// Central fora) é tratado do mesmo jeito pela tela: usa a última cotação
/// usada ou deixa o campo vazio, sem mensagem de erro.
///
/// `nonisolated` pelo mesmo motivo do `ListasAPI` (ver "Isolamento de actor"
/// no `AGENTS.md`).
nonisolated protocol CotacaoAPI: Sendable {
    func cotacao(moeda: String) async throws -> CotacaoSugerida
}

/// Resposta de `GET /cotacao/{moeda}`: `{moeda, cotacao (texto, 6 casas),
/// data, fonte}`. A `cotacao` também é aceita como número, e a data também
/// como `data_cotacao`, para o app não depender do detalhe do formato.
nonisolated struct CotacaoResponse: Decodable, Sendable {
    let moeda: String?
    let cotacao: Decimal?
    let data: String?

    private enum CodingKeys: String, CodingKey {
        case moeda, cotacao, data
        case dataCotacao = "data_cotacao"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        moeda = try? c.decodeIfPresent(String.self, forKey: .moeda)
        cotacao = c.decimalFlexivel(forKey: .cotacao)
        data = (try? c.decodeIfPresent(String.self, forKey: .data))
            ?? (try? c.decodeIfPresent(String.self, forKey: .dataCotacao))
    }
}

nonisolated extension NetworkManager: CotacaoAPI {}
