import Foundation

nonisolated enum LeituraNotaJSON {

    private struct Exportacao: Encodable {
        var nome: String
        var cobre: String
        var trechos: [TrechoOCR]
        var linhas: [String]
        var gabarito: Gabarito
    }

    private struct Gabarito: Encodable {
        var valor: String?
        var data: String?
        var lojaContem: String?

        enum CodingKeys: String, CodingKey {
            case valor
            case data
            case lojaContem = "loja_contem"
        }
    }

    static func json(
        nome: String,
        trechos: [TrechoOCR],
        linhas: [String],
        valor: Decimal?,
        data: DiaMesAno?,
        lojaContem: String?
    ) throws -> String {
        let exportacao = Exportacao(
            nome: nome,
            cobre: "nota real capturada no app; revisar o gabarito",
            trechos: trechos,
            linhas: linhas,
            gabarito: Gabarito(
                valor: valor.map(textoDecimal),
                data: data.map(textoData),
                lojaContem: textoNaoVazio(lojaContem)
            )
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let dados = try encoder.encode(exportacao)
        return String(decoding: dados, as: UTF8.self) + "\n"
    }

    static func nomeSugerido(agora: Date = .now) -> String {
        let formatador = DateFormatter()
        formatador.locale = Locale(identifier: "en_US_POSIX")
        formatador.dateFormat = "yyyyMMdd-HHmmss"
        return "nota-\(formatador.string(from: agora))"
    }

    private static func textoDecimal(_ valor: Decimal) -> String {
        let numero = NSDecimalNumber(decimal: valor)
        let formatador = NumberFormatter()
        formatador.locale = Locale(identifier: "en_US_POSIX")
        formatador.numberStyle = .decimal
        formatador.usesGroupingSeparator = false
        formatador.minimumFractionDigits = 2
        formatador.maximumFractionDigits = 2
        return formatador.string(from: numero) ?? numero.stringValue
    }

    private static func textoData(_ data: DiaMesAno) -> String {
        String(format: "%04d-%02d-%02d", data.ano, data.mes, data.dia)
    }

    private static func textoNaoVazio(_ texto: String?) -> String? {
        guard let limpo = texto?.trimmingCharacters(in: .whitespacesAndNewlines),
              !limpo.isEmpty
        else { return nil }
        return limpo
    }
}
