//
//  QuemPagouEnum.swift
//  SoftSpend
//
//  Quem pagou o gasto (chave `pago_por` do gasto no servidor, desde 21/12;
//  contrato em `docs/quem-pagou.md` do servidor). Não confundir com o
//  `pago_por` de dentro da `divisao`, que diz qual participante pagou.
//

import Foundation

/// A marca de pagamento do gasto. O `rawValue` é o texto cru do servidor; o
/// servidor recusa com 422 qualquer outro valor. Sem marca (`nil`, `null` ou
/// chave ausente) é "não informado".
nonisolated enum QuemPagou: String, Codable, CaseIterable, Sendable {
    case proprio = "PROPRIO"
    case empresa = "EMPRESA"
    case adiantamento = "ADIANTAMENTO"

    /// O mesmo texto do relatório.
    var rotulo: String {
        switch self {
        case .proprio: return "Do próprio bolso"
        case .empresa: return "Cartão da empresa"
        case .adiantamento: return "Adiantamento"
        }
    }

    /// Rótulo de quando não há marca.
    static let rotuloNaoInformado = "Não informado"

    /// Lê o texto do servidor (ou o guardado no aparelho). Valor que esta
    /// versão não conhece vira `nil` ("não informado"), sem derrubar a leitura.
    init?(texto: String?) {
        guard let texto, let marca = QuemPagou(rawValue: texto) else { return nil }
        self = marca
    }
}

/// O que a criação ou a edição de um gasto faz com a marca "quem pagou"
/// (`CiclosViewModel.createNewGasto`/`editGasto`), no molde do `MoedaDoGasto`.
nonisolated enum MudancaNoQuemPagou: Equatable, Sendable {
    /// A pessoa não mexeu: `pagoPor` e `pagoPorMexido` ficam como estão (o
    /// `PUT` não manda a chave e o servidor mantém a marca dele). É o padrão
    /// — quem não conhece a marca não pode apagar a posta em outro aparelho.
    case manter
    /// A pessoa escolheu esta marca (`nil` = voltou a "não informado"). Liga
    /// `pagoPorMexido`, mesmo que a marca seja a mesma de antes: o próximo
    /// `PUT` leva a chave (`null` quando `nil`).
    case definir(QuemPagou?)

    func aplicar(em gasto: GastosDia) {
        switch self {
        case .manter:
            return
        case .definir(let marca):
            gasto.pagoPor = marca?.rawValue
            gasto.pagoPorMexido = true
        }
    }
}
