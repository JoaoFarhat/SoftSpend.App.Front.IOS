//
//  HoraDoServidor.swift
//  SoftSpend
//

import Foundation

/// Hora de criação do gasto e da viagem lida do servidor
/// (`docs/hora-do-gasto.md` do servidor, §2 e §5, decisões 3 e 6).
///
/// O `criadoEm` do aparelho nasce na hora do lançamento; uma cópia montada a
/// partir da leitura (outro aparelho, reinstalação) nascia com a hora da
/// leitura. Fica sempre a **mais antiga** das duas: a do servidor corrige a
/// cópia lida depois, mas nunca empurra para a frente a hora de um gasto
/// lançado aqui (relógio do servidor adiantado, resposta de um `POST`
/// repetido). Sem a hora do servidor (servidor antigo, campo nulo ou
/// ilegível), fica a do aparelho.
nonisolated enum HoraDoServidor {
    static func menor(_ local: Date, _ servidor: Date?) -> Date {
        guard let servidor else { return local }
        return min(local, servidor)
    }
}
