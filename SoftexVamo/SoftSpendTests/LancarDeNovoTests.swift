import Testing
import Foundation
import SwiftData
import UIKit
@testable import SoftSpend

/// "Lançar de novo" no detalhe do gasto: a cópia abre como gasto novo no dia
/// de hoje, sem comprovante nem estado do original; em outra moeda, a cotação
/// é pedida de novo. Sem viagem contendo hoje, não há destino.
@MainActor
struct LancarDeNovoTests {
    let container: ModelContainer
    let ctx: ModelContext
    let cal: Calendar
    let userId = "u1"

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Cuiaba")!
        cal = c
    }

    // MARK: Apoio

    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    func diaCivil(_ dia: Int) -> DiaCivil {
        DiaCivil(ano: 2026, mes: 12, dia: dia)!
    }

    func instante(_ dia: Int, hora: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: dia, hour: hora))!
    }

    @discardableResult
    func viagem(titulo: String = "Cuiabá, MT", userId: String? = nil,
                convidada: Bool = false, dias: [DiaCivil], criadoEm: Date? = nil) -> CicloSoftex {
        let ciclo = CicloSoftex(userId: userId ?? self.userId, valor_total: 700,
                                gasto_total: 0, periodo: "13/12 - 15/12", diaria: 100,
                                titulo: titulo, dias: [])
        ciclo.criadoEm = criadoEm ?? instante(1)
        if convidada { ciclo.papel = PapelNaViagem.convidado.rawValue }
        ctx.insert(ciclo)
        for data in dias {
            let dia = DiaSoftex(dia: data, saldo: 100)
            dia.ciclo = ciclo
            ctx.insert(dia)
        }
        try? ctx.save()
        return ciclo
    }

    @discardableResult
    func gasto(titulo: String = "Almoço", valor: Decimal? = nil,
               categoria: Categoria = .ALIMENTACAO, em dia: DiaSoftex) -> GastosDia {
        let gasto = GastosDia(valor: valor ?? dec("43.10"), titulo: titulo,
                              categoria: categoria, dia: dia)
        ctx.insert(gasto)
        try? ctx.save()
        return gasto
    }

    func dia(_ data: DiaCivil, de ciclo: CicloSoftex) -> DiaSoftex? {
        (ciclo.dias ?? []).first { $0.diaCivil == data }
    }

    func defaultsDeTeste() throws -> (UserDefaults, () -> Void) {
        let nome = "LancarDeNovoTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: nome))
        return (defaults, { defaults.removePersistentDomain(forName: nome) })
    }

    // MARK: Cópia

    @Test func copiaEmReaisCopiaCamposSemComprovanteNemId() throws {
        let ciclo = viagem(dias: [diaCivil(10), diaCivil(15)])
        let diaOrigem = try #require(dia(diaCivil(10), de: ciclo))
        let diaHoje = try #require(dia(diaCivil(15), de: ciclo))
        let original = gasto(titulo: "Almoço", valor: dec("43.10"),
                             categoria: .ALIMENTACAO, em: diaOrigem)
        original.backendId = 42
        original.clientId = "cliente-antigo"
        original.syncStatus = .synced
        original.comprovanteUrl = "https://example.com/nota.jpg"
        original.criadoEm = Date(timeIntervalSince1970: 0)
        try ctx.save()
        let gastosAntes = try ctx.fetch(FetchDescriptor<GastosDia>()).count

        let rascunho = RascunhoGasto(copiando: original, dia: diaHoje,
                                     cotacaoAPI: FakeCotacaoAPI())

        #expect(rascunho.titulo == "Almoço")
        #expect(rascunho.valorTexto == "43,10")
        #expect(rascunho.categoria == .ALIMENTACAO)
        #expect(rascunho.dia === diaHoje)
        #expect(rascunho.gastoId == nil)
        #expect(rascunho.editando == false)
        #expect(rascunho.camposEditados.isEmpty)
        #expect(rascunho.temComprovante == false)
        #expect(rascunho.imagem == nil)
        #expect(rascunho.dadosComprovante == nil)
        #expect(rascunho.urlSalva == nil)
        #expect(rascunho.moeda == "BRL")
        #expect(rascunho.valorAntesDaEdicao == 0)
        #expect(rascunho.diaOriginal == nil)
        #expect(rascunho.criadoEm != original.criadoEm)
        // Montar o rascunho não grava nada; só o "Salvar gasto" cria a cópia.
        #expect(try ctx.fetch(FetchDescriptor<GastosDia>()).count == gastosAntes)

        // O original ficou como estava.
        #expect(original.titulo == "Almoço")
        #expect(original.valor == dec("43.10"))
        #expect(original.comprovanteUrl != nil)
        #expect(original.syncStatus == .synced)
    }

    @Test func copiaEmOutraMoedaCopiaMoedaEValorOriginalEPedeCotacaoDeNovo() async throws {
        let (defaults, limpar) = try defaultsDeTeste()
        defer { limpar() }
        let ciclo = viagem(dias: [diaCivil(10), diaCivil(15)])
        let diaOrigem = try #require(dia(diaCivil(10), de: ciclo))
        let diaHoje = try #require(dia(diaCivil(15), de: ciclo))
        let original = gasto(titulo: "Museu", valor: dec("77.63"),
                             categoria: .LAZER, em: diaOrigem)
        original.moedaOriginal = "EUR"
        original.valorOriginal = dec("12.50")
        original.cotacao = dec("6.21")
        original.comprovanteUrl = "https://example.com/nota.jpg"
        try ctx.save()
        let api = FakeCotacaoAPI()
        api.responder("EUR", cotacao: dec("6.30"), data: "2026-12-15")

        let rascunho = RascunhoGasto(copiando: original, dia: diaHoje,
                                     cotacaoAPI: api, defaults: defaults)

        #expect(rascunho.moeda == "EUR")
        #expect(rascunho.valorTexto == "12,50")
        #expect(rascunho.titulo == "Museu")
        #expect(rascunho.categoria == .LAZER)
        #expect(rascunho.gastoId == nil)
        #expect(rascunho.editando == false)
        #expect(rascunho.camposEditados.isEmpty)
        #expect(rascunho.temComprovante == false)
        #expect(rascunho.cotacaoTexto.isEmpty)
        #expect(rascunho.cotacao == nil)
        #expect(rascunho.cotacaoFixada == false)
        #expect(rascunho.origemCotacao == nil)
        #expect(rascunho.faltaCotacao)
        #expect(api.chamadas.isEmpty)

        rascunho.prepararCotacao()
        await rascunho.tarefaCotacao?.value

        #expect(api.chamadas == ["EUR"])
        #expect(rascunho.cotacaoTexto == "6,3")
        #expect(rascunho.origemCotacao == .bancoCentral(data: "2026-12-15"))
        // 12,50 × 6,30 = 78,75: usa a cotação nova, não a 6,21 do original.
        #expect(rascunho.valor == dec("78.75"))
        #expect(rascunho.valor != original.valor)
    }

    @Test func salvarCopiaCriaGastoNovoNaViagemDeHojeENaoAlteraOriginal() async throws {
        let encerrada = viagem(titulo: "Encerrada", dias: [diaCivil(1), diaCivil(5)])
        let atual = viagem(titulo: "Atual", dias: [diaCivil(13), diaCivil(15)])
        let diaOrigem = try #require(dia(diaCivil(1), de: encerrada))
        let diaHoje = try #require(dia(diaCivil(15), de: atual))
        let original = gasto(titulo: "Almoço", valor: dec("43.10"),
                             categoria: .ALIMENTACAO, em: diaOrigem)
        original.backendId = 42
        original.clientId = "cliente-antigo"
        original.syncStatus = .synced
        original.comprovanteUrl = "https://example.com/nota.jpg"
        try ctx.save()
        let viewModel = CiclosViewModel(estaConectado: { true }, observarRede: false)
        viewModel.pedirEnvio = {}
        viewModel.modelContext = ctx
        viewModel.allCiclos = [atual]
        viewModel.atualCiclo = atual
        viewModel.index = 0

        let rascunho = RascunhoGasto(copiando: original, dia: diaHoje,
                                     cotacaoAPI: FakeCotacaoAPI())
        #expect(rascunho.podeSalvar)
        #expect(rascunho.iniciarSalvamento())
        try await rascunho.salvar(em: viewModel)

        #expect(try ctx.fetch(FetchDescriptor<GastosDia>()).count == 2)
        #expect(diaOrigem.gastos.count == 1)
        #expect(diaHoje.gastos.count == 1)
        let copia = try #require(diaHoje.gastos.first)
        #expect(copia.id != original.id)
        #expect(copia.clientId != original.clientId)
        #expect(copia.backendId == nil)
        #expect(copia.syncStatus == .pending)
        #expect(copia.titulo == "Almoço")
        #expect(copia.valor == dec("43.10"))
        #expect(copia.categoria == .ALIMENTACAO)
        #expect(copia.comprovanteUrl == nil)
        #expect(copia.comprovanteDataCriptografado == nil)
        #expect(copia.moedaOriginal == nil)
        #expect(copia.valorOriginal == nil)
        #expect(copia.cotacao == nil)
        // O original ficou onde estava, com o envio e a nota dele.
        #expect(original.dia === diaOrigem)
        #expect(original.backendId == 42)
        #expect(original.clientId == "cliente-antigo")
        #expect(original.syncStatus == .synced)
        #expect(original.comprovanteUrl != nil)
    }

    // MARK: Destino

    @Test func diaDeDestinoEExatamenteHojeNuncaOPrimeiroDia() throws {
        let ciclo = viagem(dias: [diaCivil(13), diaCivil(14), diaCivil(15)])
        let diaOrigem = try #require(dia(diaCivil(13), de: ciclo))
        let original = gasto(em: diaOrigem)

        let destino = try #require(LancarDeNovo.destino(
            gasto: original, ciclos: [ciclo], hoje: instante(14, hora: 15), calendario: cal))

        #expect(destino.ciclo === ciclo)
        #expect(destino.dia.diaCivil == diaCivil(14))
        #expect(destino.dia.diaCivil != diaCivil(13))
    }

    @Test func viagemDoGastoValeQuandoContemHojeMesmoComSobreposicao() throws {
        let maisAntiga = viagem(titulo: "Mais antiga", dias: [diaCivil(10), diaCivil(15)],
                                criadoEm: instante(1))
        let doGasto = viagem(titulo: "Do gasto", dias: [diaCivil(12), diaCivil(15)],
                             criadoEm: instante(2))
        let diaOrigem = try #require(dia(diaCivil(12), de: doGasto))
        let original = gasto(em: diaOrigem)

        // A escolha geral do registro rápido usa a sobreposta que começou
        // primeiro; no "Lançar de novo", a viagem do gasto tem preferência
        // quando ela contém hoje e não é de convidado.
        let destino = try #require(LancarDeNovo.destino(
            gasto: original, ciclos: [maisAntiga, doGasto], hoje: instante(15), calendario: cal))

        #expect(destino.ciclo === doGasto)
        #expect(destino.dia.diaCivil == diaCivil(15))
    }

    @Test func viagemPropriaVenceConvidadaDoGastoQuandoAsDuasContemHoje() throws {
        let convidadaDoGasto = viagem(titulo: "Convidada", convidada: true,
                                      dias: [diaCivil(10), diaCivil(15)], criadoEm: instante(1))
        let propria = viagem(titulo: "Própria", dias: [diaCivil(12), diaCivil(15)],
                             criadoEm: instante(2))
        let diaOrigem = try #require(dia(diaCivil(10), de: convidadaDoGasto))
        let original = gasto(em: diaOrigem)

        let destino = try #require(LancarDeNovo.destino(
            gasto: original, ciclos: [convidadaDoGasto, propria], hoje: instante(15), calendario: cal))

        #expect(destino.ciclo === propria)
        #expect(destino.dia.diaCivil == diaCivil(15))
    }

    @Test func convidadaDoGastoValeQuandoNaoHaPropriaContendoHoje() throws {
        let convidadaMaisAntiga = viagem(titulo: "Convidada antiga", convidada: true,
                                         dias: [diaCivil(10), diaCivil(15)], criadoEm: instante(1))
        let convidadaDoGasto = viagem(titulo: "Convidada do gasto", convidada: true,
                                      dias: [diaCivil(12), diaCivil(15)], criadoEm: instante(2))
        let diaOrigem = try #require(dia(diaCivil(12), de: convidadaDoGasto))
        let original = gasto(em: diaOrigem)

        let destino = try #require(LancarDeNovo.destino(
            gasto: original, ciclos: [convidadaMaisAntiga, convidadaDoGasto],
            hoje: instante(15), calendario: cal))

        #expect(destino.ciclo === convidadaDoGasto)
        #expect(destino.dia.diaCivil == diaCivil(15))
    }

    @Test func viagemEncerradaVaiParaAViagemQueContemHoje() throws {
        let encerrada = viagem(titulo: "Encerrada", dias: [diaCivil(1), diaCivil(5)])
        let atual = viagem(titulo: "Atual", dias: [diaCivil(13), diaCivil(14), diaCivil(15)])
        let diaOrigem = try #require(dia(diaCivil(1), de: encerrada))
        let original = gasto(em: diaOrigem)

        let destino = try #require(LancarDeNovo.destino(
            gasto: original, ciclos: [encerrada, atual], hoje: instante(14), calendario: cal))

        #expect(destino.ciclo === atual)
        #expect(destino.dia.diaCivil == diaCivil(14))
    }

    @Test func semViagemContendoHojeNaoTemDestinoEMostraAFrase() throws {
        let encerrada = viagem(titulo: "Encerrada", dias: [diaCivil(1), diaCivil(5)])
        let futura = viagem(titulo: "Futura", dias: [diaCivil(20), diaCivil(22)])
        let diaOrigem = try #require(dia(diaCivil(1), de: encerrada))
        let original = gasto(em: diaOrigem)

        let destino = LancarDeNovo.destino(
            gasto: original, ciclos: [encerrada, futura], hoje: instante(14), calendario: cal)

        #expect(destino == nil)
        #expect(LancarDeNovo.avisoSemViagemHoje ==
            "Hoje não está em nenhuma viagem. Crie a viagem para lançar este gasto de novo.")
    }
}
