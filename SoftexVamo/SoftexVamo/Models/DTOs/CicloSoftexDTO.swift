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
}

nonisolated struct CicloUpdateRequest: Codable, Sendable {
    let titulo: String
    let valor_total: Decimal
    let diaria: Decimal
    let periodo: String
    /// Moeda da viagem (ISO 4217).
    var moeda: String = "BRL"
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
    }
}
