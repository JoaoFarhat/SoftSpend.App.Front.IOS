import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Apagar um gasto já apagado não pode mexer na viagem de novo: o total já
/// descontou o valor na primeira exclusão e o gasto pode estar `.synced`
/// depois do `DELETE` ter subido. Salvar uma edição dele avisa e não grava.
@MainActor
struct ApagarGastoDuasVezesTests {
    let container: ModelContainer
    let ctx: ModelContext

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    // MARK: Apoio

    func viewModel(em ciclo: CicloSoftex) -> CiclosViewModel {
        let vm = CiclosViewModel(estaConectado: { false }, observarRede: false)
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return vm
    }

    /// Viagem sincronizada de dois dias, também sincronizados.
    func viagem(gastoTotal: Decimal) -> (CicloSoftex, DiaSoftex, DiaSoftex) {
        let ciclo = CicloSoftex(
            valor_total: 200, gasto_total: gastoTotal,
            periodo: "01/09 - 02/09", diaria: 100, titulo: "Cuiabá, MT", dias: []
        )
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)

        let primeiro = DiaSoftex(dia: DiaCivil.de("2026-09-01"), saldo: 100)
        primeiro.backendId = 50
        primeiro.syncStatus = .synced
        ctx.insert(primeiro)
        primeiro.ciclo = ciclo

        let segundo = DiaSoftex(dia: DiaCivil.de("2026-09-02"), saldo: 100)
        segundo.backendId = 51
        segundo.syncStatus = .synced
        ctx.insert(segundo)
        segundo.ciclo = ciclo

        return (ciclo, primeiro, segundo)
    }

    @discardableResult
    func gasto(_ valor: Decimal, em dia: DiaSoftex) -> GastosDia {
        let gasto = GastosDia(valor: valor, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        gasto.backendId = 60
        gasto.syncStatus = .synced
        ctx.insert(gasto)
        return gasto
    }

    // MARK: Apagar de novo

    /// Dois toques rápidos em apagar: a primeira exclusão desconta e marca;
    /// a segunda não desconta de novo nem troca a data dela.
    @Test func apagarDuasVezesDescontaUmaVezEMantemPrimeiraData() async throws {
        let (ciclo, dia, _) = viagem(gastoTotal: 25)
        let gasto = gasto(25, em: dia)
        dia.saldo = 75
        try ctx.save()
        let vm = viewModel(em: ciclo)

        try await vm.deleteGasto(gastoID: gasto.id)
        let primeiraExclusao = try #require(gasto.deletadoEm)
        #expect(ciclo.gasto_total == 0)
        #expect(gasto.syncStatus == .pending)

        try await vm.deleteGasto(gastoID: gasto.id)

        #expect(ciclo.gasto_total == 0)
        #expect(gasto.deletadoEm == primeiraExclusao)
    }

    /// O `DELETE` já subiu (`deletadoEm` + `.synced`): apagar de novo não
    /// reabre uma alteração pendente nem mexe no total, que já estava sem ele.
    @Test func apagarGastoApagadoSincronizadoNaoVoltaParaPendente() async throws {
        let exclusao = Date(timeIntervalSince1970: 1_788_000_000)
        let (ciclo, dia, _) = viagem(gastoTotal: 0)
        let gasto = gasto(25, em: dia)
        gasto.deletadoEm = exclusao
        try ctx.save()
        let vm = viewModel(em: ciclo)

        try await vm.deleteGasto(gastoID: gasto.id)

        #expect(ciclo.gasto_total == 0)
        #expect(gasto.deletadoEm == exclusao)
        #expect(gasto.syncStatus == .synced)
    }

    // MARK: Editar depois de apagar

    /// O detalhe continuou aberto num gasto apagado: salvar a edição avisa e
    /// não soma a diferença no total nem move o gasto de dia.
    @Test func editarGastoApagadoLancaENaoMudaTotalValorDiaNemStatus() async throws {
        let exclusao = Date(timeIntervalSince1970: 1_788_000_000)
        let (ciclo, primeiro, segundo) = viagem(gastoTotal: 0)
        let gasto = gasto(25, em: primeiro)
        gasto.deletadoEm = exclusao
        try ctx.save()
        let vm = viewModel(em: ciclo)

        await #expect(throws: GastoApagado.self) {
            try await vm.editGasto(gastoId: gasto.id, novoDia: segundo, titulo: "Jantar",
                                   value: 40, categoria: .TRANSPORTE)
        }

        #expect(ciclo.gasto_total == 0)
        #expect(gasto.valor == 25)
        #expect(gasto.titulo == "Almoço")
        #expect(gasto.categoria == .ALIMENTACAO)
        #expect(gasto.dia?.id == primeiro.id)
        #expect(gasto.deletadoEm == exclusao)
        #expect(gasto.syncStatus == .synced)
        #expect(primeiro.saldo == 100)
        #expect(segundo.saldo == 100)
    }

    /// Id que já não está na viagem (o detalhe ficou aberto e o registro saiu
    /// na limpeza): apagar segue calado e editar avisa, sem gravar nada.
    @Test func gastoInexistenteApagarSegueCaladoEEditarLanca() async throws {
        let (ciclo, primeiro, segundo) = viagem(gastoTotal: 25)
        let gasto = gasto(25, em: primeiro)
        primeiro.saldo = 75
        try ctx.save()
        let vm = viewModel(em: ciclo)
        let inexistente = UUID()

        try await vm.deleteGasto(gastoID: inexistente)
        await #expect(throws: GastoApagado.self) {
            try await vm.editGasto(gastoId: inexistente, novoDia: segundo, titulo: "Jantar",
                                   value: 40, categoria: .TRANSPORTE)
        }

        #expect(ciclo.gasto_total == 25)
        #expect(primeiro.saldo == 75)
        #expect(segundo.saldo == 100)
        #expect(gasto.valor == 25)
        #expect(gasto.dia?.id == primeiro.id)
        #expect(gasto.syncStatus == .synced)
    }
}
