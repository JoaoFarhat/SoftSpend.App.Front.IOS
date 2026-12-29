//
//  QuemPagouNaTela.swift
//  SoftSpend
//
//  Textos do "Quem pagou" e da linha "A reembolsar" (iguais aos do
//  Android). Só texto: sem banco, sem rede e sem log — título, valor e marca
//  nunca vão para o Console.
//

import Foundation
import CoreGraphics

nonisolated enum QuemPagouNaTela {
    /// As opções do menu, nesta ordem; `nil` = "Não informado" (o padrão).
    static let opcoes: [QuemPagou?] = [nil, .proprio, .empresa, .adiantamento]

    static let tituloCampo = "Quem pagou"
    static let ajuda = "Só o que você pagou do próprio bolso entra no total a reembolsar."
    /// Alvo de toque mínimo do campo.
    static let alvoToque: CGFloat = 44

    static func rotulo(_ marca: QuemPagou?) -> String {
        marca?.rotulo ?? QuemPagou.rotuloNaoInformado
    }

    /// "Quem pagou, Do próprio bolso" (VoiceOver).
    static func rotuloAcessivel(_ marca: QuemPagou?) -> String {
        "\(tituloCampo), \(rotulo(marca))"
    }

    /// "Pago: Do próprio bolso" no detalhe do gasto; sem marca, nenhuma linha.
    static func textoDetalhe(_ marca: QuemPagou?) -> String? {
        marca.map { "Pago: \($0.rotulo)" }
    }

    /// "A reembolsar: R$ 123,45" no topo do detalhe da viagem, só quando algum
    /// gasto meu, vivo, tem marca. Com marca mas sem "Do próprio bolso", R$ 0,00.
    static func textoReembolso(_ itens: [ReembolsoDaViagem.Item]) -> String? {
        guard ReembolsoDaViagem.temMarca(itens) else { return nil }
        return "A reembolsar: \(formatarBRL(ReembolsoDaViagem.total(itens)))"
    }
}
