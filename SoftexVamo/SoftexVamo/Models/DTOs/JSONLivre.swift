//
//  JSONLivre.swift
//  SoftSpend
//
//  Qualquer valor JSON, lido e reenviado sem perder nada. Usado nos campos
//  que o aparelho guarda como texto e devolve ao servidor como veio:
//  `ciclos.participantes` e `gastos.divisao` (V4 do banco local).
//

import Foundation

/// Valor JSON qualquer. O app guarda `participantes` e `divisao` como o
/// servidor os mandou, mesmo numa forma que esta versão ainda não entende
/// (campo novo vindo de outro aparelho): ler tipado e regravar perderia o
/// que não coube no tipo, e o `PUT` seguinte apagaria no servidor.
nonisolated enum JSONLivre: Codable, Equatable, Sendable {
    case nulo
    case booleano(Bool)
    case numero(Decimal)
    case texto(String)
    case lista([JSONLivre])
    case objeto([String: JSONLivre])

    nonisolated private struct Chave: CodingKey {
        var stringValue: String
        init(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        if let objeto = try? decoder.container(keyedBy: Chave.self) {
            var lidos: [String: JSONLivre] = [:]
            for chave in objeto.allKeys {
                lidos[chave.stringValue] = try objeto.decode(JSONLivre.self, forKey: chave)
            }
            self = .objeto(lidos)
            return
        }
        if var lista = try? decoder.unkeyedContainer() {
            var itens: [JSONLivre] = []
            while !lista.isAtEnd {
                itens.append(try lista.decode(JSONLivre.self))
            }
            self = .lista(itens)
            return
        }
        let valor = try decoder.singleValueContainer()
        if valor.decodeNil() {
            self = .nulo
        } else if let booleano = try? valor.decode(Bool.self) {
            // Antes do número: o decodificador recusa `Bool` vindo de número,
            // então `1` não vira `true`.
            self = .booleano(booleano)
        } else if let numero = try? valor.decode(Decimal.self) {
            self = .numero(numero)
        } else {
            self = .texto(try valor.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .nulo:
            var c = encoder.singleValueContainer()
            try c.encodeNil()
        case .booleano(let b):
            var c = encoder.singleValueContainer()
            try c.encode(b)
        case .numero(let n):
            var c = encoder.singleValueContainer()
            try c.encode(n)
        case .texto(let t):
            var c = encoder.singleValueContainer()
            try c.encode(t)
        case .lista(let itens):
            var c = encoder.unkeyedContainer()
            for item in itens { try c.encode(item) }
        case .objeto(let campos):
            var c = encoder.container(keyedBy: Chave.self)
            for (nome, valor) in campos {
                try c.encode(valor, forKey: Chave(stringValue: nome))
            }
        }
    }
}

nonisolated extension JSONLivre {
    /// Texto que o banco local guarda (chaves em ordem, para o mesmo valor
    /// dar sempre o mesmo texto).
    var textoJSON: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let dados = try? encoder.encode(self) else { return nil }
        return String(decoding: dados, as: UTF8.self)
    }

    /// Lê o texto guardado no banco. `nil` sem texto ou com texto que não é
    /// JSON (o app só grava pelo `textoJSON`, então não deveria acontecer).
    init?(textoJSON: String?) {
        guard let textoJSON,
              let lido = try? JSONDecoder().decode(JSONLivre.self, from: Data(textoJSON.utf8)) else {
            return nil
        }
        self = lido
    }

    /// Texto para o banco a partir de um valor tipado (`[Participante]`,
    /// `DivisaoDoGasto`). `nil` continua `nil`.
    static func texto<T: Encodable>(de valor: T?) -> String? {
        guard let valor else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let dados = try? encoder.encode(valor) else { return nil }
        return String(decoding: dados, as: UTF8.self)
    }

    /// O texto do banco lido num tipo. `nil` sem texto ou numa forma que o
    /// tipo não entende (o texto guardado continua intacto).
    static func ler<T: Decodable>(_ tipo: T.Type, de texto: String?) -> T? {
        guard let texto else { return nil }
        return try? JSONDecoder().decode(tipo, from: Data(texto.utf8))
    }
}
