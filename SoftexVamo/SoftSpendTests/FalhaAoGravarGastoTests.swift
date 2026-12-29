import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Save que falha as primeiras `vezes` chamadas e depois grava de verdade.
@MainActor
final class SaveQueFalha {
    private var restantes: Int
    private(set) var chamadas = 0

    init(vezes: Int) { restantes = vezes }

    func salvar(_ contexto: ModelContext) throws {
        chamadas += 1
        if restantes > 0 {
            restantes -= 1
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        }
        try contexto.save()
    }
}

/// Gasto novo ou apagado cuja gravação no aparelho falha é desfeito: nada
/// sobe num save posterior, nenhum gasto duplica no segundo toque e o total
/// da viagem volta ao de antes. Só esta operação é desfeita (sem `rollback`).
@MainActor
struct FalhaAoGravarGastoTests {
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

    func cenario(gastoTotal: Decimal = 40) throws -> (ciclo: CicloSoftex, dia: DiaSoftex) {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 200, gasto_total: gastoTotal,
            periodo: "21/07 - 22/07", diaria: 100, titulo: "Recife, PE", dias: []
        )
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)

        let dia = DiaSoftex(dia: DiaCivil.de("2026-07-21"), saldo: 100)
        dia.backendId = 50
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo

        try ctx.save()
        return (ciclo, dia)
    }

    func viewModel(em ciclo: CicloSoftex,
                   armazem: ArmazemDeChaveFalso = ArmazemDeChaveFalso(),
                   save: SaveQueFalha? = nil,
                   falharFetch: (@MainActor (String) -> Bool)? = nil) -> CiclosViewModel {
        let vm: CiclosViewModel
        if let save {
            vm = CiclosViewModel(
                estaConectado: { false }, observarRede: false,
                falharFetch: falharFetch,
                crypto: ComprovanteCrypto(armazem: armazem),
                salvarModelContext: { try save.salvar($0) }
            )
        } else {
            vm = CiclosViewModel(
                estaConectado: { false }, observarRede: false,
                falharFetch: falharFetch,
                crypto: ComprovanteCrypto(armazem: armazem)
            )
        }
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return vm
    }

    /// O que está gravado de verdade (outro contexto, sem as pendências do `ctx`).
    func gastosGravados() throws -> [GastosDia] {
        try ModelContext(container).fetch(FetchDescriptor<GastosDia>())
    }

    func totalGravado() throws -> Decimal {
        try #require(try ModelContext(container).fetch(FetchDescriptor<CicloSoftex>()).first).gasto_total
    }

    /// Gasto já salvo no dia, com o total da viagem somando o valor dele.
    func gastoSalvo(no dia: DiaSoftex, valor: Decimal = 25) throws -> GastosDia {
        let gasto = GastosDia(valor: valor, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(gasto)
        dia.ciclo?.gasto_total += valor
        try ctx.save()
        return gasto
    }

    // MARK: Criar

    @Test func saveQueFalhaNoCriarDesfazOGastoEOTotal() async throws {
        let (ciclo, dia) = try cenario()
        let save = SaveQueFalha(vezes: 1)
        let vm = viewModel(em: ciclo, save: save)

        do {
            try await vm.createNewGasto(title: "Almoço", value: 25, dia: dia, categoria: .ALIMENTACAO)
            Issue.record("esperava a falha ao salvar")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }

        #expect(try ctx.fetch(FetchDescriptor<GastosDia>()).isEmpty)
        #expect(dia.gastos.isEmpty)
        #expect(ciclo.gasto_total == 40)
        #expect(vm.atualCiclo.gasto_total == 40)

        // A pessoa libera espaço e toca de novo: um gasto só, somado uma vez.
        try await vm.createNewGasto(title: "Almoço", value: 25, dia: dia, categoria: .ALIMENTACAO)

        #expect(save.chamadas == 2)
        let gravados = try gastosGravados()
        #expect(gravados.count == 1)
        #expect(gravados.first?.valor == 25)
        #expect(try totalGravado() == 65)
        #expect(dia.gastos.count == 1)
    }

    /// Ela desiste e fecha o formulário: o próximo save de outra coisa não
    /// grava o gasto que a tela disse não ter salvo.
    @Test func gastoQueFalhouNaoSobeNoProximoSave() async throws {
        let (ciclo, dia) = try cenario()
        let vm = viewModel(em: ciclo, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.createNewGasto(title: "Almoço", value: 25, dia: dia, categoria: .ALIMENTACAO)
        }

        ciclo.titulo = "Recife, PE (editada)"
        try ctx.save()

        #expect(try gastosGravados().isEmpty)
        #expect(try totalGravado() == 40)
    }

    @Test func chaveIndisponivelNoCriarNaoDeixaGastoParaOProximoSave() async throws {
        let (ciclo, dia) = try cenario()
        let armazem = ArmazemDeChaveFalso()
        armazem.indisponivel = true
        let vm = viewModel(em: ciclo, armazem: armazem)

        await #expect(throws: ComprovanteCryptoError.keyNotAvailable) {
            try await vm.createNewGasto(
                title: "Almoço", value: 25, dia: dia, categoria: .ALIMENTACAO,
                comprovante: Data([1, 2, 3])
            )
        }

        #expect(try ctx.fetch(FetchDescriptor<GastosDia>()).isEmpty)
        #expect(dia.gastos.isEmpty)
        #expect(ciclo.gasto_total == 40)

        try ctx.save()

        #expect(try gastosGravados().isEmpty)
        #expect(try totalGravado() == 40)
    }

    // MARK: Apagar

    @Test func saveQueFalhaNoApagarDevolveOGastoEOTotal() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoSalvo(no: dia)
        gasto.backendId = 900
        gasto.syncStatus = .synced
        gasto.tentativas = 1
        try ctx.save()
        let save = SaveQueFalha(vezes: 1)
        let vm = viewModel(em: ciclo, save: save)

        do {
            try await vm.deleteGasto(gastoID: gasto.id)
            Issue.record("esperava a falha ao salvar")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }

        #expect(gasto.deletadoEm == nil)
        #expect(gasto.syncStatus == .synced)
        #expect(gasto.tentativas == 1)
        #expect(ciclo.gasto_total == 25)

        // Segundo toque, com save bom: apaga e desconta uma vez só.
        try await vm.deleteGasto(gastoID: gasto.id)

        #expect(save.chamadas == 2)
        let gravado = try #require(try gastosGravados().first)
        #expect(gravado.deletadoEm != nil)
        #expect(gravado.syncStatus == .pending)
        #expect(try totalGravado() == 0)
    }

    /// Gasto parado (P4): o `recomecar` do apagar mexe em quatro campos; com
    /// o save falhando, os quatro voltam como estavam.
    @Test func saveQueFalhaNoApagarParadoDevolveOEstadoDoEnvio() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoSalvo(no: dia)
        let prazo = Date(timeIntervalSince1970: 1_790_000_000)
        gasto.syncStatus = .failed
        gasto.tentativas = 3
        gasto.proximaTentativaEm = prazo
        gasto.syncError = PoliticaDeReenvio.erroParouDeEnviar
        try ctx.save()
        let vm = viewModel(em: ciclo, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.deleteGasto(gastoID: gasto.id)
        }

        #expect(gasto.deletadoEm == nil)
        #expect(gasto.syncStatus == .failed)
        #expect(gasto.tentativas == 3)
        #expect(gasto.proximaTentativaEm == prazo)
        #expect(gasto.syncError == PoliticaDeReenvio.erroParouDeEnviar)
        #expect(ciclo.gasto_total == 25)

        try ctx.save()
        #expect(try totalGravado() == 25)
        #expect(try #require(try gastosGravados().first).deletadoEm == nil)
    }

    // MARK: Editar

    /// Segundo dia da viagem do `cenario`.
    func outroDia(em ciclo: CicloSoftex) throws -> DiaSoftex {
        let dia = DiaSoftex(dia: DiaCivil.de("2026-07-22"), saldo: 100)
        dia.backendId = 51
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()
        return dia
    }

    /// Gasto de R$ 50 já enviado, com o total somando e o saldo do dia descontando.
    func gastoEnviado(no dia: DiaSoftex) throws -> GastosDia {
        let gasto = try gastoSalvo(no: dia, valor: 50)
        gasto.backendId = 900
        gasto.syncStatus = .synced
        dia.saldo -= 50
        try ctx.save()
        return gasto
    }

    @Test func saveQueFalhaNoEditarVoltaOGastoOTotalEOSaldo() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoEnviado(no: dia)
        let save = SaveQueFalha(vezes: 1)
        let vm = viewModel(em: ciclo, save: save)

        do {
            try await vm.editGasto(gastoId: gasto.id, novoDia: dia, titulo: "Jantar",
                                   value: 80, categoria: .TRANSPORTE)
            Issue.record("esperava a falha ao salvar")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }

        #expect(gasto.valor == 50)
        #expect(gasto.titulo == "Almoço")
        #expect(gasto.categoria == .ALIMENTACAO)
        #expect(gasto.syncStatus == .synced)
        #expect(ciclo.gasto_total == 50)
        #expect(dia.saldo == 50)

        // Ela desiste: o próximo save de outra coisa não grava a edição.
        ciclo.titulo = "Recife, PE (editada)"
        try ctx.save()
        let gravado = try #require(try gastosGravados().first)
        #expect(gravado.valor == 50)
        #expect(gravado.titulo == "Almoço")
        #expect(try totalGravado() == 50)

        // Toca de novo com espaço: a diferença entra uma vez só.
        try await vm.editGasto(gastoId: gasto.id, novoDia: dia, titulo: "Jantar",
                               value: 80, categoria: .TRANSPORTE)
        #expect(save.chamadas == 2)
        #expect(try #require(try gastosGravados().first).valor == 80)
        #expect(try totalGravado() == 80)
        #expect(dia.saldo == 20)
        #expect(gasto.syncStatus == .pending)
    }

    @Test func saveQueFalhaAoMoverDeDiaVoltaAoDiaAntigoComOsDoisSaldos() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let outro = try outroDia(em: ciclo)
        let gasto = try gastoEnviado(no: dia)
        let vm = viewModel(em: ciclo, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.editGasto(gastoId: gasto.id, novoDia: outro, titulo: "Almoço",
                                   value: 80, categoria: .ALIMENTACAO)
        }

        #expect(gasto.dia === dia)
        #expect(dia.gastos.contains { $0.id == gasto.id })
        #expect(!outro.gastos.contains { $0.id == gasto.id })
        #expect(dia.saldo == 50)
        #expect(outro.saldo == 100)
        #expect(gasto.valor == 50)
        #expect(ciclo.gasto_total == 50)

        try ctx.save()
        let gravado = try #require(try gastosGravados().first)
        #expect(gravado.dia?.backendId == 50)
        #expect(try totalGravado() == 50)
    }

    @Test func saveQueFalhaNoEditarVoltaMoedaDivisaoEQuemPagou() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoSalvo(no: dia, valor: Decimal(string: "62.10")!)
        let divisao = #"{"pago_por":"eu","modo":"igual","entre":["eu","p1a2b3c4d"]}"#
        gasto.moedaOriginal = "EUR"
        gasto.valorOriginal = 10
        gasto.cotacao = Decimal(string: "6.21")!
        gasto.divisaoJSON = divisao
        gasto.pagoPor = QuemPagou.proprio.rawValue
        gasto.pagoPorMexido = false
        gasto.syncStatus = .synced
        try ctx.save()
        let vm = viewModel(em: ciclo, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.editGasto(gastoId: gasto.id, novoDia: dia, titulo: "Almoço",
                                   value: 70, categoria: .ALIMENTACAO,
                                   moeda: .reais, divisao: .remover, quemPagou: .definir(nil))
        }

        #expect(gasto.moedaOriginal == "EUR")
        #expect(gasto.valorOriginal == 10)
        #expect(gasto.cotacao == Decimal(string: "6.21")!)
        #expect(gasto.divisaoJSON == divisao)
        #expect(gasto.pagoPor == QuemPagou.proprio.rawValue)
        #expect(gasto.pagoPorMexido == false)
        #expect(gasto.valor == Decimal(string: "62.10")!)
        #expect(gasto.syncStatus == .synced)
    }

    /// Gasto parado (P4) editado com save que falha continua parado.
    @Test func saveQueFalhaNoEditarParadoDevolveOEstadoDoEnvio() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoSalvo(no: dia, valor: 50)
        let prazo = Date(timeIntervalSince1970: 1_790_000_000)
        gasto.syncStatus = .failed
        gasto.tentativas = 3
        gasto.proximaTentativaEm = prazo
        gasto.syncError = PoliticaDeReenvio.erroParouDeEnviar
        try ctx.save()
        let vm = viewModel(em: ciclo, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.editGasto(gastoId: gasto.id, novoDia: dia, titulo: "Almoço",
                                   value: 80, categoria: .ALIMENTACAO)
        }

        #expect(gasto.parouDeEnviar)
        #expect(gasto.tentativas == 3)
        #expect(gasto.proximaTentativaEm == prazo)
    }

    // MARK: Nota

    @Test func saveQueFalhaAoAnexarDeixaOGastoSemNota() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoEnviado(no: dia)
        let vm = viewModel(em: ciclo, save: SaveQueFalha(vezes: 1))

        do {
            try await vm.anexarComprovante(gastoId: gasto.id, imageData: Data([1, 2, 3]))
            Issue.record("esperava a falha ao salvar")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }

        #expect(gasto.comprovanteDataCriptografado == nil)
        #expect(gasto.comprovanteParaRemover == false)
        #expect(gasto.syncStatus == .synced)

        try ctx.save()
        #expect(try #require(try gastosGravados().first).comprovanteDataCriptografado == nil)
    }

    @Test func saveQueFalhaAoTrocarANotaDeixaANotaAntiga() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let armazem = ArmazemDeChaveFalso()
        let gasto = try gastoEnviado(no: dia)
        try gasto.gravarComprovante(Data([9, 9]), crypto: ComprovanteCrypto(armazem: armazem))
        gasto.comprovanteMime = "application/pdf"
        try ctx.save()
        let notaAntiga = gasto.comprovanteDataCriptografado
        let vm = viewModel(em: ciclo, armazem: armazem, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.anexarComprovante(gastoId: gasto.id, imageData: Data([1, 2, 3]))
        }

        #expect(gasto.comprovanteDataCriptografado == notaAntiga)
        #expect(gasto.comprovanteMime == "application/pdf")
        #expect(gasto.syncStatus == .synced)
    }

    @Test func saveQueFalhaAoTirarANotaDeixaANotaGuardada() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let armazem = ArmazemDeChaveFalso()
        let gasto = try gastoEnviado(no: dia)
        try gasto.gravarComprovante(Data([9, 9]), crypto: ComprovanteCrypto(armazem: armazem))
        try ctx.save()
        let nota = gasto.comprovanteDataCriptografado
        let vm = viewModel(em: ciclo, armazem: armazem, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.removerComprovante(gastoId: gasto.id)
        }

        #expect(nota != nil)
        #expect(gasto.comprovanteDataCriptografado == nota)
        #expect(gasto.comprovanteParaRemover == false)
        #expect(gasto.syncStatus == .synced)

        try ctx.save()
        let gravado = try #require(try gastosGravados().first)
        #expect(gravado.comprovanteDataCriptografado == nota)
        #expect(gravado.comprovanteParaRemover == false)
    }

    // MARK: Tentar de novo

    @Test func saveQueFalhaNoTentarDeNovoDeixaOGastoParado() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoSalvo(no: dia)
        let prazo = Date(timeIntervalSince1970: 1_790_000_000)
        gasto.syncStatus = .failed
        gasto.tentativas = 3
        gasto.proximaTentativaEm = prazo
        gasto.syncError = PoliticaDeReenvio.erroParouDeEnviar
        try ctx.save()
        let vm = viewModel(em: ciclo, save: SaveQueFalha(vezes: 1))

        await #expect(throws: (any Error).self) {
            try await vm.tentarDeNovoGasto(gastoId: gasto.id)
        }

        #expect(gasto.syncStatus == .failed)
        #expect(gasto.syncError == PoliticaDeReenvio.erroParouDeEnviar)
        #expect(gasto.tentativas == 3)
        #expect(gasto.proximaTentativaEm == prazo)

        try ctx.save()
        let gravado = try #require(try gastosGravados().first)
        #expect(gravado.parouDeEnviar)
        #expect(gravado.tentativas == 3)
    }

    // MARK: Leitura que falha

    /// Erro do banco ao achar o gasto não é "Este gasto foi apagado.".
    @Test func fetchQueFalhaMostraAFraseDeLeituraEnaoGastoApagado() async throws {
        let (ciclo, dia) = try cenario(gastoTotal: 0)
        let gasto = try gastoSalvo(no: dia)
        gasto.syncStatus = .failed
        gasto.tentativas = 3
        gasto.syncError = PoliticaDeReenvio.erroParouDeEnviar
        try ctx.save()
        let vm = viewModel(em: ciclo, falharFetch: { $0 == String(describing: GastosDia.self) })

        func conferir(_ erro: (any Error)?, _ nome: String) {
            guard let erro else {
                Issue.record("esperava o erro de leitura em \(nome)")
                return
            }
            #expect(!(erro is GastoApagado), "\(nome)")
            #expect(erro.localizedDescription == FrasesDeErroLocal.leitura, "\(nome)")
        }

        do {
            try await vm.anexarComprovante(gastoId: gasto.id, imageData: Data([1, 2, 3]))
            conferir(nil, "anexar")
        } catch { conferir(error, "anexar") }

        do {
            try await vm.removerComprovante(gastoId: gasto.id)
            conferir(nil, "tirar a nota")
        } catch { conferir(error, "tirar a nota") }

        do {
            try await vm.tentarDeNovoGasto(gastoId: gasto.id)
            conferir(nil, "tentar de novo")
        } catch { conferir(error, "tentar de novo") }

        #expect(gasto.comprovanteDataCriptografado == nil)
        #expect(gasto.parouDeEnviar)
    }
}
