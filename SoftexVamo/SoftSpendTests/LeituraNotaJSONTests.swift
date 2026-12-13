import Testing
import Foundation
@testable import SoftSpend

struct LeituraNotaJSONTests {

    @Test func jsonSaiNoContratoDasFixtures() throws {
        let trecho = TrechoOCR(texto: "TOTAL R$ 45,90", x: 0.1, y: 0.3, largura: 0.4, altura: 0.02)
        let json = try LeituraNotaJSON.json(
            nome: "nota-real-teste",
            trechos: [trecho],
            linhas: ["TOTAL R$ 45,90"],
            valor: Decimal(string: "45.9"),
            data: DiaMesAno(ano: 2026, mes: 7, dia: 20),
            lojaContem: "mercado bom dia"
        )

        let dados = try #require(json.data(using: .utf8))
        let fixture = try JSONDecoder().decode(FixtureNotaSintetica.self, from: dados)

        #expect(fixture.nome == "nota-real-teste")
        #expect(fixture.trechos.count == 1)
        #expect(fixture.trechos.first?.texto == "TOTAL R$ 45,90")
        #expect(fixture.linhas == ["TOTAL R$ 45,90"])
        #expect(fixture.gabarito.valor == "45.90")
        #expect(fixture.gabarito.data == "2026-07-20")
        #expect(fixture.gabarito.loja_contem == "mercado bom dia")
    }

    @Test func partesNaoRevisadasDoGabaritoFicamForaDoJson() throws {
        let json = try LeituraNotaJSON.json(
            nome: "nota-real-teste",
            trechos: [],
            linhas: [],
            valor: nil,
            data: nil,
            lojaContem: nil
        )

        let dados = try #require(json.data(using: .utf8))
        let objeto = try #require(JSONSerialization.jsonObject(with: dados) as? [String: Any])
        let gabarito = try #require(objeto["gabarito"] as? [String: Any])

        #expect(!gabarito.keys.contains("valor"))
        #expect(!gabarito.keys.contains("data"))
        #expect(!gabarito.keys.contains("loja_contem"))
    }

    @Test func nomeSugeridoTemFormatoSeguroParaArquivo() {
        let nome = LeituraNotaJSON.nomeSugerido(
            agora: Date(timeIntervalSince1970: 1_781_234_567)
        )

        #expect(nome.range(of: #"^nota-\d{8}-\d{6}$"#, options: .regularExpression) != nil)
    }
}
