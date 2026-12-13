//
//  CiclosLocais.swift
//  SoftSpend
//
//  Consultas locais de viagens compartilhadas pelas telas e serviços.
//

import Foundation
import SwiftData

/// Leituras locais de `CicloSoftex` usadas fora da lista paginada do
/// `CiclosViewModel`.
enum CiclosLocais {
    static func descritorVivos(userId: String) -> FetchDescriptor<CicloSoftex> {
        FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.userId == userId && $0.deletadoEm == nil }
        )
    }

    /// Viagens vivas do usuário, lidas direto do banco local.
    static func vivos(userId: String, em contexto: ModelContext) -> [CicloSoftex] {
        (try? contexto.fetch(descritorVivos(userId: userId))) ?? []
    }
}
