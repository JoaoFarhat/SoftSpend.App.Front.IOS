import Testing
import Foundation
import SwiftData
@testable import SoftSpend

@MainActor
struct DiaApagadoTests {
    let container: ModelContainer
    let ctx: ModelContext
    let fila: ComprasAguardandoViagem
    let userId = "u1"

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        fila = ComprasAguardandoViagem(
            arquivo: FileManager.default.temporaryDirectory
                .appendingPathComponent("fila-dia-apagado-\(UUID().uuidString).json")
        )
    }

    func cenario() throws -> (ciclo: CicloSoftex, dia: DiaSoftex, outroDia: DiaSoftex) {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 200, gasto_total: 0,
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

        let outroDia = DiaSoftex(dia: DiaCivil.de("2026-07-22"), saldo: 100)
        outroDia.backendId = 51
        outroDia.syncStatus = .synced
        ctx.insert(outroDia)
        outroDia.ciclo = ciclo

        try ctx.save()
        return (ciclo, dia, outroDia)
    }

    func viewModel(em ciclo: CicloSoftex,
                   armazem: ArmazemDeChaveFalso = ArmazemDeChaveFalso()) -> CiclosViewModel {
        let vm = CiclosViewModel(
            estaConectado: { false },
            observarRede: false,
            crypto: ComprovanteCrypto(armazem: armazem)
        )
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return vm
    }

    func gastosNoBanco() throws -> [GastosDia] {
        try ctx.fetch(FetchDescriptor<GastosDia>())
    }

    @Test func fraseEhAMesmaDoAndroid() {
        #expect(DiaApagado().localizedDescription == "Este dia não faz mais parte da viagem. O gasto não foi salvo.")
    }

    @Test func criarEmDiaApagadoLancaSemGastoNemTotalNemNota() async throws {
        let (ciclo, dia, _) = try cenario()
        dia.deletadoEm = Date(timeIntervalSince1970: 1_788_000_000)
        try ctx.save()
        let armazem = ArmazemDeChaveFalso()
        let vm = viewModel(em: ciclo, armazem: armazem)

        await #expect(throws: DiaApagado.self) {
            try await vm.createNewGasto(
                title: "Almoço", value: 25, dia: dia, categoria: .ALIMENTACAO,
                comprovante: Data([1, 2, 3])
            )
        }

        #expect(try gastosNoBanco().isEmpty)
        #expect(dia.gastos.isEmpty)
        #expect(ciclo.gasto_total == 0)
        #expect(armazem.buscas == 0)
    }

    @Test func criarEmViagemApagadaLancaSemGastoNemTotal() async throws {
        let (ciclo, dia, _) = try cenario()
        ciclo.deletadoEm = Date(timeIntervalSince1970: 1_788_000_000)
        try ctx.save()
        let vm = viewModel(em: ciclo)

        await #expect(throws: DiaApagado.self) {
            try await vm.createNewGasto(title: "Almoço", value: 25, dia: dia, categoria: .ALIMENTACAO)
        }

        #expect(try gastosNoBanco().isEmpty)
        #expect(dia.gastos.isEmpty)
        #expect(ciclo.gasto_total == 0)
    }

    @Test func criarEmDiaForaDaViagemAtualLancaDiaApagado() async throws {
        let (ciclo, _, _) = try cenario()
        let outroCiclo = CicloSoftex(
            userId: userId, valor_total: 100, gasto_total: 0,
            periodo: "01/08 - 01/08", diaria: 100, titulo: "Outra", dias: []
        )
        ctx.insert(outroCiclo)
        let diaDeOutra = DiaSoftex(dia: DiaCivil.de("2026-08-01"), saldo: 100)
        ctx.insert(diaDeOutra)
        diaDeOutra.ciclo = outroCiclo
        try ctx.save()
        let vm = viewModel(em: ciclo)

        await #expect(throws: DiaApagado.self) {
            try await vm.createNewGasto(title: "Almoço", value: 25, dia: diaDeOutra, categoria: .ALIMENTACAO)
        }

        #expect(try gastosNoBanco().isEmpty)
        #expect(ciclo.gasto_total == 0)
        #expect(outroCiclo.gasto_total == 0)
    }

    @Test func editarParaDiaForaDaViagemAtualLancaDiaApagadoSemMudarNada() async throws {
        let (ciclo, dia, _) = try cenario()
        let vm = viewModel(em: ciclo)
        try await vm.createNewGasto(title: "Almoço", value: 25, dia: dia, categoria: .ALIMENTACAO)
        let gasto = try #require(try gastosNoBanco().first)
        let outroCiclo = CicloSoftex(
            userId: userId, valor_total: 100, gasto_total: 0,
            periodo: "01/08 - 01/08", diaria: 100, titulo: "Outra", dias: []
        )
        ctx.insert(outroCiclo)
        let diaDeOutra = DiaSoftex(dia: DiaCivil.de("2026-08-01"), saldo: 100)
        ctx.insert(diaDeOutra)
        diaDeOutra.ciclo = outroCiclo
        try ctx.save()

        await #expect(throws: DiaApagado.self) {
            try await vm.editGasto(gastoId: gasto.id, novoDia: diaDeOutra, titulo: "Jantar",
                                   value: 40, categoria: .TRANSPORTE)
        }

        #expect(ciclo.gasto_total == 25)
        #expect(gasto.valor == 25)
        #expect(gasto.titulo == "Almoço")
        #expect(gasto.categoria == .ALIMENTACAO)
        #expect(gasto.dia?.id == dia.id)
    }

    @Test func salvarDoFormularioPropagaDiaApagado() async throws {
        let (ciclo, dia, _) = try cenario()
        let vm = viewModel(em: ciclo)
        let rascunho = RascunhoGasto(dia: dia)
        rascunho.titulo = "Almoço"
        rascunho.valorTexto = "25,00"
        dia.deletadoEm = Date(timeIntervalSince1970: 1_788_000_000)
        try ctx.save()

        await #expect(throws: DiaApagado.self) {
            try await rascunho.salvar(em: vm)
        }

        #expect(try gastosNoBanco().isEmpty)
        #expect(ciclo.gasto_total == 0)
    }

    @Test func lancarDaFilaEmDiaApagadoDevolveACompra() throws {
        let (ciclo, dia, _) = try cenario()
        let recebida = Date(timeIntervalSince1970: 1_784_000_000)
        let compra = CompraAguardandoViagem(
            id: UUID(), userId: userId, valor: 30, estabelecimento: "Padaria",
            cartao: nil, categoria: .ALIMENTACAO, recebidaEm: recebida
        )
        try fila.adicionar(compra)
        dia.deletadoEm = Date(timeIntervalSince1970: 1_788_000_000)
        try ctx.save()

        #expect(throws: DiaApagado.self) {
            try RegistroApplePay.lancar(compra, em: dia, contexto: ctx, fila: fila)
        }

        #expect(fila.ler(userId: userId) == [compra])
        #expect(try gastosNoBanco().isEmpty)
        #expect(dia.gastos.isEmpty)
        #expect(ciclo.gasto_total == 0)
    }
}
