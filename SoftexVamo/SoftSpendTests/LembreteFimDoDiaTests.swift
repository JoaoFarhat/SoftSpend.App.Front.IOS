import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Cálculo dos lembretes de fim de dia. O calendário gregoriano tem fuso
/// fixo para o resultado não depender do fuso do CI.
@MainActor
struct LembreteFimDoDiaTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext
    let userId = "u1"

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    // MARK: Apoio

    func d(_ dia: Int, _ mes: Int = 7, hora: Int = 10, minuto: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: mes, day: dia,
                                      hour: hora, minute: minuto))!
    }

    /// Viagem com um dia por data entre `ini` e `fim` (mesmo mês).
    func viagem(titulo: String = "Cuiabá, MT", de ini: Int, ate fim: Int,
                mes: Int = 7, userId: String? = nil) -> CicloSoftex {
        let c = CicloSoftex(userId: userId ?? self.userId, valor_total: 1000,
                            gasto_total: 0, periodo: "", diaria: 200,
                            titulo: titulo, dias: [])
        ctx.insert(c)
        for n in ini...fim {
            let dia = DiaSoftex(dia: DiaCivil(ano: 2026, mes: mes, dia: n)!, saldo: 200)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }

    func dia(_ c: CicloSoftex, _ n: Int) -> DiaSoftex {
        c.dias!.first { $0.diaCivil.dia == n }!
    }

    @discardableResult
    func gasto(em dia: DiaSoftex, deletado: Bool = false) -> GastosDia {
        let g = GastosDia(valor: 10, titulo: "x", categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(g)
        if deletado { g.deletadoEm = d(21, hora: 12) }
        return g
    }

    func planejar(_ ciclos: [CicloSoftex], agora: Date, userId: String? = nil,
                  hora: Int = 20, maxDias: Int = 14) -> [LembreteFimDoDia.LembretePlanejado] {
        LembreteFimDoDia.planejar(ciclos: ciclos, userId: userId ?? self.userId,
                                  agora: agora, calendario: cal, hora: hora,
                                  maxDias: maxDias)
    }

    func id(_ ciclo: CicloSoftex, _ dia: String) -> String {
        "lembrete-\(ciclo.id.uuidString)-\(dia)"
    }

    // MARK: Dias e horários

    /// Viagem de 5 dias (20 a 24/07), no 2º dia às 10h e sem nenhum gasto:
    /// entram hoje e os três dias seguintes.
    @Test func viagemDeCincoDiasNoSegundoDiaDaQuatroLembretes() {
        let c = viagem(de: 20, ate: 24)

        let r = planejar([c], agora: d(21, hora: 10))

        #expect(r.map(\.id) == [id(c, "2026-07-21"), id(c, "2026-07-22"),
                                id(c, "2026-07-23"), id(c, "2026-07-24")])
        #expect(r.map { $0.quando.day } == [21, 22, 23, 24])
        #expect(r.allSatisfy { $0.quando.year == 2026 && $0.quando.month == 7 })
        #expect(r.allSatisfy { $0.quando.era == nil })
        #expect(r.allSatisfy { $0.quando.hour == 20 && $0.quando.minute == 0 })
        #expect(r.allSatisfy { $0.titulo == "Você não lançou nada hoje em Cuiabá" })
        #expect(r.allSatisfy { $0.corpo == "Lance agora para a diária e o relatório ficarem certos." })
    }

    /// Um gasto vivo hoje tira só o lembrete de hoje.
    @Test func comGastoHojeDaTresLembretes() {
        let c = viagem(de: 20, ate: 24)
        gasto(em: dia(c, 21))

        let r = planejar([c], agora: d(21, hora: 10))

        #expect(r.map(\.id) == [id(c, "2026-07-22"), id(c, "2026-07-23"),
                                id(c, "2026-07-24")])
    }

    @Test(arguments: [Calendar.Identifier.buddhist, .japanese])
    func calendarioDoAparelhoDaHoraCerta(_ identificador: Calendar.Identifier) throws {
        var aparelho = Calendar(identifier: identificador)
        aparelho.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let c = viagem(de: 21, ate: 24)

        let r = LembreteFimDoDia.planejar(ciclos: [c], userId: userId,
                                          agora: d(21, hora: 10), calendario: aparelho)

        var convertidos: [Date] = []
        for lembrete in r {
            let data = try #require(aparelho.date(from: lembrete.quando))
            convertidos.append(data)
        }
        #expect(r.count == 4)
        #expect(convertidos == (21...24).map { d($0, hora: 20) })
        #expect(r.map { String($0.id.suffix(10)) } == ["2026-07-21", "2026-07-22",
                                                        "2026-07-23", "2026-07-24"])
        #expect(r.allSatisfy { $0.quando.era != nil })
        #expect(r.allSatisfy { $0.quando.calendar == nil && $0.quando.timeZone == nil })

        let depois = LembreteFimDoDia.planejar(ciclos: [c], userId: userId,
                                               agora: d(21, hora: 20, minuto: 1),
                                               calendario: aparelho)
        #expect(depois.map { String($0.id.suffix(10)) } == ["2026-07-22", "2026-07-23",
                                                             "2026-07-24"])
    }

    /// Um gasto vivo num dia futuro tira só aquele dia.
    @Test func gastoEmDiaFuturoTiraSoEsseDia() {
        let c = viagem(de: 20, ate: 24)
        gasto(em: dia(c, 22))

        let r = planejar([c], agora: d(21, hora: 10))

        #expect(r.map(\.id) == [id(c, "2026-07-21"), id(c, "2026-07-23"),
                                id(c, "2026-07-24")])
    }

    /// Gasto marcado `deletadoEm` não conta como gasto do dia, enviado ou não.
    @Test func gastoApagadoNaoConta() {
        let c = viagem(de: 20, ate: 24)
        gasto(em: dia(c, 21), deletado: true)

        let r = planejar([c], agora: d(21, hora: 10))

        #expect(r.count == 4)
        #expect(r.map(\.id).contains(id(c, "2026-07-21")))
    }

    /// Às 20h01 o lembrete das 20h de hoje já passou; amanhã continua.
    @Test func depoisDaHoraHojeSai() {
        let c = viagem(de: 20, ate: 24)

        let r = planejar([c], agora: d(21, hora: 20, minuto: 1))

        #expect(r.map(\.id) == [id(c, "2026-07-22"), id(c, "2026-07-23"),
                                id(c, "2026-07-24")])
    }

    /// A hora é parâmetro do cálculo: com lembrete às 9h, 9h01 já passou.
    @Test func horaConfiguravelValeParaOCorte() {
        let c = viagem(de: 20, ate: 24)

        #expect(planejar([c], agora: d(21, hora: 8, minuto: 59), hora: 9).count == 4)
        #expect(planejar([c], agora: d(21, hora: 9, minuto: 1), hora: 9).count == 3)
    }

    // MARK: Viagens fora da regra

    @Test func viagemFuturaDaListaVazia() {
        let c = viagem(de: 22, ate: 24)
        #expect(planejar([c], agora: d(21, hora: 10)).isEmpty)
    }

    @Test func viagemEncerradaDaListaVazia() {
        let c = viagem(de: 18, ate: 20)
        #expect(planejar([c], agora: d(21, hora: 10)).isEmpty)
    }

    @Test func viagemApagadaDaListaVazia() {
        let c = viagem(de: 20, ate: 24)
        c.deletadoEm = d(21, hora: 9)
        #expect(planejar([c], agora: d(21, hora: 10)).isEmpty)
    }

    @Test func viagemDeOutroUsuarioDaListaVazia() {
        let c = viagem(de: 20, ate: 24, userId: "u2")
        #expect(planejar([c], agora: d(21, hora: 10)).isEmpty)
    }

    @Test func userIdVazioDaListaVazia() {
        let c = viagem(de: 20, ate: 24)
        #expect(planejar([c], agora: d(21, hora: 10), userId: "").isEmpty)
    }

    // MARK: Limites e sobreposição

    /// Numa viagem de 30 dias entram no máximo os 14 primeiros dias a partir
    /// de hoje.
    @Test func viagemDeTrintaDiasDaNoMaximoQuatorze() {
        let c = viagem(de: 1, ate: 30)

        let r = planejar([c], agora: d(1, hora: 10))

        #expect(r.count == 14)
        #expect(r.first?.quando.day == 1)
        #expect(r.last?.quando.day == 14)
    }

    /// Com viagens sobrepostas vale a mesma escolha da tela de início: um
    /// lembrete por noite, todos da viagem que começou primeiro.
    @Test func viagensSobrepostasDaoUmLembretePorDia() {
        let a = viagem(titulo: "Cuiabá, MT", de: 20, ate: 24)
        let b = viagem(titulo: "Belém, PA", de: 21, ate: 25)

        let r = planejar([b, a], agora: d(21, hora: 10))

        #expect(r.count == 4)
        #expect(r.map { $0.quando.day } == [21, 22, 23, 24])
        #expect(r.allSatisfy { $0.id.hasPrefix("lembrete-\(a.id.uuidString)-") })
        #expect(r.allSatisfy { !$0.id.hasPrefix("lembrete-\(b.id.uuidString)-") })
        #expect(r.allSatisfy { $0.titulo == "Você não lançou nada hoje em Cuiabá" })
    }
}
