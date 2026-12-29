//
//  ReembolsoDaViagem.swift
//  SoftSpend
//
//  "A reembolsar" de uma viagem: quanto a pessoa logada lançou como "Do
//  próprio bolso". Na viagem compartilhada, o gasto lançado por outra conta
//  não entra — nem na soma nem para fazer a linha aparecer. Calculado no
//  aparelho, para valer sem internet e com gasto ainda não enviado; o
//  `a_reembolsar` do servidor não é guardado. Só a conta: sem banco, sem
//  rede e sem log.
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
        /// Lançado por outra conta da viagem compartilhada: não entra na soma
        /// nem faz a linha aparecer.
        let deOutraPessoa: Bool = false
    }

    /// Soma em reais dos meus gastos vivos marcados "do próprio bolso". Sem
    /// nenhum, 0.
    static func total(_ itens: [Item]) -> Decimal {
        itens.reduce(Decimal(0)) { soma, item in
            guard !item.apagado, !item.deOutraPessoa, item.quemPagou == .proprio else { return soma }
            return soma + item.valor
        }
    }

    /// Algum gasto meu, vivo (de dia vivo), tem marca "quem pagou", qualquer
    /// uma. É o que faz a linha "A reembolsar" aparecer: sem marca minha, ela
    /// não existe.
    static func temMarca(_ itens: [Item]) -> Bool {
        itens.contains { !$0.apagado && !$0.deOutraPessoa && $0.quemPagou != nil }
    }

    /// O gasto foi lançado pela conta logada neste aparelho. Sem `lancadoPor`
    /// ou com ele vazio, ainda sem `backendId` só pode ter sido lançado aqui e
    /// conta para qualquer papel; já enviado, é gasto antigo e só conta na
    /// viagem da dona.
    private static func lancadoPorMim(_ gasto: GastosDia, em ciclo: CicloSoftex) -> Bool {
        if let lancadoPor = gasto.lancadoPor, !lancadoPor.isEmpty {
            return lancadoPor == ciclo.userId
        }
        return gasto.backendId == nil || !ciclo.ehConvidado
    }

    /// Os gastos de uma viagem. Gasto apagado, ou de dia apagado, fica de
    /// fora (a mesma regra da soma do `ResumoViagem`); gasto lançado por
    /// outra conta vem marcado em `deOutraPessoa`.
    static func itens(de ciclo: CicloSoftex) -> [Item] {
        (ciclo.dias ?? []).flatMap { dia in
            dia.gastos.map { gasto in
                Item(valor: gasto.valor, quemPagou: gasto.quemPagou,
                     apagado: gasto.deletadoEm != nil || dia.deletadoEm != nil,
                     deOutraPessoa: !lancadoPorMim(gasto, em: ciclo))
            }
        }
    }

    /// Total a reembolsar da viagem.
    static func total(de ciclo: CicloSoftex) -> Decimal {
        total(itens(de: ciclo))
    }
}
