import Testing
import Foundation
@testable import SoftSpend

/// Cálculo puro do gasto em outra moeda: a conversão em `Decimal`, o texto da
/// conversão e a última cotação lembrada por moeda.
struct GastoEmMoedaTests {

    private func d(_ texto: String) -> Decimal { Decimal(string: texto)! }

    private func defaultsDeTeste(_ teste: String) throws -> (UserDefaults, String) {
        let nome = "GastoEmMoedaTests-\(teste)-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: nome)), nome)
    }

    @Test func listaTemORealEAs14MoedasDoApplePay() {
        #expect(GastoEmMoeda.moedas.map(\.codigo) == [
            "BRL", "USD", "EUR", "GBP", "JPY", "ARS", "UYU", "PYG",
            "CLP", "COP", "MXN", "CAD", "AUD", "CHF", "CNY",
        ])
        #expect(Set(GastoEmMoeda.moedas.map(\.codigo)).count == 15)
        #expect(GastoEmMoeda.moedas.allSatisfy { !$0.nome.isEmpty && !$0.simbolo.isEmpty })

        #expect(GastoEmMoeda.moeda(codigo: "BRL")?.nome == "Real")
        #expect(GastoEmMoeda.moeda(codigo: " eur ")?.simbolo == "€")
        #expect(GastoEmMoeda.moeda(codigo: "BTC") == nil)
    }

    @Test func converteDozeECinquentaEurosASeiaVinteEUm() {
        #expect(GastoEmMoeda.converter(valorOriginal: d("12.50"), cotacao: d("6.21")) == d("77.63"))
    }

    @Test func meioCentavoArredondaParaCima() {
        // 10 × 0,0005 = 0,005 exatamente: o centavo quebrado sobe.
        #expect(GastoEmMoeda.converter(valorOriginal: d("10"), cotacao: d("0.0005")) == d("0.01"))
        // Sem chegar ao meio centavo, fica para baixo.
        #expect(GastoEmMoeda.converter(valorOriginal: d("10"), cotacao: d("0.00049")) == d("0"))
    }

    @Test func cotacaoZeroVaziaOuNegativaDevolveNil() {
        #expect(GastoEmMoeda.converter(valorOriginal: d("12.50"), cotacao: 0) == nil)
        #expect(GastoEmMoeda.converter(valorOriginal: d("12.50"), cotacao: nil) == nil)
        #expect(GastoEmMoeda.converter(valorOriginal: d("12.50"), cotacao: d("-6.21")) == nil)
        #expect(GastoEmMoeda.converter(valorOriginal: nil, cotacao: d("6.21")) == nil)
    }

    @Test func produtoQueEstouraDecimalViraNilEmVezDeNaN() {
        #expect((Decimal.greatestFiniteMagnitude * 2).isNaN)
        #expect(GastoEmMoeda.converter(
            valorOriginal: Decimal.greatestFiniteMagnitude,
            cotacao: 2
        ) == nil)
    }

    @Test func textoDaConversao() {
        #expect(GastoEmMoeda.texto(valorOriginal: d("12.50"), cotacao: d("6.21"), moeda: "EUR") == "€ 12,50 a 6,21")
        #expect(GastoEmMoeda.texto(valorOriginal: d("1234.5"), cotacao: d("6.123456"), moeda: " eur ") == "€ 1.234,50 a 6,123456")
        #expect(GastoEmMoeda.texto(valorOriginal: d("12.50"), cotacao: d("6"), moeda: "EUR") == "€ 12,50 a 6")
        #expect(GastoEmMoeda.texto(valorOriginal: d("12.50"), cotacao: d("6.21"), moeda: "BTC") == nil)
    }

    @Test func ultimaCotacaoGravaELePorMoeda() throws {
        let (defaults, nome) = try defaultsDeTeste("por-moeda")
        defer { defaults.removePersistentDomain(forName: nome) }

        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == nil)

        GastoEmMoeda.gravarUltimaCotacao(d("6.21"), moeda: "EUR", em: defaults)
        GastoEmMoeda.gravarUltimaCotacao(d("5.4321"), moeda: "USD", em: defaults)

        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == d("6.21"))
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "USD", em: defaults) == d("5.4321"))
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "GBP", em: defaults) == nil)

        // Uma gravação nova substitui só a da mesma moeda; o código aceita
        // minúsculas e espaços, como a busca.
        GastoEmMoeda.gravarUltimaCotacao(d("6.220000"), moeda: " eur ", em: defaults)
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == d("6.22"))
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "USD", em: defaults) == d("5.4321"))
    }

    @Test func ultimaCotacaoPequenaVoltaSemPassarPorDouble() throws {
        let (defaults, nome) = try defaultsDeTeste("pequena")
        defer { defaults.removePersistentDomain(forName: nome) }

        GastoEmMoeda.gravarUltimaCotacao(d("0.000001"), moeda: "JPY", em: defaults)

        #expect(GastoEmMoeda.ultimaCotacao(moeda: "JPY", em: defaults) == d("0.000001"))
    }

    @Test func ultimaCotacaoCorrompidaLeComoAusente() throws {
        let (defaults, nome) = try defaultsDeTeste("corrompida")
        defer { defaults.removePersistentDomain(forName: nome) }

        let chave = "gastoEmMoeda.ultimaCotacao.EUR"
        defaults.set("12abc", forKey: chave)
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == nil)

        // A notação científica que o `NSDecimalNumber.stringValue` pode gravar
        // continua valendo; só texto com sobra é recusado.
        defaults.set("1E-6", forKey: chave)
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == d("0.000001"))
    }

    @Test func cotacaoInvalidaNaoSobrescreveAUltimaValida() throws {
        let (defaults, nome) = try defaultsDeTeste("invalida")
        defer { defaults.removePersistentDomain(forName: nome) }

        GastoEmMoeda.gravarUltimaCotacao(d("6.21"), moeda: "EUR", em: defaults)
        GastoEmMoeda.gravarUltimaCotacao(0, moeda: "EUR", em: defaults)
        GastoEmMoeda.gravarUltimaCotacao(d("-1"), moeda: "EUR", em: defaults)
        GastoEmMoeda.gravarUltimaCotacao(d("7"), moeda: "BTC", em: defaults)

        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == d("6.21"))
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "BTC", em: defaults) == nil)
    }

    @Test func apagarUltimasCotacoesRemoveSoAsCotacoes() throws {
        let (defaults, nome) = try defaultsDeTeste("apagar")
        defer { defaults.removePersistentDomain(forName: nome) }

        GastoEmMoeda.gravarUltimaCotacao(d("6.21"), moeda: "EUR", em: defaults)
        GastoEmMoeda.gravarUltimaCotacao(d("5.4321"), moeda: "USD", em: defaults)
        defaults.set("fica", forKey: "preferencia")
        defaults.set("fica", forKey: "gastoEmMoeda.ultimaCotacao")
        defaults.set("sai", forKey: "gastoEmMoeda.ultimaCotacao.BTC")
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == d("6.21"))
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "USD", em: defaults) == d("5.4321"))

        GastoEmMoeda.apagarUltimasCotacoes(em: defaults)

        #expect(GastoEmMoeda.ultimaCotacao(moeda: "EUR", em: defaults) == nil)
        #expect(GastoEmMoeda.ultimaCotacao(moeda: "USD", em: defaults) == nil)
        #expect(defaults.object(forKey: "gastoEmMoeda.ultimaCotacao.BTC") == nil)
        #expect(defaults.string(forKey: "preferencia") == "fica")
        #expect(defaults.string(forKey: "gastoEmMoeda.ultimaCotacao") == "fica")
    }
}
