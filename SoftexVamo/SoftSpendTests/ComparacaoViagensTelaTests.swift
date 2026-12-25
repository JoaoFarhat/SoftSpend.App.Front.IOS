import Testing
import Foundation
import SwiftData
import SwiftUI
@testable import SoftSpend

/// Modelo da tela "Comparar viagens": porcentagens, cópia local incompleta,
/// erro de leitura, destaque e a frase única do VoiceOver.
@MainActor
struct ComparacaoViagensTelaTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext

    private enum ErroBusca: Error {
        case falhou
    }

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    func d(_ s: String) -> Date {
        let p = s.split(separator: "/").map { Int($0)! }
        return cal.date(from: DateComponents(year: 2026, month: p[1], day: p[0], hour: 10))!
    }
    func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    /// Viagem com período declarado de `ini` a `fim`; `diasAte` menor que
    /// `fim` simula dias que ainda não baixaram.
    func ciclo(titulo: String = "Cuiabá, MT", de ini: Int, ate fim: Int, mes: Int = 7,
               diaria: Decimal = 100, diasAte: Int? = nil) -> CicloSoftex {
        let c = CicloSoftex(userId: "u", valor_total: diaria * Decimal(fim - ini + 1),
                            gasto_total: 0, periodo: "\(ini)/\(mes) - \(fim)/\(mes)",
                            diaria: diaria, titulo: titulo, dias: [])
        c.criadoEm = cal.date(from: DateComponents(year: 2026, month: 1, day: 10, hour: 10))!
        ctx.insert(c)
        let ultimoCriado = diasAte ?? fim
        for n in ini...ultimoCriado {
            let dia = DiaSoftex(dia: DiaCivil(ano: 2026, mes: mes, dia: n)!, saldo: diaria)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }

    func dia(_ c: CicloSoftex, _ n: Int, _ mes: Int = 7) -> DiaSoftex {
        c.dias!.first { $0.diaCivil.dia == n && $0.diaCivil.mes == mes }!
    }

    @discardableResult
    func gasto(_ valor: String, em dia: DiaSoftex,
               categoria: Categoria = .ALIMENTACAO,
               divisao: DivisaoDoGasto? = nil) -> GastosDia {
        let g = GastosDia(valor: dec(valor), titulo: "x", categoria: categoria, dia: dia)
        if let divisao { g.divisaoJSON = JSONLivre.texto(de: divisao) }
        ctx.insert(g)
        dia.ciclo?.gasto_total += g.valor
        return g
    }

    func grupo4() -> [Participante] {
        [Participante(id: "ana", nome: "Ana"),
         Participante(id: "beto", nome: "Beto"),
         Participante(id: "caio", nome: "Caio")]
    }

    func divisaoEm4() -> DivisaoDoGasto {
        DivisaoDoGasto(pagoPor: "eu", modo: .igual,
                       entre: ["eu", "ana", "beto", "caio"], partes: nil)
    }

    func montar(_ ciclos: [CicloSoftex], hoje: String = "20/07") -> ModeloComparacaoViagens {
        ModeloComparacaoViagens.montar(ciclos, hoje: d(hoje), calendario: cal)
    }

    @Test func porcentagensSomam100ComTresPartesIguais() {
        let c = ciclo(de: 1, ate: 3)
        gasto("100", em: dia(c, 1), categoria: .ALIMENTACAO)
        gasto("100", em: dia(c, 1), categoria: .TRANSPORTE)
        gasto("100", em: dia(c, 2), categoria: .LAZER)

        let viagem = montar([c]).viagens.first!
        let porcentagens = viagem.categorias.map(\.porcentagem)
        #expect(porcentagens.count == 3)
        #expect(porcentagens.reduce(0, +) == 100)
        #expect(porcentagens.sorted() == [33, 33, 34])
        #expect(viagem.textoPorcentagens.contains("Alimentação 34%"))
    }

    @Test func porcentagensSomam100ComRestosDiferentes() {
        let porcentagens = ModeloComparacaoViagens.porcentagens(
            [.ALIMENTACAO: dec("42.34"), .TRANSPORTE: dec("31.33"), .LAZER: dec("26.33")]
        )
        #expect(porcentagens.map(\.porcentagem).reduce(0, +) == 100)
        #expect(porcentagens.map(\.categoria) == [.ALIMENTACAO, .TRANSPORTE, .LAZER])
    }

    /// Um estorno negativo não entra no divisor: as partes positivas são
    /// percentuais do que foi gasto de fato e continuam somando 100.
    @Test func porcentagensIgnoramEstornoNoDivisor() {
        let porcentagens = ModeloComparacaoViagens.porcentagens(
            [.ALIMENTACAO: dec("100"), .TRANSPORTE: dec("100"), .LAZER: dec("-50")]
        )
        #expect(porcentagens.count == 2)
        #expect(porcentagens.map(\.porcentagem).reduce(0, +) == 100)
    }

    @Test func indiceDaBarraNasBordasEComUmaBarra() {
        #expect(ModeloComparacaoViagens.indiceDaBarra(x: 0, largura: 300, quantidade: 3) == 0)
        #expect(ModeloComparacaoViagens.indiceDaBarra(x: 299, largura: 300, quantidade: 3) == 2)
        #expect(ModeloComparacaoViagens.indiceDaBarra(x: 299, largura: 300, quantidade: 1) == 0)
        #expect(ModeloComparacaoViagens.indiceDaBarra(x: 300, largura: 300, quantidade: 3) == nil)
        #expect(ModeloComparacaoViagens.indiceDaBarra(x: -1, largura: 300, quantidade: 3) == nil)
    }

    @Test func linhaEmpilhaNosTamanhosDeAcessibilidade() {
        let comuns: [DynamicTypeSize] = [.xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge]
        let acessibilidade: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5
        ]

        for tamanho in acessibilidade {
            #expect(ModeloComparacaoViagens.empilharLinha(tamanho))
        }
        for tamanho in comuns {
            #expect(!ModeloComparacaoViagens.empilharLinha(tamanho))
        }
    }

    @Test func viagemComGastosFaltandoFicaForaComAviso() {
        // Todos os dias estão no aparelho, mas faltam gastos: a soma local é
        // 100 e o total gravado da viagem é 400.
        let incompleta = ciclo(titulo: "Incompleta, MT", de: 1, ate: 4)
        gasto("100", em: dia(incompleta, 1))
        incompleta.gasto_total = dec("400")
        let completaA = ciclo(titulo: "Completa A, MT", de: 5, ate: 6)
        gasto("100", em: dia(completaA, 5))
        let completaB = ciclo(titulo: "Completa B, MT", de: 8, ate: 9)
        gasto("100", em: dia(completaB, 8))

        let modelo = montar([incompleta, completaA, completaB])
        #expect(!modelo.viagens.contains { $0.id == incompleta.id })
        #expect(modelo.viagens.count == 2)
        #expect(modelo.incompletas == 1)
        #expect(modelo.avisoIncompletas ==
            "1 viagem ficou de fora porque os dados dela ainda não estão completos neste iPhone.")
    }

    /// O total e a média da linha passam a ser a parte de "eu"; os rótulos e
    /// a frase de acessibilidade seguem os mesmos.
    @Test func totalEMediaDaLinhaUsamASuaParteNaViagemComGrupo() {
        let c = ciclo(de: 1, ate: 2)
        c.definirParticipantes(grupo4())
        gasto("200", em: dia(c, 1), divisao: divisaoEm4())

        let modelo = montar([c])
        let viagem = modelo.viagens.first!

        #expect(modelo.incompletas == 0)
        #expect(viagem.gastoTotal == dec("50"))
        #expect(viagem.mediaPorDia == dec("25"))
        #expect(viagem.descricaoAcessivel ==
            "Cuiabá, 2 dias, total R$ 50,00, média R$ 25,00 por dia, nenhum dia acima da diária. Maior categoria: Alimentação, 100%.")
    }

    /// A cópia completa confere pelo total integral (200), não pela parte de
    /// "eu" (50): sem isto, uma viagem completa com grupo ficaria fora.
    @Test func viagemComGrupoCompletaConferePeloTotalIntegral() {
        let c = ciclo(de: 1, ate: 2)
        c.definirParticipantes(grupo4())
        gasto("200", em: dia(c, 1), divisao: divisaoEm4())

        let modelo = montar([c])

        #expect(!ComparacaoViagens.viagemIncompletaParaComparacao(c, hoje: d("20/07"), calendario: cal))
        #expect(modelo.incompletas == 0)
        #expect(modelo.viagens.map(\.id) == [c.id])
    }

    /// Faltando gasto no aparelho, a divergência continua sendo medida pelo
    /// total integral gravado no servidor (400), mesmo com a comparação
    /// usando só a parte de "eu" depois.
    @Test func viagemComGrupoEGastoFaltandoSaiPelaContaIntegral() {
        let incompleta = ciclo(titulo: "Grupo incompleto, MT", de: 1, ate: 2)
        incompleta.definirParticipantes(grupo4())
        gasto("200", em: dia(incompleta, 1), divisao: divisaoEm4())
        incompleta.gasto_total = dec("400")

        let modelo = montar([incompleta])

        #expect(ComparacaoViagens.viagemIncompletaParaComparacao(incompleta, hoje: d("20/07"), calendario: cal))
        #expect(modelo.viagens.isEmpty)
        #expect(modelo.incompletas == 1)
    }

    @Test func viagemCompletaOuEmAndamentoNaoViraAvisoDeIncompleta() {
        let completa = ciclo(de: 1, ate: 4)
        gasto("100", em: dia(completa, 1))
        let andamento = ciclo(titulo: "Andamento, MT", de: 18, ate: 25, diasAte: 19)
        gasto("100", em: dia(andamento, 18))

        let modelo = montar([completa, andamento])
        #expect(modelo.incompletas == 0)
        #expect(modelo.avisoIncompletas == nil)
    }

    @Test func erroDeLeituraMostraMensagemENaoListaVazia() {
        let vm = ComparacaoViagensViewModel()

        vm.carregar(hoje: d("20/07"), calendario: cal) { () throws -> [CicloSoftex] in
            throw ErroBusca.falhou
        }

        #expect(vm.estado == .erro(ComparacaoViagensViewModel.mensagemErroLeitura))
        if case .pronto(let modelo) = vm.estado {
            Issue.record("erro de leitura virou lista pronta com \(modelo.viagens.count) viagens")
        }
    }

    @Test func leituraBoaMontaEstadoPronto() {
        let a = ciclo(titulo: "A, MT", de: 1, ate: 2)
        gasto("100", em: dia(a, 1))
        let b = ciclo(titulo: "B, MT", de: 4, ate: 5)
        gasto("200", em: dia(b, 4))
        let vm = ComparacaoViagensViewModel()

        vm.carregar(hoje: d("20/07"), calendario: cal) { [a, b] }

        guard case .pronto(let modelo) = vm.estado else {
            Issue.record("esperava estado pronto, veio \(vm.estado)")
            return
        }
        #expect(modelo.comparavel)
        #expect(modelo.viagens.count == 2)
    }

    @Test func destaqueLigaDesligaEMudaOpacidade() {
        let a = UUID()
        let b = UUID()
        let vm = ComparacaoViagensViewModel()

        vm.alternarSelecao(a)
        #expect(vm.selecionada == a)
        #expect(vm.opacidade(para: a) == 1)
        #expect(vm.opacidade(para: b) == 0.4)

        vm.alternarSelecao(a)
        #expect(vm.selecionada == nil)
        #expect(vm.opacidade(para: b) == 1)
    }

    @Test func menosDeDuasViagensCaiNoEstadoVazio() {
        let c = ciclo(de: 1, ate: 2)
        gasto("100", em: dia(c, 1))

        let modelo = montar([c])
        #expect(modelo.viagens.count == 1)
        #expect(!modelo.comparavel)
        #expect(ModeloComparacaoViagens(viagens: [], incompletas: 0).avisoIncompletas == nil)
    }

    @Test func voiceOverLeTotalEMediaDeCadaViagem() {
        let c = ciclo(de: 1, ate: 2)
        gasto("100", em: dia(c, 1))
        let viagem = montar([c]).viagens.first!

        #expect(viagem.descricaoAcessivel ==
            "Cuiabá, 2 dias, total R$ 100,00, média R$ 50,00 por dia, nenhum dia acima da diária. Maior categoria: Alimentação, 100%.")
    }

    @Test func singularPluralDosDiasAcima() {
        let zero = ViagemNaComparacao(id: UUID(), titulo: "A", tituloCurto: "A", chaveGrafico: "a",
                                      dias: 2, gastoTotal: 0, mediaPorDia: 0, diasAcimaDaDiaria: 0,
                                      segmentos: [], categorias: [])
        let um = ViagemNaComparacao(id: UUID(), titulo: "A", tituloCurto: "A", chaveGrafico: "a",
                                    dias: 2, gastoTotal: 0, mediaPorDia: 0, diasAcimaDaDiaria: 1,
                                    segmentos: [], categorias: [])
        let dois = ViagemNaComparacao(id: UUID(), titulo: "A", tituloCurto: "A", chaveGrafico: "a",
                                      dias: 2, gastoTotal: 0, mediaPorDia: 0, diasAcimaDaDiaria: 2,
                                      segmentos: [], categorias: [])
        #expect(zero.textoDiasAcima == "Nenhum dia acima da diária")
        #expect(um.textoDiasAcima == "1 dia acima da diária")
        #expect(dois.textoDiasAcima == "2 dias acima da diária")
    }

}
