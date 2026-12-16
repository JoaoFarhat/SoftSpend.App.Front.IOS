import Testing
import Foundation
import SwiftData
@testable import SoftSpend

@MainActor
struct SugestaoDiariaNovaViagemTests {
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
            configurations: ModelConfiguration("sugestao-diaria-\(UUID().uuidString)",
                                               isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    func d(_ s: String) -> Date {
        let p = s.split(separator: "/").map { Int($0)! }
        return cal.date(from: DateComponents(year: 2026, month: p[1], day: p[0], hour: 10))!
    }
    func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    /// Viagem encerrada com `totalGasto` num gasto do primeiro dia vivo.
    /// `diasVivos` menor que o período monta a leitura incompleta do aparelho.
    func viagem(titulo: String = "V", de ini: DiaCivil, ate fim: DiaCivil,
                totalGasto: Decimal, diasVivos: Int? = nil) -> CicloSoftex {
        let totalDias = ini.dias(ate: fim) + 1
        let c = CicloSoftex(userId: "u", valor_total: 1000, gasto_total: totalGasto,
                            periodo: "\(dataCurta(ini)) - \(dataCurta(fim))",
                            diaria: 100, titulo: titulo, dias: [])
        c.criadoEm = d("10/01")
        ctx.insert(c)
        let vivos = min(diasVivos ?? totalDias, totalDias)
        for i in 0..<vivos {
            let dia = DiaSoftex(dia: ini.somando(dias: i), saldo: 100)
            ctx.insert(dia)
            dia.ciclo = c
        }
        if vivos > 0, let primeiro = c.dias?.first {
            let g = GastosDia(valor: totalGasto, titulo: "x", categoria: .ALIMENTACAO, dia: primeiro)
            ctx.insert(g)
        }
        return c
    }

    func formulario() -> FormularioViagem {
        FormularioViagem(ida: d("20/07"), volta: d("25/07"), calendario: cal, hoje: d("20/07"))
    }

    @Test func calculaDaMesmaLeituraEDaOTextoDaLinha() throws {
        let v150 = viagem(de: .de("2026-07-01"), ate: .de("2026-07-02"), totalGasto: 300)
        let v172 = viagem(de: .de("2026-07-04"), ate: .de("2026-07-05"), totalGasto: 344)
        let v210 = viagem(de: .de("2026-07-07"), ate: .de("2026-07-08"), totalGasto: 420)
        var sugestao = SugestaoDiariaNovaViagem()

        sugestao.carregar(hoje: d("20/07"), calendario: cal) { return [v150, v172, v210] }

        #expect(sugestao.diaria == dec("175"))
        #expect(sugestao.texto(criando: true, diariaTexto: "")
                == "Nas suas últimas viagens: R$ 175 por dia")
    }

    @Test func viagemComGastosFaltandoNaoRebaixaASugestao() throws {
        let completa100 = viagem(de: .de("2026-07-01"), ate: .de("2026-07-02"), totalGasto: 200)
        let completa110 = viagem(de: .de("2026-07-04"), ate: .de("2026-07-05"), totalGasto: 220)
        // Todos os dias estão no aparelho, mas faltam gastos: a soma local é
        // 10 e o total gravado da viagem é 500. Se entrasse, a média de 5/dia
        // rebaixaria a mediana de 105 para 100.
        let comGastosFaltando = viagem(de: .de("2026-07-08"), ate: .de("2026-07-09"), totalGasto: 10)
        comGastosFaltando.gasto_total = dec("500")

        let valor = ComparacaoViagens.sugestaoDiaria(
            ciclos: [completa100, completa110, comGastosFaltando], hoje: d("20/07"), calendario: cal)

        #expect(valor == dec("105"))
        #expect(!ComparacaoViagens.viagemIncompletaParaComparacao(completa100, hoje: d("20/07"), calendario: cal))
        #expect(ComparacaoViagens.viagemIncompletaParaComparacao(comGastosFaltando, hoje: d("20/07"), calendario: cal))
    }

    @Test func naoApareceNaEdicaoComMenosDeDuasViagensNemComErroDeLeitura() throws {
        let unica = viagem(de: .de("2026-07-01"), ate: .de("2026-07-02"), totalGasto: 200)
        var comUma = SugestaoDiariaNovaViagem()
        comUma.carregar(hoje: d("20/07"), calendario: cal) { return [unica] }
        #expect(comUma.diaria == nil)
        #expect(comUma.texto(criando: true, diariaTexto: "") == nil)

        enum ErroLeitura: Error { case falhou }
        var comErro = SugestaoDiariaNovaViagem()
        comErro.carregar(hoje: d("20/07"), calendario: cal) { throw ErroLeitura.falhou }
        #expect(comErro.diaria == nil)
        #expect(comErro.texto(criando: true, diariaTexto: "") == nil)

        let v150 = viagem(titulo: "A", de: .de("2026-07-04"), ate: .de("2026-07-05"), totalGasto: 300)
        let v210 = viagem(titulo: "B", de: .de("2026-07-07"), ate: .de("2026-07-08"), totalGasto: 420)
        var carregada = SugestaoDiariaNovaViagem()
        carregada.carregar(hoje: d("20/07"), calendario: cal) { return [v150, v210] }
        #expect(carregada.diaria != nil)
        #expect(carregada.texto(criando: false, diariaTexto: "") == nil)
        #expect(carregada.texto(criando: true, diariaTexto: "200") == nil)
    }

    @Test func usarChamaEditarDiariaEOTotalAcompanhaAsDatas() throws {
        var form = formulario()
        var sugestao = SugestaoDiariaNovaViagem()
        let v150 = viagem(de: .de("2026-07-01"), ate: .de("2026-07-02"), totalGasto: 300)
        let v172 = viagem(de: .de("2026-07-04"), ate: .de("2026-07-05"), totalGasto: 344)
        let v210 = viagem(de: .de("2026-07-07"), ate: .de("2026-07-08"), totalGasto: 420)
        sugestao.carregar(hoje: d("20/07"), calendario: cal) { return [v150, v172, v210] }

        sugestao.usar(em: &form)

        // `ultimoEditado == .diaria` só acontece pela `editarDiaria`; com ela,
        // a mudança de datas mantém a diária e refaz o total.
        #expect(form.ultimoEditado == .diaria)
        #expect(form.diaria == dec("175"))
        #expect(form.total == dec("1050"))
        #expect(sugestao.texto(criando: true, diariaTexto: form.diariaTexto) == nil)

        form.mudarVolta(d("28/07"))
        #expect(form.diaria == dec("175"))
        #expect(form.total == dec("1575"))

        form.editarDiaria("")
        #expect(!sugestao.visivel(criando: true, diariaTexto: form.diariaTexto))
    }

    @Test func usarNaoSobrescreveDiariaDigitada() throws {
        var form = formulario()
        form.editarDiaria("200")
        var sugestao = SugestaoDiariaNovaViagem()
        let v150 = viagem(de: .de("2026-07-01"), ate: .de("2026-07-02"), totalGasto: 300)
        let v210 = viagem(de: .de("2026-07-04"), ate: .de("2026-07-05"), totalGasto: 420)
        sugestao.carregar(hoje: d("20/07"), calendario: cal) { return [v150, v210] }

        sugestao.usar(em: &form)

        #expect(form.diaria == dec("200"))
        #expect(!sugestao.usada)
    }

    @Test func nadaEPreenchidoSemToque() throws {
        let form = formulario()
        var sugestao = SugestaoDiariaNovaViagem()
        let v150 = viagem(de: .de("2026-07-01"), ate: .de("2026-07-02"), totalGasto: 300)
        let v210 = viagem(de: .de("2026-07-04"), ate: .de("2026-07-05"), totalGasto: 420)

        sugestao.carregar(hoje: d("20/07"), calendario: cal) { return [v150, v210] }
        _ = sugestao.texto(criando: true, diariaTexto: form.diariaTexto)

        #expect(form.diariaTexto == "")
        #expect(form.totalTexto == "")
        #expect(form.ultimoEditado == nil)
    }

    @Test func botaoUsarTemAlvoDeQuarentaEQuatroPontos() {
        #expect(SugestaoDiariaNovaViagem.alvoToqueBotaoUsar == 44)
    }
}
