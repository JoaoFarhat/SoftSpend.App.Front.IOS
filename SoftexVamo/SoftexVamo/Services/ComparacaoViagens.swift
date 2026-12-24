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
        /// Soma do que conta contra a diária: a parte do dono nos gastos quando
        /// a viagem tem grupo; o valor inteiro quando não tem.
        let gastoTotal: Decimal
        /// `gastoTotal` ÷ `dias`, com 2 casas (mesma conta de `ValoresViagem.diaria`).
        let mediaPorDia: Decimal
        /// Total por categoria na mesma conta do `gastoTotal`; a soma das
        /// partes bate com ele.
        let porCategoria: [Categoria: Decimal]
        /// Dias que passaram da diária (o `diasEstourados` do `ResumoViagem`).
        let diasAcimaDaDiaria: Int
        /// A data de calendário do último dia da viagem.
        let fim: DiaCivil
    }

    /// Viagens encerradas para comparar: sem `deletadoEm`, próprias (a viagem
    /// de convidado mistura gastos de outras contas), com estado `.encerrada`
    /// no `ResumoViagem` e com ao menos um gasto vivo. Ordenadas da que
    /// terminou por último para a mais antiga, no máximo 10. O `calendario`
    /// (fuso de quem chama, sem padrão) só acha a data de `hoje`.
    static func comparar(_ ciclos: [CicloSoftex], hoje: Date,
                         calendario: Calendar) -> [ViagemComparada] {
        let viagens = ciclos.compactMap { ciclo -> ViagemComparada? in
            guard ciclo.deletadoEm == nil, !ciclo.ehConvidado else { return nil }
            let resumo = ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: calendario)
            guard resumo.estado == .encerrada, let fim = resumo.dias.last?.data else { return nil }

            // Mesmos gastos que o `ResumoViagem` soma: dos dias vivos, só os
            // não apagados. A parte do dono vem da mesma função que monta o
            // `DiaResumo.gasto`, então a soma de `porCategoria` dá `gastoTotal`.
            var gastosVivos: [GastosDia] = []
            for dia in ciclo.dias ?? [] where dia.deletadoEm == nil {
                gastosVivos.append(contentsOf: dia.gastos.filter { $0.deletadoEm == nil })
            }
            guard !gastosVivos.isEmpty else { return nil }

            let partePorGasto = parteDoDonoPorGasto(participantes: ciclo.participantes, gastos: gastosVivos.map {
                AcertoDaViagem.Gasto(id: $0.id, titulo: $0.titulo, valor: $0.valor, divisao: $0.divisao)
            })
            var porCategoria: [Categoria: Decimal] = [:]
            for gasto in gastosVivos {
                porCategoria[gasto.categoria, default: 0] += partePorGasto[gasto.id] ?? gasto.valor
            }
            let gastoTotal = resumo.dias.reduce(Decimal(0)) { $0 + $1.gasto }

            return ViagemComparada(
                cicloId: ciclo.id, titulo: ciclo.titulo,
                dias: resumo.dias.count, gastoTotal: gastoTotal,
                mediaPorDia: ValoresViagem.diaria(total: gastoTotal, dias: resumo.dias.count),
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

    /// Sugestão a partir dos ciclos locais, com a mesma leitura da tela
    /// "Comparar viagens": antes de comparar, saem as viagens encerradas
    /// incompletas no aparelho (`viagemIncompletaParaComparacao`).
    static func sugestaoDiaria(ciclos: [CicloSoftex], hoje: Date,
                               calendario: Calendar) -> Decimal? {
        let completas = ciclos.filter {
            !viagemIncompletaParaComparacao($0, hoje: hoje, calendario: calendario)
        }
        return sugestaoDiaria(comparar(completas, hoje: hoje, calendario: calendario))
    }

    /// Viagem encerrada cuja soma dos gastos vivos no aparelho não bate com
    /// o `gasto_total` gravado fica fora da comparação: a leitura local está
    /// incompleta e a média calculada com ela não é a da viagem. A soma é a do
    /// `ResumoViagem` — gastos não apagados de dias não apagados. Gasto local
    /// ainda não enviado já entrou no `gasto_total`, então não vira divergência.
    static func viagemIncompletaParaComparacao(_ ciclo: CicloSoftex, hoje: Date,
                                               calendario: Calendar) -> Bool {
        guard ciclo.deletadoEm == nil else { return false }
        let resumo = ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: calendario)
        guard resumo.estado == .encerrada else { return false }
        return resumo.gastoTotal != ciclo.gasto_total
    }
}
