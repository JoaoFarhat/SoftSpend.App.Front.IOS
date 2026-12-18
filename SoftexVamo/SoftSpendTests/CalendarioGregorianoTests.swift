import Testing
import Foundation
@testable import SoftSpend

/// Datas que chegam como texto (fatura) ou impressas (comprovante) são
/// gregorianas: o calendário do aparelho (budista, japonês, islâmico) não pode
/// mudar o ano. A fatura usa a mesma regra do `data_local` dos dias
/// (`DiaCivil`), com o fuso passado por quem chama (`docs/fuso-horario.md`).
struct CalendarioGregorianoTests {

    static func fuso(_ id: String) -> TimeZone { TimeZone(identifier: id)! }

    static let calendariosDoAparelho: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .islamicUmmAlQura]

    // MARK: Fatura

    /// `"2026-07-21"` vira o início do dia no fuso passado e volta ao mesmo
    /// texto, em fusos dos dois lados de Greenwich.
    @Test(arguments: ["America/Sao_Paulo", "Europe/Paris", "Asia/Tokyo", "Pacific/Honolulu"])
    func diaDaFaturaIdaEVolta(fuso id: String) throws {
        let fuso = Self.fuso(id)
        var gregoriano = Calendar(identifier: .gregorian)
        gregoriano.timeZone = fuso
        let inicio = try #require(DiaFatura.data(de: "2026-07-21", fuso: fuso))
        #expect(inicio == gregoriano.date(from: DateComponents(year: 2026, month: 7, day: 21)))
        #expect(DiaFatura.texto(de: inicio, fuso: fuso) == "2026-07-21")
    }

    /// Dia em que a meia-noite não existe (o horário de verão de São Paulo
    /// começou à 00:00 de 04/11/2018): o dia começa à 01:00 (03:00Z) e o
    /// texto volta igual.
    @Test func diaDaFaturaSemMeiaNoite() throws {
        let saoPaulo = Self.fuso("America/Sao_Paulo")
        let inicio = try #require(DiaFatura.data(de: "2018-11-04", fuso: saoPaulo))
        #expect(inicio == ISO8601DateFormatter().date(from: "2018-11-04T03:00:00Z"))
        #expect(DiaFatura.texto(de: inicio, fuso: saoPaulo) == "2018-11-04")
    }

    @Test func diaDaFaturaForaDoFormato() {
        let saoPaulo = Self.fuso("America/Sao_Paulo")
        for invalido in ["2026-13-40", "2026-02-30", "2026-02-29", "21/07/2026", "2026-7-21",
                         "2026-07-21T00:00:00Z", " 2026-07-21", "hoje", ""] {
            #expect(DiaFatura.data(de: invalido, fuso: saoPaulo) == nil, "\"\(invalido)\"")
        }
    }

    /// A compra decodificada volta com o mesmo texto (o JSON usa o fuso do
    /// aparelho nas duas pontas).
    @Test func compraDaFaturaIdaEVolta() throws {
        let json = #"{"indice":0,"data":"2026-07-21","descricao":"Padaria","valor":12.5}"#
        let compra = try JSONDecoder().decode(CompraLida.self, from: Data(json.utf8))
        #expect(DiaFatura.texto(de: compra.data, fuso: DiaDoCalendario.fusoDoAparelho()) == "2026-07-21")
        let volta = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(compra)) as? [String: Any])
        #expect(volta["data"] as? String == "2026-07-21")
    }

    // MARK: Comprovante

    /// "21/07/2026" impresso na nota é o ano gregoriano 2026 em qualquer
    /// calendário do aparelho (antes, o budista recusava a data como fora da
    /// janela de 5 anos).
    @Test(arguments: calendariosDoAparelho)
    func dataDoComprovanteEmQualquerCalendario(_ identificador: Calendar.Identifier) throws {
        var aparelho = Calendar(identifier: identificador)
        aparelho.timeZone = Self.fuso("America/Sao_Paulo")
        var gregoriano = Calendar(identifier: .gregorian)
        gregoriano.timeZone = aparelho.timeZone
        let hoje = try #require(gregoriano.date(from: DateComponents(year: 2026, month: 7, day: 22, hour: 10)))
        #expect(InterpretadorComprovante.encontrarData(
            em: ["EMISSAO 21/07/2026 14:30"], calendario: aparelho, hoje: hoje
        ) == DiaMesAno(ano: 2026, mes: 7, dia: 21))
    }
}
