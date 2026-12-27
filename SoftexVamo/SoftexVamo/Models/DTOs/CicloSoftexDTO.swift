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
    /// Hora em que a viagem foi criada no aparelho (`CicloSoftex.criadoEm`).
    /// Só no `POST` (o `CicloUpdateRequest` não tem o campo); `nil` não
    /// manda a chave. O `encoder()` do `DatasDaAPI` manda ISO 8601 UTC.
    var criado_em: Date? = nil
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
    /// `ciclos.participantes` como veio (qualquer JSON), em três estados:
    /// `nulo` sem grupo, `ausente` na resposta de servidor que não conhece o
    /// campo — aí o aparelho mantém o grupo que tem
    /// (`CicloSoftex.participantesAusentesNaResposta`).
    var participantes: CampoDaResposta<JSONLivre> = .ausente
    /// Viagem compartilhada: `"dono"` ou `"convidado"`, de quem pediu. `nil`
    /// na resposta de servidor que não conhece o campo (a viagem é do dono).
    var papel: String? = nil
    /// `membros` como veio (dono primeiro, depois os convidados). `nulo` e
    /// `ausente` querem dizer "não carregado aqui" (resumo sem
    /// `compartilhadas=true`, servidor antigo): o aparelho mantém o que tem.
    /// Nunca se mistura com `participantes` (o grupo "Dividir com amigos").
    var membros: CampoDaResposta<JSONLivre> = .ausente
    /// Hora em que a viagem foi criada (`docs/hora-do-gasto.md` do servidor).
    /// Ausente, nula ou ilegível vira `nil` (o aparelho fica com a que tem).
    var criado_em: Date? = nil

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
        case papel
        case membros
        case criado_em
    }
}

nonisolated extension CicloResponse {
    /// Decodificação própria (numa extensão, para manter o init membro a
    /// membro) só por causa dos `participantes`, que separam chave ausente
    /// de `null`. O resto lê como o `Codable` sintetizado lia.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId)
        valor_total = try c.decode(Decimal.self, forKey: .valor_total)
        gasto_total = try c.decode(Decimal.self, forKey: .gasto_total)
        periodo = try c.decode(String.self, forKey: .periodo)
        diaria = try c.decode(Decimal.self, forKey: .diaria)
        titulo = try c.decode(String.self, forKey: .titulo)
        dias = try c.decodeIfPresent([DiaSoftexResponse].self, forKey: .dias)
        moeda = try c.decodeIfPresent(String.self, forKey: .moeda)
        participantes = c.campoDaResposta(forKey: .participantes)
        // Valor que não é texto não derruba a leitura: vira "sem papel" (dono).
        papel = (try? c.decodeIfPresent(String.self, forKey: .papel)) ?? nil
        membros = c.campoDaResposta(forKey: .membros)
        criado_em = c.dataFlexivel(forKey: .criado_em)
    }

    /// Escreve como veio: `participantes` ausente fica sem a chave.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(clientId, forKey: .clientId)
        try c.encode(valor_total, forKey: .valor_total)
        try c.encode(gasto_total, forKey: .gasto_total)
        try c.encode(periodo, forKey: .periodo)
        try c.encode(diaria, forKey: .diaria)
        try c.encode(titulo, forKey: .titulo)
        try c.encodeIfPresent(dias, forKey: .dias)
        try c.encodeIfPresent(moeda, forKey: .moeda)
        try c.codificarCampo(participantes, forKey: .participantes)
        try c.encodeIfPresent(papel, forKey: .papel)
        try c.codificarCampo(membros, forKey: .membros)
        try c.encodeIfPresent(criado_em, forKey: .criado_em)
    }
}
