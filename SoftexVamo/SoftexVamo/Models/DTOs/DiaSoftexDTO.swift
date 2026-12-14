//
//  DiaSoftexDTO.swift
//  SoftSpend
//
//  Created by Joao Victor on 14/08/26.
//

import Foundation

nonisolated struct DiaSoftexResponse: Codable, Sendable {
    let id: Int?
    let clientId: String?
    /// Instante antigo do dia. Só vale quando `dataLocal` não vem.
    let data: Date
    /// `"yyyy-MM-dd"`: o dia como data de calendário (`docs/fuso-horario.md`).
    /// Opcional — servidor antigo não devolve.
    let dataLocal: String?
    let saldo: Decimal
    let gastos: [GastosDiaResponse]?

    enum CodingKeys: String, CodingKey {
        case id
        case clientId = "client_id"
        case data
        case dataLocal = "data_local"
        case saldo
        case gastos
    }

    /// O dia: `data_local` quando vem e é legível; senão a regra do servidor
    /// sobre o instante (`DiaCivil.doInstanteDoServidor`). Nunca depende do
    /// fuso do aparelho.
    var diaCivil: DiaCivil {
        dataLocal.flatMap { DiaCivil(texto: $0) } ?? DiaCivil.doInstanteDoServidor(data)
    }

    nonisolated func toDiaSoftex() -> DiaSoftex {
        DiaSoftex(from: self)
    }
}

nonisolated struct DiaLoteRequest: Codable, Sendable {
    let clientId: String?
    /// `…T00:00:00Z` da data: o servidor antigo lê o dia em UTC e acerta.
    let data: Date
    /// `"yyyy-MM-dd"`: o servidor novo grava esta data de calendário.
    let dataLocal: String

    enum CodingKeys: String, CodingKey {
        case clientId = "client_id"
        case data
        case dataLocal = "data_local"
    }

    nonisolated init(clientId: String?, dia: DiaCivil) {
        self.clientId = clientId
        self.data = dia.meiaNoiteUTC
        self.dataLocal = dia.texto
    }

    /// O dia pedido (`dataLocal` sempre preenchido por este app).
    var diaCivil: DiaCivil {
        DiaCivil(texto: dataLocal) ?? DiaCivil.doInstanteDoServidor(data)
    }
}
