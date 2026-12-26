//
//  ReembolsoDaViagem.swift
//  SoftSpend
//
//  "A reembolsar" de uma viagem: quanto a pessoa pagou do próprio bolso.
//  Calculado no aparelho, para valer sem internet e com gasto ainda não
//  enviado; o `a_reembolsar` do servidor não é guardado. Só a conta: sem
//  banco, sem rede e sem log.
//

import Foundation

nonisolated enum ReembolsoDaViagem {
    /// O que a conta precisa de um gasto.
    struct Item: Equatable, Sendable {
        /// Em reais (o `GastosDia.valor`), nunca o `valorOriginal`.
        let valor: Decimal
        let quemPagou: QuemPagou?
        /// O gasto ou o dia dele tem `deletadoEm`.
        let apagado: Bool
    }

    /// Soma em reais dos gastos vivos marcados "do próprio bolso". Sem
    /// nenhum, 0.
    static func total(_ itens: [Item]) -> Decimal {
        itens.reduce(Decimal(0)) { soma, item in
            guard !item.apagado, item.quemPagou == .proprio else { return soma }
            return soma + item.valor
        }
    }

    /// Algum gasto vivo (de dia vivo) tem marca "quem pagou", qualquer uma.
    /// É o que faz a linha "A reembolsar" aparecer: sem marca, ela não existe.
    static func temMarca(_ itens: [Item]) -> Bool {
        itens.contains { !$0.apagado && $0.quemPagou != nil }
    }

    /// Os gastos de uma viagem. Gasto apagado, ou de dia apagado, fica de
    /// fora (a mesma regra da soma do `ResumoViagem`).
    static func itens(de ciclo: CicloSoftex) -> [Item] {
        (ciclo.dias ?? []).flatMap { dia in
            dia.gastos.map { gasto in
                Item(valor: gasto.valor, quemPagou: gasto.quemPagou,
                     apagado: gasto.deletadoEm != nil || dia.deletadoEm != nil)
            }
        }
    }

    /// Total a reembolsar da viagem.
    static func total(de ciclo: CicloSoftex) -> Decimal {
        total(itens(de: ciclo))
    }
}
