import Testing
import Foundation
import SwiftData
@testable import SoftSpend

@MainActor
struct FormularioViagemTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()

    func d(_ dia: Int, _ mes: Int = 7) -> Date {
        cal.date(from: DateComponents(year: 2026, month: mes, day: dia, hour: 10))!
    }
    func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    func formulario(ida: Int = 20, volta: Int = 25) -> FormularioViagem {
        FormularioViagem(ida: d(ida), volta: d(volta), calendario: cal, hoje: d(20))
    }

    // MARK: Dias

    @Test func contaIdaEVolta() {
        #expect(formulario().dias == 6)
        #expect(formulario(ida: 20, volta: 20).dias == 1)
        #expect(FormularioViagem(ida: d(25), volta: d(20), calendario: cal, hoje: d(20)).dias == 0)
    }

    // MARK: Campos ligados

    @Test func diaria450EmSeisDiasDaTotal2700() {
        var f = formulario()
        f.editarDiaria("450")
        #expect(f.total == 2700)
        #expect(f.totalTexto == "2.700,00")
        #expect(f.diariaTexto == "450")
        #expect(f.ultimoEditado == .diaria)
    }

    @Test func totalCalculaDiaria() {
        var f = formulario()
        f.editarTotal("2.700,00")
        #expect(f.diariaTexto == "450,00")
        #expect(f.totalTexto == "2.700,00")
        #expect(f.ultimoEditado == .total)
    }

    @Test func totalQueNaoDivideArredondaSoADiaria() {
        var f = formulario(ida: 20, volta: 22)
        f.editarTotal("1000")
        #expect(f.diariaTexto == "333,33")
        #expect(f.total == 1000)
    }

    @Test func limparUmCampoLimpaOOutro() {
        var f = formulario()
        f.editarTotal("2700")
        f.editarTotal("")
        #expect(f.diariaTexto == "")
        #expect(f.total == nil)
    }

    /// Diária digitada (diária fixa): mudar as datas mantém a diária e recalcula o total.
    @Test func mudarDatasComDiariaDigitadaMantemADiaria() {
        var f = formulario()
        f.editarDiaria("450")
        f.mudarVolta(d(28)) // 9 dias
        #expect(f.diaria == 450)
        #expect(f.totalTexto == "4.050,00")
        f.mudarIda(d(26)) // 26 a 28 = 3 dias
        #expect(f.diaria == 450)
        #expect(f.totalTexto == "1.350,00")
    }

    /// Total digitado (valor cheio da viagem): mudar as datas mantém o total e recalcula a diária.
    @Test func mudarDatasComTotalDigitadoMantemOTotal() {
        var f = formulario()
        f.editarTotal("2700")
        f.mudarVolta(d(28)) // 9 dias
        #expect(f.total == 2700)
        #expect(f.diariaTexto == "300,00")
        f.mudarIda(d(26)) // 26 a 28 = 3 dias
        #expect(f.diariaTexto == "900,00")
    }

    /// Viagem antiga aberta para editar (nada digitado ainda): vale o total, como antes.
    @Test func mudarDatasSemCampoDigitadoMantemOTotal() {
        var f = FormularioViagem(ida: d(20), volta: d(25), total: 2700, calendario: cal, hoje: d(20))
        f.mudarVolta(d(28))
        #expect(f.total == 2700)
        #expect(f.diariaTexto == "300,00")
    }

    /// A última edição é a que vale: digitou a diária e depois o total, o total fica.
    @Test func ultimaEdicaoDecideQualCampoFica() {
        var f = formulario()
        f.editarDiaria("450")
        f.editarTotal("2700")
        f.mudarVolta(d(28))
        #expect(f.total == 2700)
        #expect(f.diariaTexto == "300,00")
    }

    @Test func idaDepoisDaVoltaEmpurraAVolta() {
        var f = formulario()
        f.mudarIda(d(27))
        #expect(cal.isDate(f.volta, inSameDayAs: d(27)))
        #expect(f.dias == 1)
    }

    @Test func formatarCamposNormalizaOTexto() {
        var f = formulario()
        f.editarDiaria("450")
        f.formatarCampos()
        #expect(f.diariaTexto == "450,00")
        #expect(f.totalTexto == "2.700,00")
    }

    @Test func edicaoComecaPeloTotal() {
        let f = FormularioViagem(ida: d(20), volta: d(25), total: 2700, destino: "Cuiabá, MT", calendario: cal, hoje: d(20))
        #expect(f.totalTexto == "2.700,00")
        #expect(f.diariaTexto == "450,00")
        #expect(f.ultimoEditado == nil)
    }

    // MARK: Validação

    @Test func validacao() {
        var f = formulario()
        #expect(f.erro == "Informe o destino")
        f.destino = "   "
        #expect(f.erro == "Informe o destino")
        f.destino = "Cuiabá, MT"
        #expect(f.erro == "Informe o total ou a diária")
        f.editarTotal("0")
        #expect(f.erro == "Informe o total ou a diária")
        f.editarDiaria("450")
        #expect(f.erro == nil)

        var invertido = FormularioViagem(ida: d(25), volta: d(20), calendario: cal, hoje: d(20))
        invertido.destino = "Recife"
        invertido.editarTotal("100")
        #expect(invertido.erro == "A volta precisa ser no dia da ida ou depois")
    }

    // MARK: Teto de valor do servidor

    /// `max_digits=10, decimal_places=2` nos DTOs: R$ 99.999.999,99 ainda
    /// salva; acima disso o servidor devolve 422 e a viagem inteira ficava
    /// tentando subir para sempre — o formulário bloqueia antes de gravar.
    @Test func totalNoTetoDoServidorSalva() async throws {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ModelContext(container)

        var f = formulario()
        f.destino = "Cuiabá, MT"
        f.editarTotal("99.999.999,99")
        #expect(f.erro == nil)
        let total = try #require(f.total)

        try await vm.createNewCiclo(inicio: f.idaDia, fim: f.voltaDia, totalValue: total, titulo: f.destino)

        #expect(vm.allCiclos.first?.valor_total == dec("99999999.99"))
    }

    @Test func totalAcimaDoTetoDoServidorBloqueia() {
        var f = formulario()
        f.destino = "Cuiabá, MT"
        f.editarTotal("100.000.000,00")
        #expect(f.erro == "O valor máximo é R$ 99.999.999,99")
    }

    /// O buraco do zero a mais na diária: o total recalculado (diária × dias)
    /// é o que passa do teto — R$ 5 milhões/dia numa viagem de 30 dias.
    @Test func diariaQueVezesOsDiasPassaDoTetoBloqueia() {
        var f = FormularioViagem(ida: d(1), volta: d(30), calendario: cal, hoje: d(20)) // 30 dias
        f.destino = "Cuiabá, MT"
        f.editarDiaria("5.000.000")
        #expect(f.total == dec("150000000"))
        #expect(f.erro == "O valor máximo é R$ 99.999.999,99")
    }

    /// Diária alta que, vezes os dias, ainda cabe no teto continua livre.
    @Test func diariaNoTetoComUmDiaPassa() {
        var f = FormularioViagem(ida: d(20), volta: d(20), calendario: cal, hoje: d(20)) // 1 dia
        f.destino = "Cuiabá, MT"
        f.editarDiaria("99.999.999,99")
        #expect(f.erro == nil)
    }

    // MARK: Janela de datas (servidor: hoje ± 5 anos)

    /// Ida a `anosPermitidos` anos de hoje ainda salva; um dia além, o
    /// servidor recusaria os dias (422) e a viagem inteira ficava tentando
    /// subir para sempre — o formulário bloqueia antes de gravar.
    @Test func idaNoLimiteDaJanelaSalvaEUmDiaAlemNao() {
        let hoje = d(20)
        let noLimite = cal.date(byAdding: .year, value: -FormularioViagem.anosPermitidos, to: hoje)!
        let alem = cal.date(byAdding: .day, value: -1, to: noLimite)!

        var dentro = FormularioViagem(ida: noLimite, volta: d(25), calendario: cal, hoje: hoje)
        dentro.destino = "Cuiabá, MT"
        dentro.editarTotal("600")
        #expect(dentro.erro == nil)

        var fora = FormularioViagem(ida: alem, volta: d(25), calendario: cal, hoje: hoje)
        fora.destino = "Cuiabá, MT"
        fora.editarTotal("600")
        #expect(fora.erro == "Escolha datas até 4 anos antes ou depois de hoje")
    }

    /// O mesmo para a volta no futuro: 4 anos de hoje passa, 4 anos e 1 dia não.
    @Test func voltaNoLimiteDaJanelaSalvaEUmDiaAlemNao() {
        let hoje = d(20)
        let noLimite = cal.date(byAdding: .year, value: FormularioViagem.anosPermitidos, to: hoje)!
        let alem = cal.date(byAdding: .day, value: 1, to: noLimite)!

        var dentro = FormularioViagem(ida: hoje, volta: noLimite, calendario: cal, hoje: hoje)
        dentro.destino = "Cuiabá, MT"
        dentro.editarTotal("60.000") // 4 anos de diária acima de R$ 0,01
        #expect(dentro.erro == nil)

        var fora = FormularioViagem(ida: hoje, volta: alem, calendario: cal, hoje: hoje)
        fora.destino = "Cuiabá, MT"
        fora.editarTotal("60.000")
        #expect(fora.erro == "Escolha datas até 4 anos antes ou depois de hoje")
    }

    // MARK: Edição de viagem antiga (a janela só vale para a data que mudou)

    /// Viagem com ida a 4 anos e 6 meses de hoje (o servidor aceita até 5):
    /// sem mudar nenhuma data, trocar o destino ou o total salva — antes a
    /// janela barrava a edição inteira.
    @Test func edicaoDeViagemAntigaSemMudarDatasSalva() {
        let hoje = d(20)
        let idaOriginal = cal.date(byAdding: .month, value: -54, to: hoje)! // 4 anos e 6 meses
        let voltaOriginal = cal.date(byAdding: .day, value: 7, to: idaOriginal)!

        var f = FormularioViagem(ida: idaOriginal, volta: voltaOriginal, total: 2700,
                                 destino: "Cuiabá, MT", calendario: cal, hoje: hoje,
                                 datasOriginais: (ida: idaOriginal, volta: voltaOriginal))
        #expect(f.erro == nil)
        f.destino = "Recife, PE"
        f.editarTotal("3.000")
        #expect(f.erro == nil)

        // Sem as datas originais (como era antes), a mesma viagem não salva.
        let semOriginal = FormularioViagem(ida: idaOriginal, volta: voltaOriginal, total: 2700,
                                           destino: "Cuiabá, MT", calendario: cal, hoje: hoje)
        #expect(semOriginal.erro == "Escolha datas até 4 anos antes ou depois de hoje")
    }

    /// A exceção cobre só a data gravada: mudar a volta para fora da janela
    /// bloqueia com a mesma frase.
    @Test func edicaoDeViagemAntigaMudarVoltaParaForaDaJanelaBloqueia() {
        let hoje = d(20)
        let idaOriginal = cal.date(byAdding: .month, value: -54, to: hoje)!
        let voltaOriginal = cal.date(byAdding: .day, value: 7, to: idaOriginal)!

        var f = FormularioViagem(ida: idaOriginal, volta: voltaOriginal, total: 60.000,
                                 destino: "Cuiabá, MT", calendario: cal, hoje: hoje,
                                 datasOriginais: (ida: idaOriginal, volta: voltaOriginal))
        f.mudarVolta(cal.date(byAdding: .day, value: 1, to: f.intervaloDatas.upperBound)!)
        #expect(f.erro == "Escolha datas até 4 anos antes ou depois de hoje")
    }

    /// Mudar a ida para outra data fora da janela bloqueia do mesmo jeito;
    /// a volta original, que não mudou, não interfere.
    @Test func edicaoDeViagemAntigaMudarIdaParaForaDaJanelaBloqueia() {
        let hoje = d(20)
        let idaOriginal = cal.date(byAdding: .month, value: -54, to: hoje)!
        let voltaOriginal = cal.date(byAdding: .day, value: 7, to: idaOriginal)!

        var f = FormularioViagem(ida: idaOriginal, volta: voltaOriginal, total: 2700,
                                 destino: "Cuiabá, MT", calendario: cal, hoje: hoje,
                                 datasOriginais: (ida: idaOriginal, volta: voltaOriginal))
        f.mudarIda(cal.date(byAdding: .year, value: -5, to: hoje)!)
        #expect(f.erro == "Escolha datas até 4 anos antes ou depois de hoje")
    }

    /// O `DatePicker` da ida precisa conter a data gravada, mesmo fora da
    /// janela; na viagem nova, `intervaloIda` é a própria janela.
    @Test func intervaloIdaContemAIdaOriginalForaDaJanela() {
        let hoje = d(20)
        let idaOriginal = cal.date(byAdding: .month, value: -54, to: hoje)!
        let voltaOriginal = cal.date(byAdding: .day, value: 7, to: idaOriginal)!

        let f = FormularioViagem(ida: idaOriginal, volta: voltaOriginal, total: 2700,
                                 destino: "Cuiabá, MT", calendario: cal, hoje: hoje,
                                 datasOriginais: (ida: idaOriginal, volta: voltaOriginal))
        let diaOriginal = cal.startOfDay(for: idaOriginal)
        #expect(!f.intervaloDatas.contains(diaOriginal))
        #expect(f.intervaloIda.contains(diaOriginal))
        #expect(f.intervaloVolta.contains(diaOriginal))
        #expect(f.intervaloVolta.lowerBound == diaOriginal) // a volta continua começando na ida

        let novo = formulario()
        #expect(novo.intervaloIda == novo.intervaloDatas)
    }

    // MARK: Diária mínima (servidor: gt=0)

    /// R$ 1 em 200 dias arredonda a R$ 0,01 e salva; em 201 dá 0,00 e o
    /// servidor recusaria a diária (`gt=0`) — bloqueia com a frase.
    @Test func diariaDeUmCentavoSalvaEAbaixoDelNao() {
        let hoje = d(20)
        var em200 = FormularioViagem(ida: hoje, volta: cal.date(byAdding: .day, value: 199, to: hoje)!,
                                   calendario: cal, hoje: hoje)
        em200.destino = "Cuiabá, MT"
        em200.editarTotal("1,00")
        #expect(em200.dias == 200)
        #expect(em200.erro == nil)

        var em201 = FormularioViagem(ida: hoje, volta: cal.date(byAdding: .day, value: 200, to: hoje)!,
                                   calendario: cal, hoje: hoje)
        em201.destino = "Cuiabá, MT"
        em201.editarTotal("1,00")
        #expect(em201.dias == 201)
        #expect(em201.erro == "A diária ficaria abaixo de R$ 0,01. Aumente o total ou encurte a viagem")
    }

    // MARK: Leitura em pt-BR

    @Test func leValoresEmPtBR() {
        #expect(lerValorDigitado("2.700,00") == 2700)
        #expect(lerValorDigitado("450") == 450)
        #expect(lerValorDigitado("147,70") == dec("147.70"))
        #expect(lerValorDigitado("R$ 1.183,00") == 1183)
        #expect(lerValorDigitado("1.234.567") == 1234567)
        #expect(lerValorDigitado("2.700") == 2700)
        #expect(lerValorDigitado("450,") == 450)
        // Teclado decimal de aparelho em inglês usa ponto.
        #expect(lerValorDigitado("450.50") == dec("450.50"))
        #expect(lerValorDigitado("10,555") == dec("10.56"))
        #expect(lerValorDigitado("") == nil)
        #expect(lerValorDigitado("abc") == nil)
        #expect(lerValorDigitado("1,2,3") == nil)
    }

    @Test func leValorColadoEmFormatoAmericano() {
        #expect(lerValorDigitado("1,234.56") == dec("1234.56"))
        #expect(lerValorDigitado("R$ 1,234.56") == dec("1234.56"))
        #expect(lerValorDigitado("1,234,567.89") == dec("1234567.89"))
        #expect(lerValorDigitado("12,345.6") == dec("12345.60"))
        #expect(lerValorDigitado("1.234,56") == dec("1234.56"))
    }

    // MARK: Salvar

    @Test func criarViagemDeSeisDiasDigitandoSoADiariaSalvaTotal2700() async throws {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ModelContext(container)

        var f = FormularioViagem(ida: d(20), volta: d(25), calendario: cal, hoje: d(20))
        f.destino = "Cuiabá, MT"
        f.editarDiaria("450")
        #expect(f.erro == nil)
        let total = try #require(f.total)

        try await vm.createNewCiclo(inicio: f.idaDia, fim: f.voltaDia, totalValue: total, titulo: f.destino)

        let ciclo = try #require(vm.allCiclos.first)
        #expect(ciclo.valor_total == 2700)
        #expect(ciclo.diaria == 450)
        #expect((ciclo.dias ?? []).count == 6)
    }

    /// Criar uma viagem no período de outra em andamento não tira a atual do
    /// lugar: o início e a viagem aberta continuam sendo a primeira.
    @Test func criarViagemNoPeriodoDeOutraMantemAAtiva() async throws {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ModelContext(container)
        let cal = Calendar.current
        let hoje = cal.startOfDay(for: .now)
        func dias(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: hoje)! }

        try await vm.createNewCiclo(startDate: dias(-2), endDate: dias(3), totalValue: 600, titulo: "Em andamento")
        try await vm.createNewCiclo(startDate: hoje, endDate: dias(5), totalValue: 600, titulo: "Nova")

        #expect(vm.allCiclos.count == 2)
        #expect(vm.cicloInicio?.titulo == "Em andamento")
        #expect(vm.atualCiclo.titulo == "Em andamento")
    }
}

@MainActor
struct ViagensTests {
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

    func d(_ dia: Int, _ mes: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: mes, day: dia, hour: 10))!
    }

    func ciclo(_ titulo: String, _ mes: Int, _ ini: Int, _ fim: Int) -> CicloSoftex {
        let c = CicloSoftex(valor_total: 1000, gasto_total: 0, periodo: "", diaria: 100, titulo: titulo, dias: [])
        ctx.insert(c)
        for n in ini...fim {
            let dia = DiaSoftex(data: d(n, mes), fuso: cal.timeZone, saldo: 100)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }

    @Test func separaAgoraProximasEAnteriores() {
        let recife = ciclo("Recife, PE", 4, 14, 19)
        let cuiaba = ciclo("Cuiabá, MT", 7, 20, 25)
        let poa = ciclo("Porto Alegre, RS", 6, 2, 6)
        let rio = ciclo("Rio de Janeiro, RJ", 9, 1, 3)
        let bh = ciclo("Belo Horizonte, MG", 8, 10, 12)
        let todos = [recife, cuiaba, poa, rio, bh]
        let hoje = d(23, 7)

        let agora = cicloDoInicio(todos, hoje: hoje, calendario: cal)
        #expect(agora?.id == cuiaba.id)
        let g = gruposViagens(todos, agora: agora, hoje: hoje, calendario: cal)
        #expect(g.proximas.map(\.titulo) == ["Belo Horizonte, MG", "Rio de Janeiro, RJ"])
        #expect(g.anteriores.map(\.titulo) == ["Porto Alegre, RS", "Recife, PE"])
    }

    @Test func intervaloSemDiasUsaOPeriodo() {
        let c = CicloSoftex(valor_total: 1000, gasto_total: 0, periodo: "28/12 - 02/01", diaria: 100, titulo: "Natal, RN")
        c.criadoEm = d(1, 12)
        ctx.insert(c)
        let intervalo = intervaloViagem(c, calendario: cal)
        #expect(intervalo?.ini == DiaCivil.de("2026-12-28"))
        #expect(intervalo?.fim == DiaCivil.de("2027-01-02"))
    }
}
