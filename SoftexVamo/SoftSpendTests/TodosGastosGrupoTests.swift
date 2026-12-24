import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// "Todos os gastos" com a regra 7 da divisão: o total do cabeçalho conta a
/// parte de "eu", como as barras do Início; a linha de cada gasto continua
/// com o valor inteiro.
@MainActor
struct TodosGastosGrupoTests {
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

    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    private func viagem(de ini: Int, ate fim: Int, diaria: Decimal = 150) -> CicloSoftex {
        let dias = fim - ini + 1
        let c = CicloSoftex(valor_total: diaria * Decimal(dias), gasto_total: 0, periodo: "",
                            diaria: diaria, titulo: "Cuiabá, MT", dias: [])
        ctx.insert(c)
        for n in ini...fim {
            let dia = DiaSoftex(dia: DiaCivil(ano: 2026, mes: 7, dia: n)!, saldo: diaria)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }

    private func dia(_ c: CicloSoftex, _ n: Int) -> DiaSoftex {
        c.dias!.first { $0.diaCivil.dia == n }!
    }

    @discardableResult
    private func gasto(_ valor: String, em dia: DiaSoftex, divisao: DivisaoDoGasto? = nil) -> GastosDia {
        let g = GastosDia(valor: dec(valor), titulo: "Jantar", categoria: .ALIMENTACAO, dia: dia)
        if let divisao { g.divisaoJSON = JSONLivre.texto(de: divisao) }
        ctx.insert(g)
        return g
    }

    private func definirGrupo3(_ ciclo: CicloSoftex) {
        ciclo.definirParticipantes([
            Participante(id: "ana", nome: "Ana"),
            Participante(id: "beto", nome: "Beto"),
        ])
    }

    private func divisaoIgualEntre3() -> DivisaoDoGasto {
        DivisaoDoGasto(pagoPor: "eu", modo: .igual, entre: ["eu", "ana", "beto"], partes: nil)
    }

    private func hoje(_ dia: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 7, day: dia, hour: 12))!
    }

    /// Grupo de 3, diária R$ 150 e jantar de R$ 300 em partes iguais: o dia
    /// conta R$ 100 e não estoura; a linha do gasto continua mostrando R$ 300.
    @Test func partesIguaisContamSoAParteDoDono() throws {
        let c = viagem(de: 20, ate: 20)
        definirGrupo3(c)
        gasto("300", em: dia(c, 20), divisao: divisaoIgualEntre3())

        let secao = try #require(secoesTodosGastos(c, filtro: .todos, busca: "").first)
        #expect(secao.total == dec("100"))
        #expect(!secao.estourou)
        #expect(secao.passou == 0)
        #expect(secao.gastos.map(\.valor) == [dec("300")])
    }

    /// Na divisão por valores vale a parte gravada de "eu": R$ 160 de uma
    /// diária de R$ 150 estoura R$ 10, não o valor inteiro do gasto.
    @Test func divisaoPorValoresContaAParteGravadaDoDono() throws {
        let c = viagem(de: 20, ate: 20)
        definirGrupo3(c)
        let divisao = DivisaoDoGasto(
            pagoPor: "ana", modo: .valores, entre: ["eu", "ana", "beto"],
            partes: ["eu": dec("160"), "ana": dec("100"), "beto": dec("40")]
        )
        gasto("300", em: dia(c, 20), divisao: divisao)

        let secao = try #require(secoesTodosGastos(c, filtro: .todos, busca: "").first)
        #expect(secao.total == dec("160"))
        #expect(secao.estourou)
        #expect(secao.passou == dec("10"))
    }

    /// Um JSON de divisão que esta versão não lê não pode baixar o total: a
    /// leitura conservadora conta o gasto inteiro até a pendência ser resolvida.
    @Test func divisaoIlegivelContaOValorInteiro() throws {
        let c = viagem(de: 20, ate: 20)
        definirGrupo3(c)
        let g = gasto("300", em: dia(c, 20))
        g.divisaoJSON = #"{"formato":"novo","campos":[]}"#
        #expect(g.divisao == nil)

        let secao = try #require(secoesTodosGastos(c, filtro: .todos, busca: "").first)
        #expect(secao.total == dec("300"))
        #expect(secao.estourou)
        #expect(secao.passou == dec("150"))
    }

    /// Divisão por valores cujas partes não somam mais o gasto ("a refazer")
    /// também conta inteira na diária.
    @Test func divisaoARefazerContaOValorInteiro() throws {
        let c = viagem(de: 20, ate: 20)
        definirGrupo3(c)
        let divisao = DivisaoDoGasto(
            pagoPor: "eu", modo: .valores, entre: ["eu", "ana", "beto"],
            partes: ["eu": dec("100"), "ana": dec("60"), "beto": dec("40")]
        )
        let g = gasto("300", em: dia(c, 20), divisao: divisao)
        #expect(g.divisaoARefazer)

        let secao = try #require(secoesTodosGastos(c, filtro: .todos, busca: "").first)
        #expect(secao.total == dec("300"))
        #expect(secao.estourou)
    }

    /// Sem grupo, até um gasto que ainda traz uma divisão antiga conta pelo
    /// valor inteiro — exatamente como a tela já fazia.
    @Test func viagemSemGrupoContaOValorInteiro() throws {
        let c = viagem(de: 20, ate: 20)
        gasto("300", em: dia(c, 20), divisao: divisaoIgualEntre3())

        let secao = try #require(secoesTodosGastos(c, filtro: .todos, busca: "").first)
        #expect(secao.total == dec("300"))
        #expect(secao.estourou)
        #expect(secao.passou == dec("150"))
    }

    /// O cabeçalho de cada seção é o mesmo `gasto` do `DiaResumo`: as duas
    /// telas não podem divergir de novo para os mesmos dados.
    @Test func totalDaSecaoEhOGastoDoDiaResumo() throws {
        let c = viagem(de: 20, ate: 22)
        definirGrupo3(c)
        gasto("300", em: dia(c, 20), divisao: divisaoIgualEntre3())
        gasto("300", em: dia(c, 21), divisao: DivisaoDoGasto(
            pagoPor: "ana", modo: .valores, entre: ["eu", "ana", "beto"],
            partes: ["eu": dec("160"), "ana": dec("100"), "beto": dec("40")]
        ))
        let ilegivel = gasto("300", em: dia(c, 22))
        ilegivel.divisaoJSON = #"{"formato":"novo"}"#

        let secoes = secoesTodosGastos(c, filtro: .todos, busca: "")
        let resumo = ResumoViagem(ciclo: c, hoje: hoje(21), calendario: cal)
        let observado = ResumoViagem(observada: ViagemObservada(ciclo: c, calendario: cal),
                                     hoje: hoje(21), calendario: cal)
        let gastoDoResumo = Dictionary(uniqueKeysWithValues: resumo.dias.map { ($0.data, $0.gasto) })

        #expect(observado.dias.map(\.gasto) == resumo.dias.map(\.gasto))
        #expect(secoes.map(\.total) == [dec("300"), dec("160"), dec("100")])
        for secao in secoes {
            let esperado = try #require(gastoDoResumo[secao.data])
            #expect(secao.total == esperado)
        }
    }
}
