import Testing
import Foundation
import SwiftData
@testable import SoftSpend

@MainActor
struct ComparacaoViagensTests {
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

    func d(_ s: String) -> Date {
        let p = s.split(separator: "/").map { Int($0)! }
        return cal.date(from: DateComponents(year: 2026, month: p[1], day: p[0], hour: 10))!
    }
    func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    /// Ciclo com um dia por data entre `ini` e `fim` (dias do mês `mes`).
    func ciclo(titulo: String = "Cuiabá, MT", de ini: Int, ate fim: Int, mes: Int = 7,
               diaria: Decimal = 450, id: UUID = UUID()) -> CicloSoftex {
        let c = CicloSoftex(id: id, valor_total: diaria * Decimal(fim - ini + 1), gasto_total: 0,
                            periodo: "", diaria: diaria, titulo: titulo, dias: [])
        ctx.insert(c)
        for n in ini...fim {
            let dia = DiaSoftex(data: d("\(n)/\(mes)"), fuso: cal.timeZone, saldo: diaria)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }
    func dia(_ c: CicloSoftex, _ n: Int, _ mes: Int = 7) -> DiaSoftex {
        c.dias!.first { $0.diaCivil.dia == n && $0.diaCivil.mes == mes }!
    }
    @discardableResult
    func gasto(_ valor: String, em dia: DiaSoftex, categoria: Categoria = .ALIMENTACAO,
               deletado: Bool = false, divisao: DivisaoDoGasto? = nil) -> GastosDia {
        let g = GastosDia(valor: dec(valor), titulo: "x", categoria: categoria, dia: dia)
        if let divisao { g.divisaoJSON = JSONLivre.texto(de: divisao) }
        ctx.insert(g)
        if deletado { g.deletadoEm = d("20/07") }
        return g
    }

    func grupo3() -> [Participante] {
        [Participante(id: "ana", nome: "Ana"),
         Participante(id: "beto", nome: "Beto")]
    }

    func grupo4() -> [Participante] {
        [Participante(id: "ana", nome: "Ana"),
         Participante(id: "beto", nome: "Beto"),
         Participante(id: "caio", nome: "Caio")]
    }

    func divisaoIgual(_ entre: [String], pagoPor: String = "eu") -> DivisaoDoGasto {
        DivisaoDoGasto(pagoPor: pagoPor, modo: .igual, entre: entre, partes: nil)
    }
    /// Viagem encerrada com `total` gasto no primeiro dia, terminando em
    /// `fimDia`/`mes`. `mediaPorDia` = total ÷ `dias`.
    func viagemComTotal(_ total: String, fimDia: Int, mes: Int = 7, dias: Int = 2,
                        diaria: Decimal = 100, titulo: String = "V",
                        id: UUID = UUID()) -> CicloSoftex {
        let c = ciclo(titulo: titulo, de: fimDia - dias + 1, ate: fimDia, mes: mes, diaria: diaria, id: id)
        gasto(total, em: dia(c, fimDia - dias + 1, mes))
        return c
    }

    /// A mesma viagem de `viagemComTotal`, com grupo de 3 e o gasto dividido
    /// igualmente entre "eu", Ana e Beto.
    func viagemDeGrupoComTotal(_ total: String, fimDia: Int, mes: Int = 7, dias: Int = 2,
                               diaria: Decimal = 100, titulo: String = "V") -> CicloSoftex {
        let c = ciclo(titulo: titulo, de: fimDia - dias + 1, ate: fimDia, mes: mes, diaria: diaria)
        c.definirParticipantes(grupo3())
        gasto(total, em: dia(c, fimDia - dias + 1, mes),
              divisao: divisaoIgual(["eu", "ana", "beto"]))
        c.gasto_total = dec(total)
        return c
    }
    func comparar(_ ciclos: [CicloSoftex], hoje: String = "20/07") -> [ComparacaoViagens.ViagemComparada] {
        ComparacaoViagens.comparar(ciclos, hoje: d(hoje), calendario: cal)
    }

    @Test func entraSoAEncerradaComGastoVivo() {
        let andamento = ciclo(titulo: "Andamento", de: 18, ate: 25)
        gasto("10", em: dia(andamento, 20))
        let futura = ciclo(titulo: "Futura", de: 1, ate: 3, mes: 8)
        gasto("10", em: dia(futura, 1, 8))
        let apagada = ciclo(titulo: "Apagada", de: 1, ate: 3, mes: 6)
        gasto("10", em: dia(apagada, 1, 6))
        apagada.deletadoEm = d("10/07")
        let semGasto = ciclo(titulo: "Sem gasto", de: 5, ate: 8, mes: 6)
        let soApagado = ciclo(titulo: "Só apagado", de: 10, ate: 12, mes: 6)
        gasto("10", em: dia(soApagado, 10, 6), deletado: true)
        let valida = ciclo(titulo: "Válida", de: 1, ate: 4, mes: 7)
        gasto("10", em: dia(valida, 2))

        let lista = comparar([andamento, futura, apagada, semGasto, soApagado, valida])
        #expect(lista.map(\.cicloId) == [valida.id])
        #expect(lista.first?.titulo == "Válida")
    }

    @Test func ordemDoFimMaisRecenteParaAMaisAntiga() {
        let antiga = ciclo(titulo: "Antiga", de: 1, ate: 3, mes: 6)
        gasto("10", em: dia(antiga, 1, 6))
        let recente = ciclo(titulo: "Recente", de: 10, ate: 12, mes: 7)
        gasto("10", em: dia(recente, 10))
        let meio = ciclo(titulo: "Meio", de: 20, ate: 22, mes: 6)
        gasto("10", em: dia(meio, 20, 6))

        let lista = comparar([antiga, recente, meio])
        #expect(lista.map(\.titulo) == ["Recente", "Meio", "Antiga"])
        #expect(lista.first?.fim == DiaCivil.de("2026-07-12"))
    }

    @Test func empateNoFimDesempataPorIdEmQualquerOrdem() {
        let idA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let idB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let idC = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
        let a = viagemComTotal("10", fimDia: 10, dias: 1, titulo: "A", id: idA)
        let b = viagemComTotal("10", fimDia: 10, dias: 1, titulo: "B", id: idB)
        let c = viagemComTotal("10", fimDia: 10, dias: 1, titulo: "C", id: idC)
        let esperado = [idA, idB, idC]

        #expect(comparar([c, a, b]).map(\.cicloId) == esperado)
        #expect(comparar([b, c, a]).map(\.cicloId) == esperado)
    }

    @Test func empateNaDecimaPosicaoCortaSempreAMesmaViagem() {
        let idA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let idB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let idC = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
        var recentes: [CicloSoftex] = []
        for n in 11...19 {
            recentes.append(viagemComTotal("10", fimDia: n, dias: 1, titulo: "R\(n)"))
        }
        let a = viagemComTotal("10", fimDia: 10, dias: 1, titulo: "A", id: idA)
        let b = viagemComTotal("10", fimDia: 10, dias: 1, titulo: "B", id: idB)
        let c = viagemComTotal("10", fimDia: 10, dias: 1, titulo: "C", id: idC)
        let esperado = Array(recentes.map(\.id).reversed()) + [idA]

        let primeira = comparar(recentes + [c, a, b]).map(\.cicloId)
        let segunda = comparar([b, c, a] + recentes).map(\.cicloId)
        #expect(primeira == esperado)
        #expect(segunda == esperado)
        #expect(!primeira.contains(idB))
        #expect(!primeira.contains(idC))
    }

    @Test func gastoApagadoNaoEntraNoTotalNemNaCategoria() {
        let c = ciclo(de: 1, ate: 4)
        gasto("100", em: dia(c, 1), categoria: .ALIMENTACAO)
        gasto("50", em: dia(c, 2), categoria: .TRANSPORTE, deletado: true)
        let v = comparar([c]).first!
        #expect(v.gastoTotal == dec("100"))
        #expect(v.porCategoria == [.ALIMENTACAO: dec("100")])
        #expect(v.porCategoria[.TRANSPORTE] == nil)
    }

    @Test func mediaDividePorTodosOsDiasMesmoComDiaSemGasto() {
        let c = ciclo(de: 1, ate: 4)  // 4 dias
        gasto("200", em: dia(c, 1))
        gasto("200", em: dia(c, 2))
        gasto("200", em: dia(c, 4))  // dia 3 sem gasto
        let v = comparar([c]).first!
        #expect(v.dias == 4)
        #expect(v.gastoTotal == dec("600"))
        #expect(v.mediaPorDia == dec("150"))
    }

    @Test func mediaArredondaEm2Casas() {
        let c = ciclo(de: 1, ate: 3)
        gasto("100", em: dia(c, 1))
        #expect(comparar([c]).first?.mediaPorDia == dec("33.33"))
    }

    @Test func somaDasCategoriasDaOGastoTotal() {
        let c = ciclo(de: 1, ate: 3)
        gasto("100.50", em: dia(c, 1), categoria: .ALIMENTACAO)
        gasto("40.25", em: dia(c, 1), categoria: .TRANSPORTE)
        gasto("9.25", em: dia(c, 2), categoria: .LAZER)
        let v = comparar([c]).first!
        #expect(v.gastoTotal == dec("150"))
        #expect(v.porCategoria.values.reduce(0, +) == v.gastoTotal)
        #expect(v.porCategoria[.LAZER] == dec("9.25"))
    }

    @Test func diasAcimaDaDiariaBateComOResumoViagem() {
        let c = ciclo(de: 1, ate: 4, diaria: 100)
        gasto("150", em: dia(c, 1))   // estourou
        gasto("50", em: dia(c, 2))
        gasto("300", em: dia(c, 3))   // estourou
        // dia 4 sem gasto
        let v = comparar([c]).first!
        let resumo = ResumoViagem(ciclo: c, hoje: d("20/07"), calendario: cal)
        #expect(v.diasAcimaDaDiaria == resumo.diasEstourados)
        #expect(v.diasAcimaDaDiaria == 2)
    }

    @Test func limitaEm10Viagens() {
        var ciclos: [CicloSoftex] = []
        for m in 1...11 {
            ciclos.append(viagemComTotal("50", fimDia: 2, mes: m, titulo: "V\(m)"))
        }
        let lista = comparar(ciclos, hoje: "20/12")
        #expect(lista.count == 10)
        #expect(lista.first?.titulo == "V11")
        #expect(lista.last?.titulo == "V2")
        #expect(!lista.contains { $0.titulo == "V1" })
    }

    @Test func sugestaoComMedias150172210Da175() {
        let a = viagemComTotal("600", fimDia: 5, dias: 4, titulo: "A")   // média 150
        let b = viagemComTotal("688", fimDia: 10, dias: 4, titulo: "B")  // média 172
        let c = viagemComTotal("420", fimDia: 15, dias: 2, titulo: "C")  // média 210
        let lista = comparar([a, b, c])
        #expect(lista.map(\.mediaPorDia) == [dec("210"), dec("172"), dec("150")])
        #expect(ComparacaoViagens.sugestaoDiaria(lista) == dec("175"))
    }

    @Test func sugestaoComUmaViagemOuNenhumaDaNil() {
        #expect(ComparacaoViagens.sugestaoDiaria([]) == nil)
        let a = viagemComTotal("300", fimDia: 5, titulo: "A")
        #expect(ComparacaoViagens.sugestaoDiaria(comparar([a])) == nil)
    }

    @Test func sugestaoUsaSoAs5MaisRecentes() {
        // As 5 mais recentes têm médias 140–180 → mediana 160. A mais antiga
        // (média 500) ficaria fora: com ela a mediana seria 165.
        var ciclos: [CicloSoftex] = []
        for (i, total) in ["360", "340", "320", "300", "280"].enumerated() {
            ciclos.append(viagemComTotal(total, fimDia: 28 - i * 5, mes: 6, titulo: "R\(i)"))
        }
        ciclos.append(viagemComTotal("1000", fimDia: 2, mes: 6, titulo: "Antiga"))
        let lista = comparar(ciclos)
        #expect(lista.count == 6)
        #expect(lista.first?.titulo == "R0")
        #expect(ComparacaoViagens.sugestaoDiaria(lista) == dec("160"))
    }

    /// O caso da regra 7: 3 pessoas, R$ 450 por dia no total e R$ 150 da
    /// parte de "eu". A média é 150 — e, como a diária também é 150, nenhum
    /// dia aparece acima dela.
    @Test func grupoDe3Com450PorDiaDaMedia150ENenhumDiaAcima() {
        let c = ciclo(de: 1, ate: 3, diaria: 150)
        c.definirParticipantes(grupo3())
        let divisao = divisaoIgual(["eu", "ana", "beto"])
        for n in 1...3 {
            gasto("450", em: dia(c, n), divisao: divisao)
        }

        let v = comparar([c]).first!

        #expect(v.gastoTotal == dec("450"))
        #expect(v.mediaPorDia == dec("150"))
        #expect(v.diasAcimaDaDiaria == 0)
        #expect(v.porCategoria == [.ALIMENTACAO: dec("450")])
    }

    /// O mesmo marco da diária no Início: jantar de R$ 200 dividido por 4
    /// conta R$ 50 no total da comparação e na categoria.
    @Test func jantarDe200DivididoPor4Conta50NoTotalENaCategoria() {
        let c = ciclo(de: 1, ate: 2)
        c.definirParticipantes(grupo4())
        gasto("200", em: dia(c, 1),
              divisao: divisaoIgual(["eu", "ana", "beto", "caio"]))

        let v = comparar([c]).first!

        #expect(v.gastoTotal == dec("50"))
        #expect(v.porCategoria == [.ALIMENTACAO: dec("50")])
    }

    /// Quem pagou não muda a conta: mesmo pago por outra pessoa, o gasto
    /// entra só com a parte de "eu".
    @Test func gastoPagoPorOutroContaSoASuaParte() {
        let c = ciclo(de: 1, ate: 2)
        c.definirParticipantes(grupo4())
        gasto("200", em: dia(c, 1),
              divisao: divisaoIgual(["eu", "ana", "beto", "caio"], pagoPor: "ana"))

        let v = comparar([c]).first!

        #expect(v.gastoTotal == dec("50"))
        #expect(v.porCategoria[.ALIMENTACAO] == dec("50"))
    }

    /// Sem grupo a comparação fica como antes, mesmo se um gasto ainda traz
    /// uma divisão antiga.
    @Test func viagemSemGrupoContaOValorInteiroMesmoComDivisaoGuardada() {
        let c = ciclo(de: 1, ate: 2)
        gasto("200", em: dia(c, 1),
              divisao: divisaoIgual(["eu", "ana", "beto", "caio"]))

        let v = comparar([c]).first!

        #expect(v.gastoTotal == dec("200"))
        #expect(v.mediaPorDia == dec("100"))
        #expect(v.porCategoria[.ALIMENTACAO] == dec("200"))
    }

    @Test func gastoSemDivisaoContaInteiroNaViagemComGrupo() {
        let c = ciclo(de: 1, ate: 2)
        c.definirParticipantes(grupo4())
        gasto("200", em: dia(c, 1))

        let v = comparar([c]).first!

        #expect(v.gastoTotal == dec("200"))
        #expect(v.porCategoria[.ALIMENTACAO] == dec("200"))
    }

    @Test func divisaoIlegivelContaInteiraNaViagemComGrupo() {
        let c = ciclo(de: 1, ate: 2)
        c.definirParticipantes(grupo4())
        let g = gasto("200", em: dia(c, 1))
        g.divisaoJSON = "{}"

        let v = comparar([c]).first!

        #expect(v.gastoTotal == dec("200"))
        #expect(v.porCategoria[.ALIMENTACAO] == dec("200"))
    }

    /// A leitura conservadora da divisão a refazer vale para a comparação:
    /// enquanto as partes não fecham o valor novo, conta o valor inteiro.
    @Test func divisaoARefazerContaInteiraNaViagemComGrupo() {
        let c = ciclo(de: 1, ate: 2)
        c.definirParticipantes(grupo4())
        let aRefazer = DivisaoDoGasto(
            pagoPor: "eu", modo: .valores,
            entre: ["eu", "ana"],
            partes: ["eu": dec("80"), "ana": dec("40")]
        )
        gasto("200", em: dia(c, 1), divisao: aRefazer)

        let v = comparar([c]).first!

        #expect(v.gastoTotal == dec("200"))
        #expect(v.porCategoria[.ALIMENTACAO] == dec("200"))
    }

    /// Também com centavos repartidos no modo igual, total e categorias saem
    /// da mesma parte por gasto — a soma das categorias não pode divergir.
    @Test func somaDasCategoriasDaOGastoTotalNaViagemComGrupo() {
        let c = ciclo(de: 1, ate: 3)
        c.definirParticipantes(grupo3())
        let divisao = divisaoIgual(["eu", "ana", "beto"])
        gasto("100", em: dia(c, 1), categoria: .ALIMENTACAO, divisao: divisao)
        gasto("40.25", em: dia(c, 1), categoria: .TRANSPORTE)
        gasto("9.25", em: dia(c, 2), categoria: .LAZER, divisao: divisao)

        let v = comparar([c]).first!

        #expect(v.porCategoria[.ALIMENTACAO] == dec("33.34"))
        #expect(v.porCategoria[.TRANSPORTE] == dec("40.25"))
        #expect(v.porCategoria[.LAZER] == dec("3.09"))
        #expect(v.gastoTotal == dec("76.68"))
        #expect(v.porCategoria.values.reduce(0, +) == v.gastoTotal)
    }

    /// A sugestão não muda de forma: recebe a média já calculada pela parte
    /// de "eu" e aplica a mesma mediana de sempre.
    @Test func sugestaoComDuasViagensDeGrupoDaMedianaDasPartes() {
        let a = viagemDeGrupoComTotal("1800", fimDia: 5, dias: 4, titulo: "A")   // parte 600, média 150
        let b = viagemDeGrupoComTotal("2064", fimDia: 10, dias: 4, titulo: "B")  // parte 688, média 172

        let lista = comparar([a, b])

        #expect(lista.map(\.mediaPorDia) == [dec("172"), dec("150")])
        #expect(ComparacaoViagens.sugestaoDiaria(lista) == dec("165"))
        #expect(ComparacaoViagens.sugestaoDiaria(ciclos: [a, b], hoje: d("20/07"), calendario: cal) == dec("165"))
    }

    @Test func viagemDeConvidadoNaoEntraEPropriaAoLadoEntra() {
        let convidada = viagemComTotal("240", fimDia: 15, dias: 2, titulo: "Convidada")
        convidada.papel = PapelNaViagem.convidado.rawValue
        let propria = viagemComTotal("200", fimDia: 10, dias: 2, titulo: "Própria")

        let lista = comparar([convidada, propria])

        #expect(convidada.ehConvidado)
        #expect(comparar([convidada]).isEmpty)
        #expect(lista.map(\.cicloId) == [propria.id])
    }

    @Test func sugestaoComUmaConvidadaEUmaPropriaDaNil() {
        let convidada = viagemComTotal("240", fimDia: 15, dias: 2, titulo: "Convidada")
        convidada.papel = PapelNaViagem.convidado.rawValue
        let propria = viagemComTotal("200", fimDia: 10, dias: 2, titulo: "Própria")

        let lista = comparar([convidada, propria])

        #expect(lista.map(\.cicloId) == [propria.id])
        #expect(ComparacaoViagens.sugestaoDiaria(lista) == nil)
    }

    @Test func sugestaoComDuasPropriasEUmaConvidadaDaMedianaSoDasProprias() {
        // Médias: convidada 120, próprias 100 e 200. Sem a convidada a mediana
        // é 150; se ela entrasse, a mediana das três seria 120.
        let convidada = viagemComTotal("240", fimDia: 15, dias: 2, titulo: "Convidada")
        convidada.papel = PapelNaViagem.convidado.rawValue
        let propria100 = viagemComTotal("200", fimDia: 10, dias: 2, titulo: "Própria 100")
        let propria200 = viagemComTotal("400", fimDia: 5, dias: 2, titulo: "Própria 200")

        let lista = comparar([convidada, propria100, propria200])

        #expect(lista.count == 2)
        #expect(!lista.contains { $0.cicloId == convidada.id })
        #expect(ComparacaoViagens.sugestaoDiaria(lista) == dec("150"))
    }
}
