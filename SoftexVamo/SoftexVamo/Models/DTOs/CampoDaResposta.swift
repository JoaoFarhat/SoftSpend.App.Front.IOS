//
//  CampoDaResposta.swift
//  SoftSpend
//
//  Campo opcional da resposta do servidor lido em três estados: a chave não
//  veio, veio `null` ou veio com valor. Usado na `divisao` do gasto e nos
//  `participantes` da viagem, em que "não veio" e "veio vazio" pedem coisas
//  diferentes no aparelho.
//

import Foundation

/// Três estados de um campo opcional na resposta do servidor.
///
/// - `ausente`: a chave não veio. Servidor que ainda não conhece o campo (ou
///   um deploy voltado para trás): o aparelho **mantém** o que tem. Ler como
///   `nil` apagaria a divisão e o grupo já enviados na próxima leitura.
/// - `nulo`: a chave veio com `null`. O servidor conhece o campo e diz que
///   não há valor: o aparelho apaga.
/// - `valor`: a chave veio com valor: o aparelho troca.
///
/// Em todos os casos, só sem alteração local (`CicloSoftex.temAlteracaoLocal`).
nonisolated enum CampoDaResposta<Valor: Sendable & Equatable>: Sendable, Equatable {
    case ausente
    case nulo
    case valor(Valor)

    /// De um opcional que sempre tem a chave: `nil` vira `nulo`.
    init(_ opcional: Valor?) {
        if let opcional {
            self = .valor(opcional)
        } else {
            self = .nulo
        }
    }

    /// O valor, quando veio; `nil` em `ausente` e em `nulo`. (Não se chama
    /// `valor` para não brigar com o `case`.)
    var conteudo: Valor? {
        if case .valor(let valor) = self { return valor }
        return nil
    }

    /// A chave não veio na resposta.
    var ausente: Bool {
        self == .ausente
    }
}

nonisolated extension KeyedDecodingContainer {
    /// Lê um `JSONLivre` em três estados. Chave ausente: `ausente`; `null`:
    /// `nulo`. Um valor que não dá para ler (não deveria acontecer: o
    /// `JSONLivre` aceita qualquer JSON) vira `ausente` — na dúvida, o
    /// aparelho mantém o que tem em vez de apagar, e a leitura da lista não cai.
    func campoDaResposta(forKey chave: Key) -> CampoDaResposta<JSONLivre> {
        guard contains(chave) else { return .ausente }
        if (try? decodeNil(forKey: chave)) == true { return .nulo }
        guard let valor = try? decode(JSONLivre.self, forKey: chave) else { return .ausente }
        return .valor(valor)
    }

    /// Lê um texto em três estados (o `pago_por` do gasto). Chave ausente:
    /// `ausente`; `null`: `nulo`. Um valor que não é texto vira `ausente` —
    /// o aparelho mantém o que tem e a leitura não cai. Texto que esta
    /// versão não conhece fica como veio; quem lê decide (`QuemPagou(texto:)`).
    func campoDeTexto(forKey chave: Key) -> CampoDaResposta<String> {
        guard contains(chave) else { return .ausente }
        if (try? decodeNil(forKey: chave)) == true { return .nulo }
        guard let texto = try? decode(String.self, forKey: chave) else { return .ausente }
        return .valor(texto)
    }
}

nonisolated extension KeyedEncodingContainer {
    /// Escreve um campo de três estados como veio: `ausente` não escreve a
    /// chave, `nulo` escreve `null`.
    mutating func codificarCampo<Valor: Encodable & Sendable & Equatable>(_ campo: CampoDaResposta<Valor>, forKey chave: Key) throws {
        switch campo {
        case .ausente:
            break
        case .nulo:
            try encodeNil(forKey: chave)
        case .valor(let valor):
            try encode(valor, forKey: chave)
        }
    }
}
