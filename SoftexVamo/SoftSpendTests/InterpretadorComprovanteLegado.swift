import Foundation

/// Cópia congelada do `encontrarValor` anterior à T2, usada só pela medida de
/// regressão. Manter no teste — nunca no app — deixa explícito o que é linha
/// de base e evita que o comportamento antigo volte a ser usado em produção.
/// Até os helpers de texto/valor estão copiados: uma melhoria futura neles não
/// pode mover a régua do passado.
enum InterpretadorComprovanteLegado {

    private static let rotulosDeTotal = [
        "valor total", "total a pagar", "valor pago", "vlr pago",
        "total r$", "total rs", "total"
    ]

    private static let rotulosProibidos = [
        "subtotal", "sub total", "troco", "desconto", "acrescimo",
        "taxa", "gorjeta", "servico", "dinheiro", "recebido"
    ]

    static func encontrarValor(em linhas: [String]) -> Decimal? {
        for rotulo in rotulosDeTotal {
            for (indice, linha) in linhas.enumerated() {
                let normalizada = normalizar(linha)

                guard normalizada.contains(rotulo),
                      rotulosProibidos.allSatisfy({ !normalizada.contains($0) })
                else { continue }

                if let valor = valoresMonetarios(em: linha).max() {
                    return valor
                }

                if indice + 1 < linhas.count,
                   let valor = valoresMonetarios(em: linhas[indice + 1]).max() {
                    return valor
                }
            }
        }

        return linhas.flatMap { valoresMonetarios(em: $0) }.max()
    }

    private static func valoresMonetarios(em linha: String) -> [Decimal] {
        let padrao = #"(?<![\d.,/])(?:\d{1,3}(?:\.\d{3})+,\d{2}|\d+,\d{2}|\d+\.\d{2})(?!\d|[.,/]\d)"#

        guard let regex = try? NSRegularExpression(pattern: padrao) else { return [] }

        let range = NSRange(linha.startIndex..., in: linha)
        return regex.matches(in: linha, range: range).compactMap { match in
            guard let faixa = Range(match.range, in: linha) else { return nil }

            var texto = String(linha[faixa])

            if texto.contains(",") {
                texto = texto.replacingOccurrences(of: ".", with: "")
                texto = texto.replacingOccurrences(of: ",", with: ".")
            }

            guard let valor = Decimal(string: texto), valor > 0 else { return nil }
            return valor
        }
    }

    private static func normalizar(_ texto: String) -> String {
        texto.folding(options: [.diacriticInsensitive, .caseInsensitive],
                      locale: Locale(identifier: "pt_BR"))
    }
}
