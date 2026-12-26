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

    /// Viagens vivas do usuário, lidas direto do banco local. Mantém a falha
    /// como lista vazia para o registro do Apple Pay, que trata "não leu" como
    /// "não há viagem aberta" e guarda a compra na fila em vez de perdê-la.
    static func vivos(userId: String, em contexto: ModelContext) -> [CicloSoftex] {
        (try? vivosOuErro(userId: userId, em: contexto)) ?? []
    }

    /// Mesma leitura de `vivos`, mas com o erro do banco: a folha "sem viagem"
    /// precisa distinguir "não consegui ler" de "não existe viagem para a data".
    static func vivosOuErro(userId: String, em contexto: ModelContext) throws -> [CicloSoftex] {
        try contexto.fetch(descritorVivos(userId: userId))
    }

    /// Uma viagem pelo id local, com o erro do banco. Telas que abrem para uma
    /// viagem só (como "Convidar") leem assim em vez de confiar na lista
    /// paginada do `CiclosViewModel`.
    static func comIdOuErro(id: UUID, em contexto: ModelContext) throws -> CicloSoftex? {
        let descriptor = FetchDescriptor<CicloSoftex>(predicate: #Predicate { $0.id == id })
        return try contexto.fetch(descriptor).first
    }
}
