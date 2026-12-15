//
//  MoedaNaTela.swift
//  SoftexVamo
//
//  Textos da moeda e da cotação nas telas (lançar, editar, linha e detalhe
//  do gasto). A conta fica no `GastoEmMoeda`.
//

import Foundation

nonisolated enum MoedaNaTela {
    static let real = "BRL"

    /// Regra 6 do plano: a cotação sugerida não é a do cartão.
    static let avisoCotacao = "Cotação do Banco Central, sem IOF; ajuste se quiser."

    /// Casas da cotação, as mesmas que o servidor guarda.
    static let casasCotacao: Int16 = 6

    /// Código da moeda que a tela aceita: o da lista do `GastoEmMoeda`,
    /// normalizado; fora dela, Real.
    static func codigoValido(_ codigo: String?) -> String {
        GastoEmMoeda.moeda(codigo: codigo)?.codigo ?? real
    }

    /// "Euro (€)" no seletor.
    static func rotulo(_ moeda: GastoEmMoeda.Moeda) -> String {
        "\(moeda.nome) (\(moeda.simbolo))"
    }

    /// Cotação digitada: "6,21", "6.21" ou "6,123456" → `Decimal` com até 6
    /// casas (meio para cima). Vazia, ilegível, zero ou negativa = `nil`.
    static func lerCotacao(_ texto: String) -> Decimal? {
        var s = texto.filter { !$0.isWhitespace }
        guard !s.isEmpty else { return nil }
        if s.contains(",") {
            // pt-BR: o ponto só pode ser de milhar.
            s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        }
        guard s.range(of: #"^[0-9]*\.?[0-9]*$"#, options: .regularExpression) != nil,
              s.contains(where: \.isNumber),
              var valor = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        var arredondado = Decimal()
        NSDecimalRound(&arredondado, &valor, Int(casasCotacao), .plain)
        return arredondado > 0 ? arredondado : nil
    }

    /// 6.21 → "6,21"; 6.123456 → "6,123456" (sem zeros à direita, sem milhar,
    /// para o texto voltar igual pelo `lerCotacao`).
    static func textoCotacao(_ cotacao: Decimal) -> String {
        let estilo = Decimal.FormatStyle(locale: Locale(identifier: "pt_BR"))
            .precision(.fractionLength(0...Int(casasCotacao)))
            .grouping(.never)
        return cotacao.formatted(estilo)
    }

    /// "€ 12,50 a 6,21" do gasto em outra moeda; `nil` no gasto em reais (ou
    /// com algum dos três dados faltando: a regra é os três ou nenhum).
    static func textoConversao(moeda: String?, valorOriginal: Decimal?, cotacao: Decimal?) -> String? {
        guard let moeda, moeda != real, let valorOriginal, let cotacao, cotacao > 0 else { return nil }
        return GastoEmMoeda.texto(valorOriginal: valorOriginal, cotacao: cotacao, moeda: moeda)
    }

    static func textoConversao(_ gasto: GastosDia) -> String? {
        textoConversao(moeda: gasto.moedaOriginal, valorOriginal: gasto.valorOriginal, cotacao: gasto.cotacao)
    }
}
