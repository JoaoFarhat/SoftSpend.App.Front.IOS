import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Viagem nova ou editada cuja gravação no aparelho falha é desfeita: a
/// função lança (o formulário avisa e fica aberto), nada sobe num save
/// posterior, nenhuma viagem duplica no segundo toque e nenhum envio é
/// pedido. Só esta operação é desfeita (sem `rollback`). Usa o
/// `SaveQueFalha` de `FalhaAoGravarGastoTests`.
@MainActor
struct FalhaAoGravarViagemTests {
    let container: ModelContainer
    let ctx: ModelContext

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    /// Conta os pedidos de envio (o `pedirEnvio` roda numa `Task`).
    @MainActor
    final class Envios {
        var quantidade = 0
    }

    func viewModel(save: SaveQueFalha, envios: Envios) -> CiclosViewModel {
        let vm = CiclosViewModel(
            estaConectado: { false }, soEmMemoria: { nil }, observarRede: false,
            salvarModelContext: { try save.salvar($0) }
        )
        vm.modelContext = ctx
        vm.lerUsuario = { nil }
        vm.pedirEnvio = { envios.quantidade += 1 }
        vm.replanejarLembretes = { _, _ in }
        return vm
    }

    /// O que está gravado de verdade (outro contexto, sem as pendências do `ctx`).
    func viagensGravadas() throws -> [CicloSoftex] {
        try ModelContext(container).fetch(FetchDescriptor<CicloSoftex>())
    }

    func diasGravados() throws -> [DiaSoftex] {
        try ModelContext(container).fetch(FetchDescriptor<DiaSoftex>())
    }

    /// Deixa as `Task` de envio já criadas rodarem antes de contar.
    func esperarTarefas() async {
        for _ in 0..<5 { await Task.yield() }
    }

    // MARK: Criar

    @Test func saveQueFalhaNoCriarLancaSemDeixarViagemNemDias() async throws {
        let existente = CicloSoftex(valor_total: 500, gasto_total: 0, periodo: "01/08 - 05/08",
                                    diaria: 100, titulo: "Cuiabá, MT", dias: [])
        existente.backendId = 3
        existente.syncStatus = .synced
        ctx.insert(existente)
        try ctx.save()

        let save = SaveQueFalha(vezes: 1)
        let envios = Envios()
        let vm = viewModel(save: save, envios: envios)
        vm.allCiclos = [existente]
        vm.atualCiclo = existente
        vm.index = 0

        do {
            try await vm.createNewCiclo(inicio: .de("2026-09-01"), fim: .de("2026-09-03"),
                                        totalValue: 300, titulo: "Recife, PE")
            Issue.record("esperava a falha ao salvar")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }
        await esperarTarefas()

        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).map(\.id) == [existente.id])
        #expect(try ctx.fetch(FetchDescriptor<DiaSoftex>()).isEmpty)
        #expect(vm.allCiclos.map(\.id) == [existente.id])
        #expect(vm.atualCiclo.id == existente.id)
        #expect(vm.index == 0)
        #expect(envios.quantidade == 0)

        // O próximo save de outra coisa não grava a viagem que falhou.
        existente.titulo = "Cuiabá, MT (editada)"
        try ctx.save()
        #expect(try viagensGravadas().count == 1)
        #expect(try diasGravados().isEmpty)

        // Ela libera espaço e toca de novo: uma viagem só, com os três dias.
        try await vm.createNewCiclo(inicio: .de("2026-09-01"), fim: .de("2026-09-03"),
                                    totalValue: 300, titulo: "Recife, PE")
        await esperarTarefas()

        #expect(save.chamadas == 2)
        let gravadas = try viagensGravadas()
        #expect(gravadas.count == 2)
        #expect(gravadas.filter { $0.titulo == "Recife, PE" }.count == 1)
        #expect(try diasGravados().count == 3)
        #expect(vm.allCiclos.count == 2)
        #expect(envios.quantidade == 1)
    }

    // MARK: Editar

    /// Viagem de cinco dias já enviada (01/09 a 05/09), com um gasto de R$ 30
    /// no dia 4 e um de R$ 20 no dia 5.
    func viagemDeCincoDias() throws -> (ciclo: CicloSoftex, dias: [DiaSoftex], gastos: [GastosDia]) {
        let ciclo = CicloSoftex(valor_total: 500, gasto_total: 50, periodo: "01/09 - 05/09",
                                diaria: 100, titulo: "Recife, PE", dias: [])
        ciclo.backendId = 42
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)

        var dias: [DiaSoftex] = []
        for (i, data) in ["2026-09-01", "2026-09-02", "2026-09-03", "2026-09-04", "2026-09-05"].enumerated() {
            let dia = DiaSoftex(dia: .de(data), saldo: 100)
            dia.backendId = 100 + i
            dia.syncStatus = .synced
            ctx.insert(dia)
            dia.ciclo = ciclo
            dias.append(dia)
        }

        let g4 = GastosDia(valor: 30, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dias[3])
        let g5 = GastosDia(valor: 20, titulo: "Táxi", categoria: .TRANSPORTE, dia: dias[4])
        for (i, gasto) in [g4, g5].enumerated() {
            ctx.insert(gasto)
            gasto.backendId = 900 + i
            gasto.syncStatus = .synced
        }
        try ctx.save()
        return (ciclo, dias, [g4, g5])
    }

    @Test func saveQueFalhaAoMudarTituloETotalVoltaOsCampos() async throws {
        let (ciclo, _, _) = try viagemDeCincoDias()
        let envios = Envios()
        let vm = viewModel(save: SaveQueFalha(vezes: 1), envios: envios)
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        let edicao = CicloSoftex(valor_total: 900, gasto_total: 50, periodo: "01/09 - 05/09",
                                 diaria: 180, titulo: "Olinda, PE", dias: nil)

        do {
            try await vm.editCiclo(id: ciclo.id, ciclo: edicao)
            Issue.record("esperava a falha ao salvar")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }
        await esperarTarefas()

        #expect(ciclo.titulo == "Recife, PE")
        #expect(ciclo.valor_total == 500)
        #expect(ciclo.diaria == 100)
        #expect(ciclo.syncStatus == .synced)
        #expect(envios.quantidade == 0)

        // O próximo save de outra coisa não grava a edição.
        try ctx.save()
        let gravada = try #require(try viagensGravadas().first)
        #expect(gravada.titulo == "Recife, PE")
        #expect(gravada.valor_total == 500)
        #expect(gravada.syncStatus == .synced)
    }

    @Test func saveQueFalhaAoEncurtarDeixaOsCincoDiasEOsGastosVivos() async throws {
        let (ciclo, dias, gastos) = try viagemDeCincoDias()
        let save = SaveQueFalha(vezes: 1)
        let envios = Envios()
        let vm = viewModel(save: save, envios: envios)
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        let edicao = CicloSoftex(valor_total: 300, gasto_total: 50, periodo: "01/09 - 03/09",
                                 diaria: 100, titulo: "Recife, PE", dias: nil)
        let novosDias = vm.createAllDiasLoteRequest(de: .de("2026-09-01"), ate: .de("2026-09-03"))

        await #expect(throws: (any Error).self) {
            try await vm.editCiclo(id: ciclo.id, ciclo: edicao, dias: novosDias)
        }
        await esperarTarefas()

        #expect(dias.allSatisfy { $0.deletadoEm == nil && $0.syncStatus == .synced })
        #expect(gastos.allSatisfy { $0.deletadoEm == nil && $0.syncStatus == .synced })
        #expect(ciclo.gasto_total == 50)
        #expect(Set((ciclo.dias ?? []).map(\.id)) == Set(dias.map(\.id)))
        #expect(Set(try ctx.fetch(FetchDescriptor<DiaSoftex>()).map(\.id)) == Set(dias.map(\.id)))
        #expect(envios.quantidade == 0)

        try ctx.save()
        #expect(try diasGravados().count == 5)
        #expect(try diasGravados().allSatisfy { $0.deletadoEm == nil })
        #expect(try #require(try viagensGravadas().first).gasto_total == 50)

        // Segundo toque, com save bom: os dois dias saem uma vez só.
        try await vm.editCiclo(id: ciclo.id, ciclo: edicao, dias: novosDias)
        await esperarTarefas()

        #expect(save.chamadas == 2)
        #expect(dias[0...2].allSatisfy { $0.deletadoEm == nil })
        #expect(dias[3...4].allSatisfy { $0.deletadoEm != nil && $0.syncStatus == .pending })
        #expect(gastos.allSatisfy { $0.deletadoEm != nil })
        #expect(ciclo.gasto_total == 0)
        let gravados = try diasGravados()
        #expect(gravados.count == 5)
        #expect(gravados.filter { $0.deletadoEm != nil }.count == 2)
        #expect(try #require(try viagensGravadas().first).gasto_total == 0)
        #expect(envios.quantidade == 1)
    }

    /// Alongar com save que falha: o dia novo sai do contexto e não sobe depois.
    @Test func saveQueFalhaAoAlongarNaoDeixaDiaNovo() async throws {
        let (ciclo, dias, _) = try viagemDeCincoDias()
        let vm = viewModel(save: SaveQueFalha(vezes: 1), envios: Envios())
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        let edicao = CicloSoftex(valor_total: 600, gasto_total: 50, periodo: "01/09 - 06/09",
                                 diaria: 100, titulo: "Recife, PE", dias: nil)
        let novosDias = vm.createAllDiasLoteRequest(de: .de("2026-09-01"), ate: .de("2026-09-06"))

        await #expect(throws: (any Error).self) {
            try await vm.editCiclo(id: ciclo.id, ciclo: edicao, dias: novosDias)
        }

        #expect(Set((ciclo.dias ?? []).map(\.id)) == Set(dias.map(\.id)))
        #expect(try ctx.fetch(FetchDescriptor<DiaSoftex>()).count == 5)
        try ctx.save()
        #expect(try diasGravados().count == 5)
        #expect(try #require(try viagensGravadas().first).periodo == "01/09 - 05/09")
    }
}
