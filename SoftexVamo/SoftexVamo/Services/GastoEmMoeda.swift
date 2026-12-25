//
//  GastoEmMoeda.swift
//  SoftexVamo
//
//  Cálculo puro do gasto lançado em outra moeda: conversão para reais,
//  texto da conversão e a última cotação usada em cada moeda.
//

import Foundation

nonisolated enum GastoEmMoeda {
    /// Moeda que o lançamento aceita. `codigo` é ISO 4217; `nome` e `simbolo`
    /// são fixos em pt-BR para não mudarem com o idioma do aparelho.
    nonisolated struct Moeda: Equatable, Hashable, Sendable, Identifiable {
        let codigo: String
        let nome: String
        let simbolo: String

        var id: String { codigo }
    }

    /// O Real mais as 14 moedas recusadas pelo atalho do Apple Pay
    /// (`ValorDaCompra.temMoedaEstrangeira`), na mesma ordem delas.
    static let moedas: [Moeda] = [
        Moeda(codigo: "BRL", nome: "Real", simbolo: "R$"),
        Moeda(codigo: "USD", nome: "Dólar americano", simbolo: "US$"),
        Moeda(codigo: "EUR", nome: "Euro", simbolo: "€"),
        Moeda(codigo: "GBP", nome: "Libra esterlina", simbolo: "£"),
        Moeda(codigo: "JPY", nome: "Iene japonês", simbolo: "¥"),
        Moeda(codigo: "ARS", nome: "Peso argentino", simbolo: "$"),
        Moeda(codigo: "UYU", nome: "Peso uruguaio", simbolo: "$U"),
        Moeda(codigo: "PYG", nome: "Guarani paraguaio", simbolo: "₲"),
        Moeda(codigo: "CLP", nome: "Peso chileno", simbolo: "$"),
        Moeda(codigo: "COP", nome: "Peso colombiano", simbolo: "$"),
        Moeda(codigo: "MXN", nome: "Peso mexicano", simbolo: "MX$"),
        Moeda(codigo: "CAD", nome: "Dólar canadense", simbolo: "CA$"),
        Moeda(codigo: "AUD", nome: "Dólar australiano", simbolo: "AU$"),
        Moeda(codigo: "CHF", nome: "Franco suíço", simbolo: "CHF"),
        Moeda(codigo: "CNY", nome: "Yuan chinês", simbolo: "¥"),
    ]

    private static let prefixoUltimaCotacao = "gastoEmMoeda.ultimaCotacao."

    /// A moeda pelo código ISO, sem diferenciar maiúsculas e aparando espaços.
    static func moeda(codigo: String?) -> Moeda? {
        guard let codigo else { return nil }
        let normalizado = codigo.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return moedas.first { $0.codigo == normalizado }
    }

    /// `valorOriginal × cotacao` em reais, com 2 casas e meio centavo para
    /// cima — a mesma conta que o servidor confere. Tudo é `Decimal`: nenhum
    /// trecho passa por ponto flutuante binário. `nil` quando um dos lados
    /// está vazio, a cotação não é positiva ou a multiplicação estoura o
    /// `Decimal` (produto `NaN`): sem um número válido não há o que mostrar.
    static func converter(valorOriginal: Decimal?, cotacao: Decimal?) -> Decimal? {
        guard let valorOriginal, let cotacao, cotacao > 0 else { return nil }
        let produto = valorOriginal * cotacao
        guard !produto.isNaN else { return nil }
        var produtoMutavel = produto
        var convertido = Decimal()
        NSDecimalRound(&convertido, &produtoMutavel, 2, .plain)
        return convertido.isNaN ? nil : convertido
    }

    /// Resumo da conversão ("€ 12,50 a 6,21"): o valor original sempre com 2
    /// casas e a cotação com até 6 casas, sem zeros à direita, como no
    /// relatório. `nil` para moeda fora da lista.
    static func texto(valorOriginal: Decimal, cotacao: Decimal, moeda codigo: String) -> String? {
        guard let moeda = moeda(codigo: codigo) else { return nil }
        let original = numeroPtBr(valorOriginal, casas: 2...2)
        let taxa = numeroPtBr(cotacao, casas: 0...6)
        return "\(moeda.simbolo) \(original) a \(taxa)"
    }

    /// Última cotação usada na moeda. Valor guardado fora do formato ou não
    /// positivo (inclusive edição manual do defaults) lê como ausente.
    static func ultimaCotacao(moeda codigo: String, em defaults: UserDefaults = .standard) -> Decimal? {
        guard let chave = chaveUltimaCotacao(moeda: codigo),
              let texto = defaults.string(forKey: chave),
              let cotacao = decimalExato(texto),
              cotacao > 0 else { return nil }
        return cotacao
    }

    /// Guarda a cotação usada na moeda, sem passar por ponto flutuante
    /// binário (o defaults recebe uma string decimal). Cotação não positiva
    /// ou moeda fora da lista não sobrescreve a última válida.
    static func gravarUltimaCotacao(_ cotacao: Decimal, moeda codigo: String,
                                    em defaults: UserDefaults = .standard) {
        guard cotacao > 0, let chave = chaveUltimaCotacao(moeda: codigo) else { return }
        defaults.set(NSDecimalNumber(decimal: cotacao).stringValue, forKey: chave)
    }

    /// Apaga todas as últimas cotações lembradas e nada mais. Como a chave
    /// não leva `userId`, a saída de sessão remove todas — inclusive a de uma
    /// moeda que tenha saído da lista ou sido gravada por edição manual.
    static func apagarUltimasCotacoes(em defaults: UserDefaults = .standard) {
        for chave in defaults.dictionaryRepresentation().keys where chave.hasPrefix(prefixoUltimaCotacao) {
            defaults.removeObject(forKey: chave)
        }
    }

    private static func chaveUltimaCotacao(moeda codigo: String) -> String? {
        guard let moeda = moeda(codigo: codigo) else { return nil }
        return prefixoUltimaCotacao + moeda.codigo
    }

    /// `Decimal(string:)` aceita só o começo do texto ("12abc" vira 12); a
    /// leitura do defaults exige o texto inteiro no formato decimal, com a
    /// notação científica que o `NSDecimalNumber.stringValue` pode devolver.
    private static func decimalExato(_ texto: String) -> Decimal? {
        let formato = #"^[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#
        guard texto.range(of: formato, options: .regularExpression) != nil else { return nil }
        return Decimal(string: texto)
    }

    /// Número em pt-BR sem depender do idioma do aparelho. `casas` limita as
    /// casas fracionárias; com um intervalo, zeros à direita não aparecem.
    private static func numeroPtBr(_ valor: Decimal, casas: ClosedRange<Int>) -> String {
        let estilo = Decimal.FormatStyle(locale: Locale(identifier: "pt_BR"))
            .precision(.fractionLength(casas))
        return valor.formatted(estilo)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
