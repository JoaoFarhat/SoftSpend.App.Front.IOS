//
//  LimpezaDeDadosMortos.swift
//  SoftexVamo
//

import Foundation
import SwiftData
import os

/// Remove do banco local ciclos, dias e gastos que já foram sincronizados
/// como apagados há mais de 7 dias. Evita acúmulo de registros mortos.
enum LimpezaDeDadosMortos {
    static let prazo: TimeInterval = 7 * 24 * 3600

    private static let logger = Logger(subsystem: "br.com.softspend", category: "SyncManager")

    static func limpar(context: ModelContext, agora: Date = Date()) {
        let limite = agora.addingTimeInterval(-prazo)
        let synced = SyncStatus.synced.rawValue

        do {
            let cicloDesc = FetchDescriptor<CicloSoftex>(
                predicate: #Predicate { $0.deletadoEm != nil && $0.syncStatusRaw == synced }
            )
            let ciclos = (try? context.fetch(cicloDesc)) ?? []
            for ciclo in ciclos where ciclo.deletadoEm ?? Date.distantFuture < limite {
                context.delete(ciclo)
            }

            let diaDesc = FetchDescriptor<DiaSoftex>(
                predicate: #Predicate { $0.deletadoEm != nil && $0.syncStatusRaw == synced }
            )
            let dias = (try? context.fetch(diaDesc)) ?? []
            for dia in dias where dia.deletadoEm ?? Date.distantFuture < limite {
                context.delete(dia)
            }

            let gastoDesc = FetchDescriptor<GastosDia>(
                predicate: #Predicate { $0.deletadoEm != nil && $0.syncStatusRaw == synced }
            )
            let gastos = (try? context.fetch(gastoDesc)) ?? []
            for gasto in gastos where gasto.deletadoEm ?? Date.distantFuture < limite {
                context.delete(gasto)
            }

            try context.save()
            logger.info("limparDadosMortos: cleanup concluido")
        } catch {
            logger.error("limparDadosMortos: \(ErrorManager.identificacaoParaLog(de: error), privacy: .public)")
        }
    }
}
