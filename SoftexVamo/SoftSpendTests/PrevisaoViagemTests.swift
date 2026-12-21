import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Regras 1 a 5 da previsão do fim da viagem, com os mesmos números do Android.
@MainActor
struct PrevisaoViagemTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    func d(_ dia: Int) -> DiaCivil { DiaCivil(ano: 2026, mes: 7, dia: dia)! }
    func dec(_ valor: String) -> Decimal { Decimal(string: valor)! }

    /// Dias 1..fim, completos; gastos omitidos entram como zero já na fábrica.
    func dias(fim: Int, gastos: [Int: String] = [:]) -> [(DiaCivil, Decimal)] {
        (1...fim).map { (d($0), dec(gastos[$0] ?? "0")) }
    }

    func esperar(_ esperado: String, _ atual: Decimal?) throws {
        let valor = try #require(atual)
        #expect(valor == dec(esperado))
    }

    @Test func primeiroDiaNaoTemPrevisao() {
        #expect(previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100"]), total: dec("1000"), hoje: d(1)) == nil)
    }

    @Test func segundoDiaComUmDiaFechado() throws {
        // Média 100; hoje e os dois dias que faltam entram pela média: previsão 400.
        try esperar("600", previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100"]), total: dec("1000"), hoje: d(2)))
    }

    @Test func hojeSemGastoDaMesmaPrevisaoQueHojeAbaixoDaMedia() throws {
        let semGastoHoje = try #require(previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100"]), total: dec("1000"), hoje: d(2)))
        let abaixoDaMedia = try #require(previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100", 2: "30"]), total: dec("1000"), hoje: d(2)))
        #expect(semGastoHoje == abaixoDaMedia)
    }

    @Test func hojeAcimaDaMediaEntraPeloValorReal() throws {
        // 100 fechados + 150 reais hoje + 100 + 100 pela média: previsão 450.
        try esperar("550", previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100", 2: "150"]), total: dec("1000"), hoje: d(2)))
    }

    @Test func gastoLancadoEmDiaFuturoContaQuandoPassaDaMedia() throws {
        // 100 fechados + 100 hoje + 100 amanhã + 180 reais no último dia: previsão 480.
        try esperar("520", previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100", 4: "180"]), total: dec("1000"), hoje: d(2)))
    }

    @Test func gastoLancadoEmDiaFuturoAbaixoDaMediaNaoDerrubaAPrevisao() throws {
        let semGastoFuturo = try #require(previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100"]), total: dec("1000"), hoje: d(2)))
        let abaixoDaMedia = try #require(previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100", 4: "30"]), total: dec("1000"), hoje: d(2)))
        #expect(semGastoFuturo == abaixoDaMedia)
    }

    @Test func diaFechadoSemGastoContaZeroNaMedia() throws {
        // O dia 2 está ausente de propósito: média (100 + 0) / 2 = 50; previsão 200.
        let esparsos: [(DiaCivil, Decimal)] = [(d(1), dec("100")), (d(3), 0), (d(4), 0)]
        try esperar("800", previsaoDoFim(dias: esparsos, total: dec("1000"), hoje: d(3)))
    }

    @Test func ultimoDiaTemPrevisao() throws {
        let gastos = [1: "100", 2: "100", 3: "100"]
        try esperar("600", previsaoDoFim(dias: dias(fim: 4, gastos: gastos), total: dec("1000"), hoje: d(4)))
    }

    @Test func totalZeroOuNegativoNaoTemPrevisao() {
        #expect(previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100"]), total: 0, hoje: d(2)) == nil)
        #expect(previsaoDoFim(dias: dias(fim: 4, gastos: [1: "100"]), total: dec("-1"), hoje: d(2)) == nil)
    }

    @Test func viagemAntesDeComecarEEncerradaNaoTemPrevisao() {
        let dias = dias(fim: 4, gastos: [1: "100"])
        #expect(previsaoDoFim(dias: dias, total: dec("1000"), hoje: d(1).somando(dias: -1)) == nil)
        #expect(previsaoDoFim(dias: dias, total: dec("1000"), hoje: d(5)) == nil)
        #expect(previsaoDoFim(dias: [], total: dec("1000"), hoje: d(2)) == nil)
    }

    @Test func textosDeSobraFaltaEZero() {
        #expect(frasePrevisao(dec("210")) == "No ritmo atual, você termina com R$ 210 sobrando.")
        #expect(frasePrevisao(dec("-90")) == "No ritmo atual, você passa R$ 90 do total.")
        #expect(frasePrevisao(0) == "No ritmo atual, você gasta o total certinho.")
        #expect(frasePrevisao(dec("0.49")) == "No ritmo atual, você gasta o total certinho.")
    }

    /// O cartão usa esta função: a frase não pode sumir e o saldo negativo
    /// precisa chegar à tela com a cor de estouro.
    @Test func textoDaPrevisaoJuntaFraseECor() {
        #expect(textoDaPrevisao(dec("210")) == TextoDaPrevisao(
            texto: "No ritmo atual, você termina com R$ 210 sobrando.", cor: .normal
        ))
        #expect(textoDaPrevisao(dec("-90")) == TextoDaPrevisao(
            texto: "No ritmo atual, você passa R$ 90 do total.", cor: .estouro
        ))
        #expect(textoDaPrevisao(0).texto.hasPrefix("No ritmo atual"))
        #expect(textoDaPrevisao(0).cor == .normal)
    }

    @Test func arredondamentoDe49CentavosViraCertinho() throws {
        // Média (300 + 366,34) / 2 e um dia pela média: previsão 999,51, saldo 0,49 → 0.
        let saldo = try #require(previsaoDoFim(dias: dias(fim: 3, gastos: [1: "300", 2: "366.34"]), total: dec("1000"), hoje: d(3)))
        #expect(saldo == 0)
        #expect(frasePrevisao(saldo) == "No ritmo atual, você gasta o total certinho.")
    }

    @Test func resumoCalculaOSaldoPrevistoDuranteNosDoisCaminhos() {
        let (ciclo, hoje) = viagemComGastoNoPrimeiroDia()
        #expect(ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: cal).saldoPrevisto == dec("600"))

        let observada = ViagemObservada(ciclo: ciclo, calendario: cal)
        #expect(ResumoViagem(observada: observada, hoje: hoje, calendario: cal).saldoPrevisto == dec("600"))
    }

    @Test func resumoAntesEEncerradaNaoTemSaldoPrevisto() {
        let (ciclo, _) = viagemComGastoNoPrimeiroDia()
        let antes = DiaCivil(ano: 2026, mes: 6, dia: 30)!.inicio(no: cal.timeZone)
        let depois = d(5).inicio(no: cal.timeZone)
        #expect(ResumoViagem(ciclo: ciclo, hoje: antes, calendario: cal).saldoPrevisto == nil)
        #expect(ResumoViagem(ciclo: ciclo, hoje: depois, calendario: cal).saldoPrevisto == nil)
    }

    /// Viagem de 1º a 4 de julho com R$ 100 no primeiro dia; `hoje` é 2 de julho.
    private func viagemComGastoNoPrimeiroDia() -> (CicloSoftex, Date) {
        let ciclo = CicloSoftex(valor_total: dec("1000"), gasto_total: 0, periodo: "", diaria: 250,
                                titulo: "Cuiabá, MT", dias: [])
        ctx.insert(ciclo)
        var primeiro: DiaSoftex?
        for n in 1...4 {
            let dia = DiaSoftex(dia: d(n), saldo: 250)
            ctx.insert(dia)
            dia.ciclo = ciclo
            if n == 1 { primeiro = dia }
        }
        if let primeiro {
            ctx.insert(GastosDia(valor: dec("100"), titulo: "x", categoria: .ALIMENTACAO, dia: primeiro))
        }
        return (ciclo, d(2).inicio(no: cal.timeZone).addingTimeInterval(10 * 60 * 60))
    }
}
