//
//  CicloSoftexDTO.swift
//  SoftSpend
//
//  Created by Joao Victor on 14/08/26.
//

import Foundation

nonisolated struct CicloCreateRequest: Codable, Sendable {
    let client_id: String?
    let titulo: String
    let valor_total: Decimal
    let diaria: Decimal
    let periodo: String
    /// Moeda da viagem (ISO 4217).
    var moeda: String = "BRL"
    /// Pessoas da viagem além do dono (`[{"id", "nome"}]`), como o aparelho
    /// guardou. `nil` não manda a chave (o `Codable` sintetizado só a escreve
    /// quando há valor): no `POST` a viagem nasce sem grupo.
    var participantes: JSONLivre? = nil
}

nonisolated struct CicloUpdateRequest: Codable, Sendable {
    let titulo: String
    let valor_total: Decimal
    let diaria: Decimal
    let periodo: String
    /// Moeda da viagem (ISO 4217).
    var moeda: String = "BRL"
    /// Como no `CicloCreateRequest`. No `PUT`, chave ausente faz o servidor
    /// manter a lista que tem: viagem sem grupo no aparelho (servidor antigo,
    /// leitura bloqueada por alteração local) nunca apaga o grupo de lá.
    var participantes: JSONLivre? = nil
}

nonisolated struct CicloResponse: Codable, Sendable {
    let id: Int?
    let clientId: String?
    let valor_total: Decimal
    let gasto_total: Decimal
    let periodo: String
    let diaria: Decimal
    let titulo: String
    let dias: [DiaSoftexResponse]?
    /// `nil` na resposta de servidor que ainda não conhece o campo (a viagem
    /// fica em `"BRL"`).
    var moeda: String? = nil
    /// `ciclos.participantes` como veio (qualquer JSON). `nil` sem grupo ou
    /// na resposta de servidor que ainda não conhece o campo.
    var participantes: JSONLivre? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case clientId = "client_id"
        case valor_total
        case gasto_total
        case periodo
        case diaria
        case titulo
        case dias
        case moeda
        case participantes
    }
}
