//
//  LembreteFimDoDia.swift
//  SoftSpend
//

import Foundation

/// Cálculo puro dos lembretes de fim de dia da viagem. Não agenda nada.
nonisolated enum LembreteFimDoDia {
    nonisolated struct LembretePlanejado: Equatable {
        let id: String
        /// Componentes da hora no calendário usado no cálculo (`era` só fora do gregoriano).
        let quando: DateComponents
        let titulo: String
        let corpo: String
    }

    /// Lembretes das noites da viagem que a tela de início mostra, de hoje
    /// até `maxDias` dias da viagem à frente. Hoje só entra antes do horário;
    /// um dia com pelo menos um gasto vivo não recebe lembrete.
    static func planejar(ciclos: [CicloSoftex], userId: String, agora: Date,
                         calendario: Calendar = .current, hora: Int = 20,
                         maxDias: Int = 14) -> [LembretePlanejado] {
        guard !userId.isEmpty, maxDias > 0, (0...23).contains(hora) else { return [] }

        let vivos = ciclos.filter { $0.deletadoEm == nil && $0.userId == userId }
        guard let ciclo = cicloDoInicio(vivos, hoje: agora, calendario: calendario) else { return [] }

        let resumo = ResumoViagem(ciclo: ciclo, hoje: agora, calendario: calendario)
        guard case .durante = resumo.estado else { return [] }

        var diasComGasto = Set<DiaCivil>()
        for dia in ciclo.dias ?? [] where dia.deletadoEm == nil {
            if dia.gastos.contains(where: { $0.deletadoEm == nil }) {
                diasComGasto.insert(dia.diaCivil)
            }
        }

        let hoje = DiaCivil(instante: agora, fuso: calendario.timeZone)
        let cidade = nomeCidade(ciclo.titulo)
        let titulo = "Você não lançou nada hoje em \(cidade)"
        let corpo = "Lance agora para a diária e o relatório ficarem certos."
        var lembretes: [LembretePlanejado] = []
        var gregoriano = Calendar(identifier: .gregorian)
        gregoriano.timeZone = calendario.timeZone

        for dia in resumo.dias.filter({ $0.data >= hoje }).prefix(maxDias) {
            if dia.ehHoje && passouDaHora(agora, hora: hora, calendario: calendario) {
                continue
            }
            if diasComGasto.contains(dia.data) {
                continue
            }

            guard let instante = gregoriano.date(from: DateComponents(
                year: dia.data.ano, month: dia.data.mes, day: dia.data.dia,
                hour: hora, minute: 0
            )) else { continue }
            let extraidos = calendario.dateComponents(
                [.era, .year, .month, .day, .hour, .minute],
                from: instante
            )
            let quando = DateComponents(
                era: calendario.identifier == .gregorian ? nil : extraidos.era,
                year: extraidos.year, month: extraidos.month, day: extraidos.day,
                hour: extraidos.hour, minute: extraidos.minute
            )
            lembretes.append(LembretePlanejado(
                id: "lembrete-\(ciclo.id.uuidString)-\(dia.data.texto)",
                quando: quando,
                titulo: titulo,
                corpo: corpo
            ))
        }
        return lembretes
    }

    /// `true` quando `agora` já passou das `hora`:00 do próprio dia.
    private static func passouDaHora(_ agora: Date, hora: Int, calendario: Calendar) -> Bool {
        var componentes = calendario.dateComponents([.era, .year, .month, .day], from: agora)
        componentes.hour = hora
        componentes.minute = 0
        guard let limite = calendario.date(from: componentes) else { return false }
        return agora > limite
    }
}
