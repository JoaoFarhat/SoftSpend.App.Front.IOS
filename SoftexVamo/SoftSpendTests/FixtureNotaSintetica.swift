import Foundation

/// Fixture sintética de leitura de nota (`docs/leitura-local-notas.md` §6).
/// Os `trechos` preservam o formato bruto do OCR para o contrato comum com o
/// Android; `linhas` é a entrada já agrupada da camada 2, que esta medida de
/// valor testa sem depender da T1.
struct FixtureNotaSintetica: Decodable {
    struct Trecho: Decodable, Equatable {
        var texto: String
        var x: Double
        var y: Double
        var largura: Double
        var altura: Double
    }

    struct Gabarito: Decodable {
        var valor: String
        var data: String?
        var loja_contem: String?

        var valorDecimal: Decimal? {
            Decimal(string: valor)
        }
    }

    var nome: String
    var cobre: String?
    var trechos: [Trecho]
    var linhas: [String]
    var gabarito: Gabarito
}

enum ErroFixtureNotaSintetica: Error {
    case fixturesNaoEncontradas
}

private final class MarcadorFixtureNotaSintetica {}

enum CarregadorNotasSinteticas {

    /// Lê as fixtures copiadas para o bundle de testes. Como o Xcode pode
    /// copiar recursos soltos ou preservar pastas conforme o projeto, a busca
    /// é recursiva e limitada ao prefixo `nota-`; se elas não forem copiadas,
    /// o fallback é a pasta fonte (válida na máquina que compila o teste).
    static func carregar() throws -> [FixtureNotaSintetica] {
        let urls = try urlsDasFixtures()
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        return try urls.map { url in
            let dados = try Data(contentsOf: url)
            return try JSONDecoder().decode(FixtureNotaSintetica.self, from: dados)
        }
    }

    private static func urlsDasFixtures() throws -> [URL] {
        if let raiz = Bundle(for: MarcadorFixtureNotaSintetica.self).resourceURL {
            let noBundle = arquivosDeFixtures(em: raiz)
            if !noBundle.isEmpty { return noBundle }
        }

        let pastaDosTestes = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let pastaFonte = pastaDosTestes
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("NotasSinteticas", isDirectory: true)
        let naFonte = arquivosDeFixtures(em: pastaFonte)
        guard !naFonte.isEmpty else { throw ErroFixtureNotaSintetica.fixturesNaoEncontradas }
        return naFonte
    }

    private static func arquivosDeFixtures(em raiz: URL) -> [URL] {
        guard let enumerador = FileManager.default.enumerator(
            at: raiz, includingPropertiesForKeys: nil
        ) else { return [] }

        return enumerador.allObjects.compactMap { $0 as? URL }.filter {
            $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("nota-")
        }
    }
}
