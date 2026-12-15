//
//  LembreteFimDoDia.swift
//  SoftSpend
//

import Foundation

/// Cálculo puro dos lembretes de fim de dia da viagem. Não agenda nada.
nonisolated enum LembreteFimDoDia {
    nonisolated struct LembretePlanejado: Equatable {
        let id: String
        /// Ano, mês, dia, hora e minuto no calendário usado no cálculo.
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

        var diasComGasto = Set<Date>()
        for dia in ciclo.dias ?? [] where dia.deletadoEm == nil {
            if dia.gastos.contains(where: { $0.deletadoEm == nil }) {
                diasComGasto.insert(calendario.startOfDay(for: dia.data))
            }
        }

        let hoje = calendario.startOfDay(for: agora)
        let cidade = nomeCidade(ciclo.titulo)
        let titulo = "Você não lançou nada hoje em \(cidade)"
        let corpo = "Lance agora para a diária e o relatório ficarem certos."
        var lembretes: [LembretePlanejado] = []

        for dia in resumo.dias.filter({ $0.data >= hoje }).prefix(maxDias) {
            if dia.ehHoje && passouDaHora(agora, hora: hora, calendario: calendario) {
                continue
            }
            if diasComGasto.contains(dia.data) {
                continue
            }

            var quando = calendario.dateComponents([.year, .month, .day], from: dia.data)
            quando.hour = hora
            quando.minute = 0
            lembretes.append(LembretePlanejado(
                id: "lembrete-\(ciclo.id.uuidString)-\(dataGregoriana(de: dia.data, calendario: calendario))",
                quando: quando,
                titulo: titulo,
                corpo: corpo
            ))
        }
        return lembretes
    }

    /// `true` quando `agora` já passou das `hora`:00 do próprio dia.
    private static func passouDaHora(_ agora: Date, hora: Int, calendario: Calendar) -> Bool {
        var componentes = calendario.dateComponents([.year, .month, .day], from: agora)
        componentes.hour = hora
        componentes.minute = 0
        guard let limite = calendario.date(from: componentes) else { return false }
        return agora > limite
    }

    /// `"yyyy-MM-dd"` no calendário gregoriano, no fuso do calendário do
    /// cálculo — a parte da data do identificador não muda com o calendário
    /// do aparelho.
    private static func dataGregoriana(de data: Date, calendario: Calendar) -> String {
        var gregoriano = Calendar(identifier: .gregorian)
        gregoriano.timeZone = calendario.timeZone
        let c = gregoriano.dateComponents([.year, .month, .day], from: data)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
