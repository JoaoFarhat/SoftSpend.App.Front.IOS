import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Espera o portão sem transformar um teste reprovado em teste travado.
private func portaoChegou(_ portao: Portao, tentativas: Int = 200) async -> Bool {
    for _ in 0..<tentativas {
        if await portao.jaChegou { return true }
        do {
            try await Task.sleep(nanoseconds: 10_000_000)
        } catch {
            return false
        }
    }
    return await portao.jaChegou
}

// Em série com as outras suítes do usuário global: ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// A resposta atrasada de uma leitura do servidor não desfaz uma edição que
/// já subiu (`FotosDaLargada`; mesma regra do Android). O `GET` sai com o
/// gasto em R$ 40; durante a espera a pessoa edita para R$ 50 e o `SyncActor`
/// termina o `PUT` (o gasto fica `.synced`); a resposta velha chega e não
/// pode voltar o gasto, o saldo do dia nem o total da viagem.
@MainActor
struct RespostaAtrasadaTests {
    let container: ModelContainer
    let ctx: ModelContext
    let userId: String

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    // MARK: Apoio

    struct Viagem {
        let ciclo: CicloSoftex
        let dia: DiaSoftex
        let gasto: GastosDia
    }

    /// Viagem 7 sincronizada: um dia (50) com saldo 60 e um gasto (5) de R$ 40.
    func viagemSincronizada() throws -> Viagem {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 40,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Viagem 7", dias: []
        )
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)

        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 60)
        dia.backendId = 50
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo

        let gasto = GastosDia(valor: 40, titulo: "Jantar", categoria: .ALIMENTACAO, dia: dia)
        gasto.backendId = 5
        gasto.syncStatus = .synced
        ctx.insert(gasto)

        try ctx.save()
        return Viagem(ciclo: ciclo, dia: dia, gasto: gasto)
    }

    /// O dia como vem do `GET /ciclos/{id}/dias`.
    func diaDoServidor(_ dia: DiaSoftex, saldo: Decimal, gastoValor: Decimal, gastoTitulo: String = "Jantar",
                       outros: [GastosDiaResponse] = []) -> DiaSoftex {
        DiaSoftex(from: DiaSoftexResponse(
            id: dia.backendId, clientId: dia.clientId, data: dia.diaCivil.meiaNoiteUTC,
            dataLocal: dia.diaCivil.texto, saldo: saldo,
            gastos: [GastosDiaResponse(
                id: 5, clientId: nil, dia_id: dia.backendId ?? 0, valor: gastoValor, titulo: gastoTitulo,
                categoria: .ALIMENTACAO, comprovante_url: nil,
                openFinanceStatus: nil, openFinanceMatch: nil
            )] + outros
        ))
    }

    /// A viagem como vem do `GET /ciclos/resumo`.
    func cicloDoServidor(titulo: String, gastoTotal: Decimal) -> CicloSoftex {
        let c = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: gastoTotal,
            periodo: "01/09 - 03/09", diaria: 100, titulo: titulo, dias: []
        )
        c.backendId = 7
        c.syncStatus = .synced
        return c
    }

    func viewModel(api: FakeListasAPI, aberta viagem: Viagem? = nil) -> CiclosViewModel {
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true }, observarRede: false)
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        if let viagem {
            vm.allCiclos = [viagem.ciclo]
            vm.atualCiclo = viagem.ciclo
        }
        return vm
    }

    /// O que o `SyncActor` faz quando o envio termina sem mudança no meio.
    func marcarEnviado(_ item: some Syncavel) {
        item.syncStatus = .synced
        item.syncError = nil
    }

    func comUsuarioLogado(_ corpo: () async throws -> Void) async rethrows {
        let anterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(id: userId, nome: "Teste", username: "teste", email: "t@t.com")
        defer { AuthService.shared.currentUser = anterior }
        try await corpo()
    }

    // MARK: Dias e gastos (`fetchDias`)

    @Test func gastoEditadoQueJaSubiuNaoVoltaComARespostaAtrasada() async throws {
        let viagem = try viagemSincronizada()
        let api = FakeListasAPI(paginas: [], dias: [diaDoServidor(viagem.dia, saldo: 60, gastoValor: 40)])
        let portao = api.segurar(.dias)
        let vm = viewModel(api: api, aberta: viagem)

        let leitura = Task { await vm.loadMoreDias(cicloId: 7) }
        #expect(await portaoChegou(portao))

        try await vm.editGasto(gastoId: viagem.gasto.id, novoDia: viagem.dia, titulo: "Jantar",
                               value: 50, categoria: .ALIMENTACAO)
        marcarEnviado(viagem.gasto)
        try ctx.save()

        await portao.liberar()
        await leitura.value
        await vm.loadMoreDiasTask?.value

        #expect(viagem.gasto.valor == 50)
        #expect(viagem.gasto.syncStatus == .synced)
        #expect(viagem.dia.saldo == 50)
        #expect(viagem.ciclo.gasto_total == 50)
    }

    @Test func saldoDoDiaQueMudouNaoVoltaComARespostaAtrasada() async throws {
        let viagem = try viagemSincronizada()
        let api = FakeListasAPI(paginas: [], dias: [diaDoServidor(viagem.dia, saldo: 60, gastoValor: 40)])
        let portao = api.segurar(.dias)
        let vm = viewModel(api: api, aberta: viagem)

        let leitura = Task { await vm.loadMoreDias(cicloId: 7) }
        #expect(await portaoChegou(portao))

        viagem.dia.saldo = 80
        marcarEnviado(viagem.dia)
        try ctx.save()

        await portao.liberar()
        await leitura.value
        await vm.loadMoreDiasTask?.value

        #expect(viagem.dia.saldo == 80)
        // O gasto do dia não mudou: a resposta continua valendo para ele.
        #expect(viagem.gasto.valor == 40)
    }

    @Test func semEdicaoNoMeioARespostaDosDiasGravaComoAntes() async throws {
        let viagem = try viagemSincronizada()
        let api = FakeListasAPI(paginas: [], dias: [
            diaDoServidor(viagem.dia, saldo: 55, gastoValor: 45, gastoTitulo: "Jantar no outro aparelho")
        ])
        let portao = api.segurar(.dias)
        let vm = viewModel(api: api, aberta: viagem)

        let leitura = Task { await vm.loadMoreDias(cicloId: 7) }
        #expect(await portaoChegou(portao))
        await portao.liberar()
        await leitura.value
        await vm.loadMoreDiasTask?.value

        #expect(viagem.gasto.valor == 45)
        #expect(viagem.gasto.titulo == "Jantar no outro aparelho")
        #expect(viagem.dia.saldo == 55)
    }

    /// Gasto novo que vem na resposta entra como hoje, mesmo com outro item
    /// da viagem mudado no meio.
    @Test func gastoNovoDoServidorEntraMesmoComEdicaoNoMeio() async throws {
        let viagem = try viagemSincronizada()
        let novo = GastosDiaResponse(
            id: 6, clientId: nil, dia_id: 50, valor: 15, titulo: "Táxi",
            categoria: .TRANSPORTE, comprovante_url: nil,
            openFinanceStatus: nil, openFinanceMatch: nil
        )
        let api = FakeListasAPI(paginas: [], dias: [
            diaDoServidor(viagem.dia, saldo: 60, gastoValor: 40, outros: [novo])
        ])
        let portao = api.segurar(.dias)
        let vm = viewModel(api: api, aberta: viagem)

        let leitura = Task { await vm.loadMoreDias(cicloId: 7) }
        #expect(await portaoChegou(portao))

        try await vm.editGasto(gastoId: viagem.gasto.id, novoDia: viagem.dia, titulo: "Jantar",
                               value: 50, categoria: .ALIMENTACAO)
        marcarEnviado(viagem.gasto)
        try ctx.save()

        await portao.liberar()
        await leitura.value
        await vm.loadMoreDiasTask?.value

        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(gastos.count == 2)
        #expect(gastos.first { $0.backendId == 6 }?.valor == 15)
        #expect(viagem.gasto.valor == 50)
    }

    // MARK: Viagem (`fetchCicloResumo`)

    @Test func tituloDaViagemEditadoNaoVoltaComARespostaAtrasada() async throws {
        try await comUsuarioLogado {
            let viagem = try viagemSincronizada()
            let api = FakeListasAPI(
                paginas: [[cicloDoServidor(titulo: "Viagem 7", gastoTotal: 40)]],
                dias: [diaDoServidor(viagem.dia, saldo: 60, gastoValor: 40)]
            )
            let portao = api.segurar(.resumo)
            let vm = viewModel(api: api)

            vm.fetchCiclosResumo()
            #expect(await portaoChegou(portao))

            let editada = CicloSoftex(
                userId: userId, valor_total: viagem.ciclo.valor_total, gasto_total: viagem.ciclo.gasto_total,
                periodo: viagem.ciclo.periodo, diaria: viagem.ciclo.diaria, titulo: "Paris", dias: nil
            )
            try await vm.editCiclo(cicloId: 7, ciclo: editada)
            marcarEnviado(viagem.ciclo)
            try ctx.save()

            await portao.liberar()
            await vm.loadCiclosTask?.value
            await vm.loadMoreDiasTask?.value

            #expect(viagem.ciclo.titulo == "Paris")
            #expect(viagem.ciclo.syncStatus == .synced)
        }
    }

    @Test func totalDaViagemQueMudouNaoVoltaComARespostaAtrasada() async throws {
        try await comUsuarioLogado {
            let viagem = try viagemSincronizada()
            let api = FakeListasAPI(
                paginas: [[cicloDoServidor(titulo: "Viagem 7", gastoTotal: 40)]],
                dias: [diaDoServidor(viagem.dia, saldo: 60, gastoValor: 40)]
            )
            let portao = api.segurar(.resumo)
            let vm = viewModel(api: api)

            vm.fetchCiclosResumo()
            #expect(await portaoChegou(portao))

            // Como um gasto lançado e já enviado durante a espera.
            viagem.ciclo.gasto_total = 120
            marcarEnviado(viagem.ciclo)
            try ctx.save()

            await portao.liberar()
            await vm.loadCiclosTask?.value
            await vm.loadMoreDiasTask?.value

            #expect(viagem.ciclo.gasto_total == 120)
        }
    }

    @Test func semEdicaoNoMeioARespostaDaViagemGravaComoAntes() async throws {
        try await comUsuarioLogado {
            let viagem = try viagemSincronizada()
            let api = FakeListasAPI(
                paginas: [[cicloDoServidor(titulo: "Viagem renomeada", gastoTotal: 40)]],
                dias: [diaDoServidor(viagem.dia, saldo: 60, gastoValor: 40)]
            )
            let portao = api.segurar(.resumo)
            let vm = viewModel(api: api)

            vm.fetchCiclosResumo()
            #expect(await portaoChegou(portao))
            await portao.liberar()
            await vm.loadCiclosTask?.value
            await vm.loadMoreDiasTask?.value

            #expect(viagem.ciclo.titulo == "Viagem renomeada")
            #expect(viagem.ciclo.gasto_total == 40)
        }
    }
}

}  // extension UsuarioGlobalTests
