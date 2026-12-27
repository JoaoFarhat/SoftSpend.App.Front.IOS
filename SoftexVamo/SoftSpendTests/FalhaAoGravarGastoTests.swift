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
                   save: SaveQueFalha? = nil) -> CiclosViewModel {
        let vm: CiclosViewModel
        if let save {
            vm = CiclosViewModel(
                estaConectado: { false }, observarRede: false,
                crypto: ComprovanteCrypto(armazem: armazem),
                salvarModelContext: { try save.salvar($0) }
            )
        } else {
            vm = CiclosViewModel(
                estaConectado: { false }, observarRede: false,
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
}
