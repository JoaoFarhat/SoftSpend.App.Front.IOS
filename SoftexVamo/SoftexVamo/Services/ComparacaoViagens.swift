//
//  ComparacaoViagens.swift
//  SoftexVamo
//

import Foundation

/// Base da tela "Comparar viagens" e da sugestão de valor por dia da próxima
/// viagem: resume as viagens já encerradas montando um `ResumoViagem` de cada
/// uma — só cálculo sobre os dados que já estão no aparelho, sem servidor.
nonisolated enum ComparacaoViagens {
    /// Uma viagem encerrada já resumida para a comparação.
    nonisolated struct ViagemComparada: Equatable, Sendable {
        let cicloId: UUID
        let titulo: String
        /// Dias de viagem, inclusive os sem gasto (dia sem gasto conta).
        let dias: Int
        /// Soma dos gastos não apagados dos dias não apagados.
        let gastoTotal: Decimal
        /// `gastoTotal` ÷ `dias`, com 2 casas (mesma conta de `ValoresViagem.diaria`).
        let mediaPorDia: Decimal
        /// Total por categoria; a soma das partes bate com `gastoTotal`.
        let porCategoria: [Categoria: Decimal]
        /// Dias que passaram da diária (o `diasEstourados` do `ResumoViagem`).
        let diasAcimaDaDiaria: Int
        /// A data de calendário do último dia da viagem.
        let fim: DiaCivil
    }

    /// Viagens encerradas para comparar: sem `deletadoEm`, com estado
    /// `.encerrada` no `ResumoViagem` e com ao menos um gasto vivo. Ordenadas
    /// da que terminou por último para a mais antiga, no máximo 10. O
    /// `calendario` (fuso de quem chama, sem padrão) só acha a data de `hoje`.
    static func comparar(_ ciclos: [CicloSoftex], hoje: Date,
                         calendario: Calendar) -> [ViagemComparada] {
        let viagens = ciclos.compactMap { ciclo -> ViagemComparada? in
            guard ciclo.deletadoEm == nil else { return nil }
            let resumo = ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: calendario)
            guard resumo.estado == .encerrada, let fim = resumo.dias.last?.data else { return nil }

            // Mesmos gastos que o `ResumoViagem` soma: dos dias vivos, só os
            // não apagados — por isso a soma de `porCategoria` dá `gastoTotal`.
            var porCategoria: [Categoria: Decimal] = [:]
            for dia in ciclo.dias ?? [] where dia.deletadoEm == nil {
                for gasto in dia.gastos where gasto.deletadoEm == nil {
                    porCategoria[gasto.categoria, default: 0] += gasto.valor
                }
            }
            guard !porCategoria.isEmpty else { return nil }

            return ViagemComparada(
                cicloId: ciclo.id, titulo: ciclo.titulo,
                dias: resumo.dias.count, gastoTotal: resumo.gastoTotal,
                mediaPorDia: ValoresViagem.diaria(total: resumo.gastoTotal, dias: resumo.dias.count),
                porCategoria: porCategoria,
                diasAcimaDaDiaria: resumo.diasEstourados,
                fim: fim)
        }
        return Array(viagens.sorted {
            if $0.fim != $1.fim { return $0.fim > $1.fim }
            return $0.cicloId.uuidString.lowercased() < $1.cicloId.uuidString.lowercased()
        }.prefix(10))
    }

    /// Diária sugerida para a próxima viagem: mediana da `mediaPorDia` das
    /// até 5 primeiras viagens da lista (as mais recentes, na ordem de
    /// `comparar`), arredondada para cima ao múltiplo de R$ 5. `nil` com
    /// menos de 2 viagens — uma só não é base de comparação.
    static func sugestaoDiaria(_ viagens: [ViagemComparada]) -> Decimal? {
        let medias = viagens.prefix(5).map(\.mediaPorDia).sorted()
        guard medias.count >= 2 else { return nil }
        let meio = medias.count / 2
        let mediana = medias.count.isMultiple(of: 2)
            ? (medias[meio - 1] + medias[meio]) / 2
            : medias[meio]
        var quociente = mediana / 5
        var multiplos = Decimal()
        NSDecimalRound(&multiplos, &quociente, 0, .up)
        return multiplos * 5
    }
}
