import Testing
import Foundation
@testable import SoftSpend

nonisolated func notasReaisEstaoConfiguradas() -> Bool {
    guard let caminho = ProcessInfo.processInfo.environment["SOFTSPEND_NOTAS_DIR"] else { return false }
    return !caminho.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

struct CasoNotaReal {
    var arquivo: String
    var fixture: FixtureNotaSintetica
}

enum ErroNotasReais: LocalizedError {
    case pastaNaoConfigurada
    case pastaIlegivel
    case nenhumaNotaReal
    case fixtureInvalida(String)
    case gabaritoInvalido(String)

    var errorDescription: String? {
        switch self {
        case .pastaNaoConfigurada:
            return "SOFTSPEND_NOTAS_DIR não está configurada."
        case .pastaIlegivel:
            return "A pasta de notas reais não pôde ser lida."
        case .nenhumaNotaReal:
            return "A pasta de notas reais não tem nenhum arquivo .nota-real.json."
        case .fixtureInvalida(let arquivo):
            return "Fixture real inválida: \(arquivo)"
        case .gabaritoInvalido(let arquivo):
            return "Gabarito real ausente ou inválido: \(arquivo)"
        }
    }
}

enum CarregadorNotasReais {

    static func carregar() throws -> [CasoNotaReal] {
        guard let caminho = ProcessInfo.processInfo.environment["SOFTSPEND_NOTAS_DIR"],
              !caminho.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ErroNotasReais.pastaNaoConfigurada }

        return try carregar(de: caminho)
    }

    static func carregar(de caminho: String) throws -> [CasoNotaReal] {
        let pasta = URL(fileURLWithPath: caminho, isDirectory: true)
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: pasta, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasSuffix(".nota-real.json") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            throw ErroNotasReais.pastaIlegivel
        }

        guard !urls.isEmpty else { throw ErroNotasReais.nenhumaNotaReal }
        return try urls.map { try carregarUm($0) }
    }

    private static func carregarUm(_ url: URL) throws -> CasoNotaReal {
        let arquivo = url.lastPathComponent
        var fixture: FixtureNotaSintetica
        do {
            let dados = try Data(contentsOf: url)
            fixture = try JSONDecoder().decode(FixtureNotaSintetica.self, from: dados)
        } catch {
            throw ErroNotasReais.fixtureInvalida(arquivo)
        }

        let trechosValidos = fixture.trechos.allSatisfy {
            !$0.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (0...1).contains($0.x)
                && (0...1).contains($0.y)
                && $0.largura > 0 && $0.largura <= 1
                && $0.altura > 0 && $0.altura <= 1
        }
        guard !fixture.trechos.isEmpty, trechosValidos else {
            throw ErroNotasReais.fixtureInvalida(arquivo)
        }
        func textoValido(_ texto: String?) -> Bool {
            guard let texto else { return false }
            return !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard fixture.gabarito.valorDecimal != nil,
              textoValido(fixture.gabarito.data),
              textoValido(fixture.gabarito.loja_contem) else {
            throw ErroNotasReais.gabaritoInvalido(arquivo)
        }

        fixture.nome = arquivo
        fixture.linhas = AgrupadorDeLinhas.agrupar(fixture.trechos.map {
            TrechoOCR(texto: $0.texto, x: $0.x, y: $0.y, largura: $0.largura, altura: $0.altura)
        })
        return CasoNotaReal(arquivo: arquivo, fixture: fixture)
    }
}

struct MedidaNotasReaisCarregadorTests {

    @Test func carregaSoNotaRealEUsaOsTrechosComoFonteDasLinhas() throws {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pasta) }

        let trechos = [
            TrechoOCR(texto: "45,90", x: 0.75, y: 0.400, largura: 0.12, altura: 0.02),
            TrechoOCR(texto: "TOTAL", x: 0.10, y: 0.401, largura: 0.13, altura: 0.02)
        ]
        let json = try LeituraNotaJSON.json(
            nome: "caso-teste",
            trechos: trechos,
            linhas: ["linha gravada ignorada"],
            valor: Decimal(string: "45.9"),
            data: DiaMesAno(ano: 2026, mes: 7, dia: 20),
            lojaContem: "loja inventada"
        )
        try json.write(
            to: pasta.appendingPathComponent("caso-teste.nota-real.json"),
            atomically: true,
            encoding: .utf8
        )
        try "não entra".write(
            to: pasta.appendingPathComponent("caso-teste.json"),
            atomically: true,
            encoding: .utf8
        )

        let casos = try CarregadorNotasReais.carregar(de: pasta.path)

        #expect(casos.count == 1)
        #expect(casos.first?.arquivo == "caso-teste.nota-real.json")
        #expect(casos.first?.fixture.nome == "caso-teste.nota-real.json")
        #expect(casos.first?.fixture.linhas == ["TOTAL 45,90"])
    }

    @Test func recusaFixtureSemGabaritoDeValor() throws {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pasta) }

        let json = try LeituraNotaJSON.json(
            nome: "caso-teste",
            trechos: [TrechoOCR(texto: "TOTAL", x: 0.1, y: 0.4, largura: 0.13, altura: 0.02)],
            linhas: ["TOTAL"],
            valor: nil,
            data: nil,
            lojaContem: nil
        )
        try json.write(
            to: pasta.appendingPathComponent("caso-teste.nota-real.json"),
            atomically: true,
            encoding: .utf8
        )

        #expect(throws: (any Error).self) {
            try CarregadorNotasReais.carregar(de: pasta.path)
        }
    }

    /// Sem data ou loja no gabarito, a medição desses campos conferiria o
    /// vazio contra o vazio — e o número deixaria de medir a leitura.
    @Test func recusaFixtureComDataOuLojaVazias() throws {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pasta) }
        let arquivo = pasta.appendingPathComponent("caso-teste.nota-real.json")

        func json(data: String, loja: String) -> String {
            """
            {
              "nome": "caso-teste",
              "trechos": [
                {"texto": "TOTAL", "x": 0.1, "y": 0.4, "largura": 0.13, "altura": 0.02}
              ],
              "linhas": ["TOTAL"],
              "gabarito": {"valor": "45.90", "data": "\(data)", "loja_contem": "\(loja)"}
            }
            """
        }

        try json(data: "", loja: "padaria").write(to: arquivo, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) {
            try CarregadorNotasReais.carregar(de: pasta.path)
        }

        try json(data: "2026-07-20", loja: "  ").write(to: arquivo, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) {
            try CarregadorNotasReais.carregar(de: pasta.path)
        }
    }
}

struct MedidaNotasReaisTests {

    @Test(.enabled(if: notasReaisEstaoConfiguradas(), "Defina SOFTSPEND_NOTAS_DIR para medir as notas reais"))
    func medeNotasReaisSemExporTexto() throws {
        let casos = try CarregadorNotasReais.carregar()
        let fixtures = casos.map(\.fixture)

        let valorBase = try MedidaDeAcerto.medirValor(casos: fixtures) {
            InterpretadorComprovanteLegado.encontrarValor(em: $0)
        }
        let valorNovo = try MedidaDeAcerto.medirValor(casos: fixtures) {
            InterpretadorComprovante.encontrarValor(em: $0)
        }
        let dataNova = try MedidaDeAcerto.medirData(casos: fixtures) {
            InterpretadorComprovante.encontrarData(em: $0)
        }
        let lojaNova = try MedidaDeAcerto.medirLoja(casos: fixtures) {
            InterpretadorComprovante.encontrarTitulo(em: $0)
        }

        print(MedidaDeAcerto.resumo(nome: "notas reais linha de base", campo: "valor", resultado: valorBase))
        print(MedidaDeAcerto.resumo(nome: "notas reais nova leitura", campo: "valor", resultado: valorNovo))
        print(MedidaDeAcerto.resumo(nome: "notas reais nova leitura", campo: "data", resultado: dataNova))
        print(MedidaDeAcerto.resumo(nome: "notas reais nova leitura", campo: "loja", resultado: lojaNova))
        imprimirErros(campo: "valor", resultado: valorNovo, casos: casos)
        imprimirErros(campo: "data", resultado: dataNova, casos: casos)
        imprimirErros(campo: "loja", resultado: lojaNova, casos: casos)

        #expect(valorNovo.total == casos.count)
        #expect(valorNovo.errou * 20 <= valorNovo.total)

        for caso in casos {
            let antes = valorBase.statusPorCaso[caso.arquivo]
            let depois = valorNovo.statusPorCaso[caso.arquivo]
            if antes != .errou {
                #expect(depois != .errou, "\(caso.arquivo) passou a errar")
            }
        }
    }

    private func imprimirErros(
        campo: String,
        resultado: ResultadoMedidaDeAcerto,
        casos: [CasoNotaReal]
    ) {
        for caso in casos where resultado.statusPorCaso[caso.arquivo] == .errou {
            print("notas reais — \(campo) errou: \(caso.arquivo)")
        }
    }
}
