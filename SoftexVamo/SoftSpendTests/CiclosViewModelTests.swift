import Testing
import Foundation
import Combine
import SwiftData
import os
@testable import SoftSpend

@MainActor
struct CiclosViewModelTests {
    let container: ModelContainer
    let ctx: ModelContext

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    @Test func gastoSemContextoUsaFraseDeGravacao() async throws {
        let vm = CiclosViewModel(estaConectado: { false }, soEmMemoria: { nil }, observarRede: false)
        let dia = DiaSoftex(data: .now, saldo: 100)

        do {
            try await vm.createNewGasto(title: "Almoço", value: 10, dia: dia, categoria: .ALIMENTACAO)
            Issue.record("esperava recusa sem contexto")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }
    }

    @Test func editarGastoPodePassarDaDiaria() async throws {
        let ciclo = CicloSoftex(valor_total: 2700, gasto_total: dec("43.10"), periodo: "", diaria: 450, titulo: "Cuiabá, MT", dias: [])
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: .now, saldo: dec("406.90"))
        ctx.insert(dia)
        dia.ciclo = ciclo
        let gasto = GastosDia(valor: dec("43.10"), titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(gasto)

        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.atualCiclo = ciclo

        try await vm.editGasto(gastoId: gasto.id, novoDia: dia, titulo: "Almoço", value: dec("600.00"), categoria: .ALIMENTACAO)

        #expect(gasto.valor == dec("600.00"))
        #expect(dia.saldo == dec("-150.00"))
    }

    func viewModelDeGasto(em ciclo: CicloSoftex) -> CiclosViewModel {
        let vm = CiclosViewModel(
            estaConectado: { false },
            observarRede: false,
            crypto: ComprovanteCrypto(armazem: ArmazemDeChaveFalso())
        )
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return vm
    }

    func viagemComUmDia(titulo: String, backendId: Int, diaBackendId: Int) -> (CicloSoftex, DiaSoftex) {
        let ciclo = CicloSoftex(
            userId: "usuario-1", valor_total: 100, gasto_total: 0,
            periodo: "01/09 - 01/09", diaria: 100, titulo: titulo, dias: []
        )
        ciclo.backendId = backendId
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        let dia = DiaSoftex(dia: DiaCivil.de("2026-09-01"), saldo: 100)
        dia.backendId = diaBackendId
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo
        return (ciclo, dia)
    }

    /// O padrão das telas é `garantirAtual` imediatamente antes da gravação,
    /// sem `await` entre os dois: mesmo com o `atualCiclo` virado para a
    /// viagem do Início, o gasto entra na viagem que estava na tela.
    @Test func createGastoComGarantirAtualGravaNaViagemDaTela() async throws {
        let (recife, _) = viagemComUmDia(titulo: "Recife", backendId: 70, diaBackendId: 700)
        let (lisboa, diaLisboa) = viagemComUmDia(titulo: "Lisboa", backendId: 71, diaBackendId: 701)
        try ctx.save()
        let vm = viewModelDeGasto(em: recife)
        vm.allCiclos = [recife, lisboa]
        vm.atualCiclo = recife
        vm.index = 0

        vm.garantirAtual(lisboa)
        try await vm.createNewGasto(title: "Almoço", value: 30, dia: diaLisboa, categoria: .ALIMENTACAO)

        #expect(vm.atualCiclo.id == lisboa.id)
        #expect(recife.gasto_total == 0)
        #expect(lisboa.gasto_total == 30)
        #expect(vm.allCiclos.first(where: { $0.id == lisboa.id })?.gasto_total == 30)
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(gastos.count == 1)
        #expect(gastos.first?.dia?.id == diaLisboa.id)
        #expect(gastos.first?.dia?.ciclo?.id == lisboa.id)
    }

    func viagemDeEdicao(gastoTotal: Decimal) -> (CicloSoftex, DiaSoftex, DiaSoftex) {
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
    func gastoSincronizado(_ valor: Decimal, em dia: DiaSoftex) -> GastosDia {
        let gasto = GastosDia(valor: valor, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        gasto.backendId = 60
        gasto.syncStatus = .synced
        ctx.insert(gasto)
        return gasto
    }

    @Test func gastoApagadoTemFraseDaEdicaoNaoSalva() {
        #expect(GastoApagado().localizedDescription == "Este gasto foi apagado. A edição não foi salva.")
    }

    @Test func editarGastoComExclusaoLancaGastoApagadoSemMudarNada() async throws {
        let exclusao = Date(timeIntervalSince1970: 1_788_000_000)
        let (ciclo, primeiro, segundo) = viagemDeEdicao(gastoTotal: 0)
        let gasto = gastoSincronizado(25, em: primeiro)
        gasto.deletadoEm = exclusao
        try ctx.save()
        let vm = viewModelDeGasto(em: ciclo)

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

    @Test func editarGastoForaDoAparelhoLancaGastoApagadoSemMudarNada() async throws {
        let (ciclo, primeiro, segundo) = viagemDeEdicao(gastoTotal: 25)
        let gasto = gastoSincronizado(25, em: primeiro)
        primeiro.saldo = 75
        try ctx.save()
        let vm = viewModelDeGasto(em: ciclo)

        await #expect(throws: GastoApagado.self) {
            try await vm.editGasto(gastoId: UUID(), novoDia: segundo, titulo: "Jantar",
                                   value: 40, categoria: .TRANSPORTE)
        }

        #expect(ciclo.gasto_total == 25)
        #expect(gasto.valor == 25)
        #expect(gasto.titulo == "Almoço")
        #expect(gasto.dia?.id == primeiro.id)
        #expect(gasto.syncStatus == .synced)
        #expect(primeiro.saldo == 75)
        #expect(segundo.saldo == 100)
    }

    @Test func editarGastoParaDiaApagadoLancaDiaApagadoSemMudarNada() async throws {
        let (ciclo, primeiro, segundo) = viagemDeEdicao(gastoTotal: 25)
        let gasto = gastoSincronizado(25, em: primeiro)
        primeiro.saldo = 75
        segundo.deletadoEm = Date(timeIntervalSince1970: 1_788_000_000)
        try ctx.save()
        let vm = viewModelDeGasto(em: ciclo)

        await #expect(throws: DiaApagado.self) {
            try await vm.editGasto(gastoId: gasto.id, novoDia: segundo, titulo: "Jantar",
                                   value: 40, categoria: .TRANSPORTE)
        }

        #expect(ciclo.gasto_total == 25)
        #expect(gasto.valor == 25)
        #expect(gasto.titulo == "Almoço")
        #expect(gasto.categoria == .ALIMENTACAO)
        #expect(gasto.dia?.id == primeiro.id)
        #expect(gasto.syncStatus == .synced)
        #expect(primeiro.saldo == 75)
        #expect(segundo.saldo == 100)
    }

    @Test func anexarNotaEmGastoApagadoLancaGastoApagadoSemGravarNota() async throws {
        let (ciclo, primeiro, _) = viagemDeEdicao(gastoTotal: 0)
        let gasto = gastoSincronizado(25, em: primeiro)
        gasto.deletadoEm = Date(timeIntervalSince1970: 1_788_000_000)
        try ctx.save()
        let vm = viewModelDeGasto(em: ciclo)

        await #expect(throws: GastoApagado.self) {
            try await vm.anexarComprovante(gastoId: gasto.id, imageData: Data([1, 2, 3]))
        }

        #expect(gasto.comprovanteDataCriptografado == nil)
        #expect(!gasto.comprovanteParaRemover)
        #expect(gasto.syncStatus == .synced)
    }

    @Test func removerNotaDeGastoApagadoLancaGastoApagadoSemMudarNota() async throws {
        let (ciclo, primeiro, _) = viagemDeEdicao(gastoTotal: 0)
        let gasto = gastoSincronizado(25, em: primeiro)
        let nota = Data([1, 2, 3])
        gasto.comprovanteDataCriptografado = nota
        gasto.deletadoEm = Date(timeIntervalSince1970: 1_788_000_000)
        try ctx.save()
        let vm = viewModelDeGasto(em: ciclo)

        await #expect(throws: GastoApagado.self) {
            try await vm.removerComprovante(gastoId: gasto.id)
        }

        #expect(gasto.comprovanteDataCriptografado == nota)
        #expect(!gasto.comprovanteParaRemover)
        #expect(gasto.syncStatus == .synced)
    }

    @Test func notaDeGastoForaDoAparelhoLancaGastoApagado() async throws {
        let (ciclo, _, _) = viagemDeEdicao(gastoTotal: 0)
        try ctx.save()
        let vm = viewModelDeGasto(em: ciclo)
        let inexistente = UUID()

        await #expect(throws: GastoApagado.self) {
            try await vm.anexarComprovante(gastoId: inexistente, imageData: Data([1, 2, 3]))
        }
        await #expect(throws: GastoApagado.self) {
            try await vm.removerComprovante(gastoId: inexistente)
        }
    }

    /// 100 / 3 = 33,333…: a diária gravada (e o saldo de cada dia) é a mesma
    /// que o servidor guarda, arredondada a 2 casas — não a divisão crua.
    @Test func viagemNovaGravaDiariaArredondada() async throws {
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        let hoje = Calendar.current.startOfDay(for: .now)
        let fim = Calendar.current.date(byAdding: .day, value: 2, to: hoje)!

        try await vm.createNewCiclo(startDate: hoje, endDate: fim, totalValue: 100, titulo: "Cuiabá, MT")

        let ciclo = try #require(vm.allCiclos.first)
        #expect(ciclo.diaria == dec("33.33"))
        #expect(ciclo.dias?.count == 3)
        #expect(ciclo.dias?.allSatisfy { $0.saldo == dec("33.33") } == true)
    }

    /// 10/11: com a cópia do dia que veio do servidor ainda no aparelho, a lista de datas do gasto
    /// mostrava cada dia duas vezes. Fica um por data: o que já está no servidor.
    @Test func listaDeDatasNaoRepeteODia() {
        let ciclo = CicloSoftex(valor_total: 900, gasto_total: 0, periodo: "", diaria: 450, titulo: "Cuiabá, MT", dias: [])
        ctx.insert(ciclo)
        let hoje = Calendar.current.startOfDay(for: .now)
        let amanha = Calendar.current.date(byAdding: .day, value: 1, to: hoje)!
        let local = DiaSoftex(data: hoje, saldo: 450)
        let doServidor = DiaSoftex(data: hoje, saldo: 450)
        doServidor.backendId = 7
        let outroDia = DiaSoftex(data: amanha, saldo: 450)
        for dia in [local, doServidor, outroDia] {
            ctx.insert(dia)
            dia.ciclo = ciclo
        }

        let dias = diasValidos(ciclo)

        #expect(dias.count == 2)
        #expect(dias.first?.backendId == 7)
        #expect(dias.last?.diaCivil == DiaCivil(instante: amanha, fuso: TimeZone.current))
    }

    // MARK: Carregamento dos dias da viagem

    func viagem(periodo: String = "20/07 - 25/07", backendId: Int?) -> CicloSoftex {
        let c = CicloSoftex(valor_total: 600, gasto_total: 0, periodo: periodo, diaria: 100, titulo: "Cuiabá, MT", dias: [])
        c.backendId = backendId
        ctx.insert(c)
        return c
    }

    func diasNoBanco() throws -> [DiaSoftex] {
        try ctx.fetch(FetchDescriptor<DiaSoftex>())
    }

    /// Viagem já sincronizada sem dias locais: os dias vêm do servidor, nunca
    /// recriados com clientIds novos (que subiriam como duplicatas).
    @Test func abrirViagemSincronizadaSemDiasNaoRecriaDias() throws {
        let c = viagem(backendId: 42)
        // Offline: `abrirViagem` não dispara a busca de dias na rede de verdade.
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = [c]

        vm.abrirViagem(c)
        vm.reset()

        #expect(try diasNoBanco().isEmpty)
    }

    /// Viagem criada offline (nunca sincronizada) continua sendo recuperada
    /// pelo `periodo` para dar para lançar gastos.
    @Test func abrirViagemNuncaSincronizadaRecriaDiasPeloPeriodo() throws {
        let c = viagem(backendId: nil)
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = [c]

        vm.abrirViagem(c)

        #expect(try diasNoBanco().count == 6)
        #expect(vm.atualCiclo.dias?.count == 6)
    }

    /// `diasLimit` é o teto que o servidor aceita em `GET /ciclos/{id}/dias`
    /// (100): uma viagem de 30 dias sai em uma leitura só. Com páginas de 20
    /// ela era lida em 2 chamadas, e um dia apagado em outro aparelho entre
    /// elas fazia a limpeza (T5) tirar um dia vivo daqui até a próxima leitura.
    @Test func viagemDe30DiasSaiEmUmaLeitura() async throws {
        let c = viagem(backendId: 7)
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = [c]
        vm.atualCiclo = c
        let inicio = Calendar.current.startOfDay(for: .now)
        var limitesPedidos: [Int] = []

        await vm.carregarDiasDoServidor(cicloId: 7) { skip, limit in
            limitesPedidos.append(limit)
            return (skip..<min(skip + limit, 30)).map { i in
                let dia = DiaSoftex(data: Calendar.current.date(byAdding: .day, value: i, to: inicio)!, saldo: 100)
                dia.backendId = 1000 + i
                dia.syncStatus = .synced
                return dia
            }
        }

        #expect(limitesPedidos == [100])
        #expect(try diasNoBanco().count == 30)
        #expect(vm.atualCiclo.dias?.count == 30)
    }

    /// Viagem com mais de 100 dias: todas as páginas do servidor são buscadas.
    @Test func carregaTodasAsPaginasDeDias() async throws {
        let c = viagem(periodo: "01/07 - 14/08", backendId: 7)
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = [c]
        vm.atualCiclo = c
        let inicio = Calendar.current.startOfDay(for: .now)
        var pedidos: [Int] = []

        await vm.carregarDiasDoServidor(cicloId: 7) { skip, limit in
            pedidos.append(skip)
            return (skip..<min(skip + limit, 150)).map { i in
                let dia = DiaSoftex(data: Calendar.current.date(byAdding: .day, value: i, to: inicio)!, saldo: 100)
                dia.backendId = 1000 + i
                dia.syncStatus = .synced
                return dia
            }
        }

        #expect(pedidos == [0, 100])
        #expect(try diasNoBanco().count == 150)
        #expect(vm.atualCiclo.dias?.count == 150)
    }

    @Test func tresPaginasDeDiasSalvamENotificamUmaVezNoFim() async throws {
        let c = viagem(backendId: 7)
        try ctx.save()
        let inicio = Calendar.current.startOfDay(for: .now)
        let diasServidor = (0..<250).map { i in
            let dia = DiaSoftex(data: Calendar.current.date(byAdding: .day, value: i, to: inicio)!, saldo: 100)
            dia.backendId = 1000 + i
            dia.syncStatus = .synced
            return dia
        }
        let api = FakeListasAPI(paginas: [], dias: diasServidor)
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true }, observarRede: false)
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = [c]
        vm.atualCiclo = c
        let saves = OSAllocatedUnfairLock(initialState: 0)
        vm.depoisDeSalvarLocal = { saves.withLock { $0 += 1 } }
        let mudancas = OSAllocatedUnfairLock(initialState: 0)
        let assinatura = vm.objectWillChange.sink { _ in
            mudancas.withLock { $0 += 1 }
        }

        await vm.loadMoreDias(cicloId: 7)
        assinatura.cancel()

        #expect(api.diasBuscados.count == 3)
        #expect(saves.withLock { $0 } == 1)
        #expect(mudancas.withLock { $0 } == 1)
        #expect(try diasNoBanco().count == 250)
        #expect(vm.atualCiclo.dias?.count == 250)
    }

    /// Um dia sincronizado que sumiu do servidor deixa de aparecer; um dia
    /// ainda não enviado fica.
    @Test func diaQueSumiuDoServidorSaiEDiaPendenteFica() async throws {
        let c = viagem(backendId: 7)
        let antigo = DiaSoftex(data: .now, saldo: 100)
        antigo.backendId = 999
        antigo.syncStatus = .synced
        ctx.insert(antigo)
        antigo.ciclo = c
        let pendente = DiaSoftex(data: .now, saldo: 100)
        ctx.insert(pendente)
        pendente.ciclo = c
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.atualCiclo = c

        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in
            let dia = DiaSoftex(data: .now, saldo: 100)
            dia.backendId = 1
            return [dia]
        }

        let ids = Set(try diasNoBanco().map(\.id))
        #expect(!ids.contains(antigo.id))
        #expect(ids.contains(pendente.id))
        #expect(ids.count == 2)
    }

    func diaSincronizado(_ backendId: Int, em c: CicloSoftex) -> DiaSoftex {
        let dia = DiaSoftex(data: .now, saldo: 100)
        dia.backendId = backendId
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = c
        return dia
    }

    /// Dia com gastos nunca é apagado pela limpeza: o delete em cascata
    /// levaria os gastos junto.
    @Test func diaComGastosQueSumiuDoServidorFica() async throws {
        let c = viagem(backendId: 7)
        let dia = diaSincronizado(999, em: c)
        let gasto = GastosDia(valor: 10, titulo: "Café", categoria: .ALIMENTACAO, dia: dia)
        gasto.syncStatus = .synced
        ctx.insert(gasto)
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.atualCiclo = c

        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in [] }

        #expect(try diasNoBanco().map(\.id).contains(dia.id))
        #expect(try ctx.fetch(FetchDescriptor<GastosDia>()).count == 1)
    }

    /// Se o teto de páginas for atingido, a lista do servidor está incompleta
    /// e nada é apagado.
    @Test func tetoDePaginasNaoApagaDias() async throws {
        let c = viagem(backendId: 7)
        let antigo = diaSincronizado(999, em: c)
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.atualCiclo = c

        // Servidor que ignora o `skip`: sempre a mesma página cheia.
        await vm.carregarDiasDoServidor(cicloId: 7) { _, limit in
            (0..<limit).map { i in
                let dia = DiaSoftex(data: .now, saldo: 100)
                dia.backendId = 1 + i
                return dia
            }
        }

        #expect(try diasNoBanco().map(\.id).contains(antigo.id))
    }

    /// Um dia enviado pelo sync DURANTE a busca não estava sincronizado no
    /// começo dela: não é candidato e fica.
    @Test func diaSincronizadoDuranteABuscaFica() async throws {
        let c = viagem(backendId: 7)
        let novo = DiaSoftex(data: .now, saldo: 100)
        ctx.insert(novo)
        novo.ciclo = c
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.atualCiclo = c

        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in
            // O SyncActor sobe o dia enquanto a resposta (sem ele) chega.
            novo.backendId = 555
            novo.syncStatus = .synced
            return []
        }

        #expect(try diasNoBanco().map(\.id).contains(novo.id))
    }

    /// Busca pedida para outra viagem que não a aberta não grava nem apaga nada.
    @Test func buscaDeOutraViagemNaoMexeNaAberta() async throws {
        let c = viagem(backendId: 7)
        let antigo = diaSincronizado(999, em: c)
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.atualCiclo = c
        var chamadas = 0

        await vm.carregarDiasDoServidor(cicloId: 8) { _, _ in
            chamadas += 1
            return []
        }

        #expect(chamadas == 0)
        #expect(try diasNoBanco().map(\.id) == [antigo.id])
    }

    @Test func editarViagemComDeletadoEmLancaViagemApagadaSemGravar() async throws {
        let c = viagem(backendId: 42)
        c.syncStatus = .synced
        c.deletadoEm = .now
        let diaOriginal = DiaSoftex(dia: .de("2026-09-01"), saldo: 100)
        diaOriginal.syncStatus = .synced
        ctx.insert(diaOriginal)
        diaOriginal.ciclo = c
        try ctx.save()

        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false }, soEmMemoria: { nil }, observarRede: false)
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = [c]
        let edicao = CicloSoftex(valor_total: 900, gasto_total: 0,
                                 periodo: "02/09 - 03/09", diaria: 450,
                                 titulo: "Recife, PE", dias: nil)
        let novosDias = vm.createAllDiasLoteRequest(de: .de("2026-09-02"), ate: .de("2026-09-03"))

        await #expect(throws: ViagemApagada.self) {
            try await vm.editCiclo(cicloId: 42, ciclo: edicao, dias: novosDias)
        }

        #expect(c.titulo == "Cuiabá, MT")
        #expect(c.syncStatus == .synced)
        #expect(diaOriginal.deletadoEm == nil)
        #expect((c.dias ?? []).map(\.id) == [diaOriginal.id])
        #expect(try diasNoBanco().map(\.id) == [diaOriginal.id])
        #expect(envios == 0)
        #expect(ViagemApagada().localizedDescription == "Esta viagem foi apagada. A edição não foi salva.")
    }

    @Test func editarViagemForaDoAparelhoLancaViagemApagada() async throws {
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false }, soEmMemoria: { nil }, observarRede: false)
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = []
        let edicao = CicloSoftex(valor_total: 900, gasto_total: 0,
                                 periodo: "02/09 - 03/09", diaria: 450,
                                 titulo: "Recife, PE", dias: nil)
        let novosDias = vm.createAllDiasLoteRequest(de: .de("2026-09-02"), ate: .de("2026-09-03"))

        await #expect(throws: ViagemApagada.self) {
            try await vm.editCiclo(cicloId: 42, ciclo: edicao, dias: novosDias)
        }

        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).isEmpty)
        #expect(try diasNoBanco().isEmpty)
        #expect(envios == 0)
    }
}


// Em série com as outras suítes do usuário global: ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// O `loadCiclos` lê o usuário global na hora da chamada; estes testes ficam
/// na suíte serializada para a troca de login não cruzar com outra suíte.
@MainActor
struct LoadCiclosTests {
    let container: ModelContainer
    let ctx: ModelContext
    let userId: String

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        userId = UUID().uuidString
    }

    func entrarComoUsuario() -> UserModel? {
        let anterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        return anterior
    }

    /// Período no formato da viagem (`dd/MM - dd/MM`), a `offset` dias de hoje.
    func periodoDeTeste(inicioEm inicioOffset: Int, fimEm fimOffset: Int) -> String {
        func texto(_ offset: Int) -> String {
            let data = Calendar.current.date(byAdding: .day, value: offset, to: .now)!
            let partes = Calendar.current.dateComponents([.day, .month], from: data)
            return String(format: "%02d/%02d", partes.day ?? 1, partes.month ?? 1)
        }
        return "\(texto(inicioOffset)) - \(texto(fimOffset))"
    }

    func cicloLocal(_ backendId: Int, periodo: String = "01/09 - 03/09") -> CicloSoftex {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: periodo, diaria: 100, titulo: "Viagem \(backendId)", dias: []
        )
        ciclo.backendId = backendId
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        return ciclo
    }

    func cicloDoServidor(_ backendId: Int, periodo: String = "01/09 - 03/09") -> CicloSoftex {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: periodo, diaria: 100, titulo: "Viagem \(backendId)", dias: []
        )
        ciclo.backendId = backendId
        ciclo.syncStatus = .synced
        return ciclo
    }

    /// 240 dias = páginas de 100, 100 e 40 com o `diasLimit` do ViewModel.
    func diasDoServidor(cicloId: Int) -> [DiaSoftex] {
        let inicio = Calendar.current.startOfDay(for: .now)
        return (0..<240).map { indice in
            let dia = DiaSoftex(
                data: Calendar.current.date(byAdding: .day, value: indice, to: inicio)!,
                saldo: 100
            )
            dia.backendId = cicloId * 1_000 + indice
            dia.syncStatus = .synced
            return dia
        }
    }

    /// Sem usuário, a carga nem começa: mostra a frase pronta e não faz
    /// nenhuma chamada à API de listas.
    @Test func loadCiclosSemUsuarioMostraFraseENaoChamaAPI() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = nil
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let api = FakeListasAPI(paginas: [[cicloDoServidor(7)]], diasPorCiclo: [7: diasDoServidor(cicloId: 7)])
        let erros = ErrorManager()
        let vm = CiclosViewModel(api: api, estaConectado: { true }, observarRede: false)
        vm.modelContext = ctx
        vm.errorManager = erros

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value

        #expect(vm.loadCiclosTask == nil)
        #expect(erros.isPresented)
        #expect(erros.message == FrasesDeErroLocal.semUsuario)
        #expect(api.antesDeChamados.isEmpty)
        #expect(api.limitChamados.isEmpty)
        #expect(api.diasBuscados.isEmpty)
        #expect(api.diasSkipsChamados.isEmpty)
        #expect(!vm.isLoading)
    }

    /// A leitura local falha antes do upsert da primeira página: a frase
    /// pronta aparece e nada já gravado some. O dia e o gasto ficam em outra
    /// viagem como controle — com um dia na própria viagem aberta, o caminho
    /// atual entende que já havia dados na tela e não mostra alerta de fundo.
    @Test func falhaDeLeituraLocalNaAtualizacaoDosDiasMostraFraseENaoApagaNada() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let periodoAberto = periodoDeTeste(inicioEm: 0, fimEm: 1)
        let aberto = cicloLocal(7, periodo: periodoAberto)
        let periodoControle = periodoDeTeste(inicioEm: -10, fimEm: -5)
        let controle = cicloLocal(8, periodo: periodoControle)
        let dataControle = Calendar.current.date(byAdding: .day, value: -7, to: .now)!
        let diaControle = DiaSoftex(data: dataControle, saldo: 100)
        diaControle.backendId = 900
        diaControle.syncStatus = .synced
        ctx.insert(diaControle)
        diaControle.ciclo = controle
        let gastoControle = GastosDia(
            valor: 10, titulo: "Controle", categoria: .ALIMENTACAO,
            dia: diaControle, backendId: 950
        )
        gastoControle.syncStatus = .synced
        ctx.insert(gastoControle)
        try ctx.save()

        let api = FakeListasAPI(
            paginas: [[
                cicloDoServidor(7, periodo: periodoAberto),
                cicloDoServidor(8, periodo: periodoControle),
            ]],
            diasPorCiclo: [7: diasDoServidor(cicloId: 7), 8: []]
        )
        let erros = ErrorManager()
        let tipoDia = String(describing: DiaSoftex.self)
        let vm = CiclosViewModel(
            api: api,
            estaConectado: { true },
            observarRede: false,
            falharFetch: { tipo in tipo == tipoDia }
        )
        vm.pedirEnvio = { }
        vm.modelContext = ctx
        vm.errorManager = erros

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        #expect(vm.atualCiclo.id == aberto.id)
        #expect(erros.isPresented)
        #expect(erros.title == FrasesDeErroLocal.tituloLeitura)
        #expect(erros.message == FrasesDeErroLocal.leitura)

        let diasRestantes = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        let gastosRestantes = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(diasRestantes.map(\.id) == [diaControle.id])
        #expect(gastosRestantes.map(\.id) == [gastoControle.id])
    }

    /// A abertura aproveita a leitura antecipada e a troca de viagem usa a
    /// busca direta. As duas têm de ler as mesmas três páginas (100, 100 e 40)
    /// com os mesmos `skip`: uma divergência aqui faz os dois caminhos verem
    /// viagens diferentes.
    @Test func aberturaETrocaDeViagemLeemAsTresPaginasComOsMesmosSkips() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let aberto = cicloLocal(7)
        try ctx.save()
        let api = FakeListasAPI(
            paginas: [[cicloDoServidor(7)]],
            diasPorCiclo: [
                7: diasDoServidor(cicloId: 7),
                8: diasDoServidor(cicloId: 8),
            ]
        )
        let vm = CiclosViewModel(api: api, estaConectado: { true }, observarRede: false)
        vm.pedirEnvio = { }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        #expect(vm.atualCiclo.id == aberto.id)
        #expect(api.diasBuscados == [7, 7, 7])
        #expect(api.diasSkipsChamados == [0, 100, 200])

        let outra = cicloLocal(8)
        try ctx.save()
        vm.allCiclos.append(outra)
        vm.abrirViagem(outra)
        await vm.loadMoreDiasTask?.value

        #expect(api.diasBuscados == [7, 7, 7, 8, 8, 8])
        #expect(api.diasSkipsChamados == [0, 100, 200, 0, 100, 200])
    }
}

}  // extension UsuarioGlobalTests
