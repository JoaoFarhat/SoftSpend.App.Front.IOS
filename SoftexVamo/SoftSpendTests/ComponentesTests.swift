import Testing
import Foundation
@testable import SoftSpend

@MainActor
struct ComponentesTests {
    let fuso = TimeZone(identifier: "America/Sao_Paulo")!

    func d(_ dia: Int, _ mes: Int = 7, _ hora: Int = 12, _ min: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = fuso
        return cal.date(from: DateComponents(year: 2026, month: mes, day: dia, hour: hora, minute: min))!
    }

    @Test func brlCurto() {
        #expect(formatarBRLCurto(450) == "R$ 450")
        #expect(formatarBRLCurto(Decimal(string: "147.7")!) == "R$ 147,70")
    }

    @Test func valorSemSimbolo() {
        #expect(formatarValorSemSimbolo(Decimal(string: "104.6")!) == "104,60")
    }

    @Test func horaComDoisDigitos() {
        #expect(horaCurta(d(23, 7, 8, 5), fuso: fuso) == "08:05")
        #expect(horaCurta(d(23, 7, 13, 42), fuso: fuso) == "13:42")
    }

    @Test func gastosSemFoto() {
        #expect(textoGastosSemFoto(1) == "1 gasto sem foto")
        #expect(textoGastosSemFoto(2) == "2 gastos sem foto")
    }

    @Test func comprasApplePay() {
        #expect(textoComprasApplePay(1) == "1 compra do Apple Pay esperando uma viagem")
        #expect(textoComprasApplePay(3) == "3 compras do Apple Pay esperando uma viagem")
    }

    /// Data de calendário de julho/2026 (ou do mês dado).
    func dia(_ n: Int, _ mes: Int = 7) -> DiaCivil { DiaCivil(ano: 2026, mes: mes, dia: n)! }

    @Test func acessibilidadeDaBarra() {
        let estourado = DiaResumo(id: dia(21), data: dia(21), gasto: 488, diaria: 450, ehHoje: false, futuro: false)
        #expect(textoAcessivelBarra(estourado) == "21 de julho, passou R$ 38")
        let futuro = DiaResumo(id: dia(24), data: dia(24), gasto: 0, diaria: 450, ehHoje: false, futuro: true)
        #expect(textoAcessivelBarra(futuro) == "24 de julho, ainda não chegou")
        let hoje = DiaResumo(id: dia(23), data: dia(23), gasto: Decimal(string: "147.7")!, diaria: 450, ehHoje: true, futuro: false)
        #expect(textoAcessivelBarra(hoje) == "Hoje, 23 de julho, gastou R$ 147,70")
    }

    @Test func cabemSemRolar() {
        #expect(BarrasPorDia.cabemSemRolar(largura: 320, quantidade: 6))
        #expect(!BarrasPorDia.cabemSemRolar(largura: 320, quantidade: 7))
        #expect(BarrasPorDia.cabemSemRolar(largura: 344, quantidade: 7))
        #expect(!BarrasPorDia.cabemSemRolar(largura: 343.9, quantidade: 7))
        #expect(!BarrasPorDia.cabemSemRolar(largura: 320, quantidade: 30))
        #expect(BarrasPorDia.cabemSemRolar(largura: 44, quantidade: 1))
        #expect(!BarrasPorDia.cabemSemRolar(largura: 43.9, quantidade: 1))
        #expect(BarrasPorDia.cabemSemRolar(largura: 494, quantidade: 10))
        #expect(BarrasPorDia.cabemSemRolar(largura: 0, quantidade: 0))
    }

    @Test func periodo() {
        #expect(periodoPorExtenso(de: dia(20), ate: dia(25)) == "20 a 25 de julho")
        #expect(periodoPorExtenso(de: dia(28), ate: dia(2, 8)) == "28 de julho a 2 de agosto")
        #expect(periodoPorExtenso(de: dia(20), ate: dia(20)) == "20 de julho")
    }

    /// O texto do dia não depende do fuso do aparelho: é a data de calendário.
    @Test func diaPorExtensoDeDataDeCalendario() {
        #expect(diaPorExtenso(dia(21)) == "21 de julho")
        #expect(dataCurta(dia(2, 8)) == "02/08")
    }

    @Test func cidade() {
        #expect(nomeCidade("Cuiabá, MT") == "Cuiabá")
    }

    @Test func larguraLegivel() {
        #expect(LarguraLegivel.maxima == 700)
    }
}
