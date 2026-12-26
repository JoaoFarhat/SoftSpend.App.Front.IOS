import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// O relatório PDF/CSV é montado pelo servidor (`GET /ciclos/{id}/export`):
/// alterações que ainda não subiram — gasto feito sem internet, edição ou
/// exclusão que não foi enviada — ficariam fora dele sem aviso, ruim para
/// prestação de contas. O `exportarCiclo` força um sync com teto antes de
/// exportar e devolve `.pendencias(n)` quando sobram dias/gastos não
/// enviados; a FecharViagemView então pergunta "gerar assim mesmo"
/// (`aceitarPendencias: true`, que exporta direto).
@MainActor
struct ExportarComPendenciasTests {
    let container: ModelContainer
    let ctx: ModelContext
    let api = FakeAssinaturaAPI()

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    // MARK: - Apoio

    /// Assinatura carregada com (ou sem) acesso, como a `Fabrica` dos
    /// `BloqueiosAssinaturaTests`.
    func assinatura(temAcesso: Bool = true) async -> AssinaturaViewModel {
        api.estado = AssinaturaResponse(
            status: temAcesso ? "active" : "none",
            temAcesso: temAcesso, expiraEm: nil, produto: nil,
            appAccountToken: FakeAssinaturaAPI.token.uuidString
        )
        let vm = AssinaturaViewModel(
            loja: FakeLojaAssinatura(), api: api,
            usuarioLogado: { "usuario-1" }, sincronizar: {}
        )
        await vm.carregarEstado()
        return vm
    }

    /// Viagem toda no servidor (`.synced`) com um dia e um gasto também
    /// sincronizados.
    func viagemSincronizada(
        backendId: Int = 7,
        diaBackendId: Int = 50,
        gastoBackendId: Int = 9,
        titulo: String = "Cuiabá, MT"
    ) throws -> (CicloSoftex, DiaSoftex, GastosDia) {
        let c = CicloSoftex(
            userId: "usuario-1", valor_total: 600, gasto_total: 40,
            periodo: "01/09 - 03/09", diaria: 200, titulo: titulo, dias: []
        )
        c.backendId = backendId
        c.syncStatus = .synced
        ctx.insert(c)
        let d = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 200)
        d.backendId = diaBackendId
        d.syncStatus = .synced
        ctx.insert(d)
        d.ciclo = c
        let g = GastosDia(valor: 40, titulo: "Almoço", categoria: .ALIMENTACAO, dia: d)
        g.backendId = gastoBackendId
        g.syncStatus = .synced
        ctx.insert(g)
        try ctx.save()
        return (c, d, g)
    }

    func viewModel(acesso: AssinaturaViewModel, ciclo: CicloSoftex) -> CiclosViewModel {
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.assinatura = acesso
        vm.atualCiclo = ciclo
        return vm
    }

    @Test func mensagemDoExportarSeparaSemRedeServidorEDemaisErros() throws {
        let semRede = try #require(mensagemDoExportar(URLError(.notConnectedToInternet)))
        #expect(semRede.titulo == "Sem conexão")
        #expect(semRede.mensagem == "Você precisa estar online para exportar o relatório.")

        for erro in [URLError(.timedOut), URLError(.secureConnectionFailed)] {
            let mensagem = try #require(mensagemDoExportar(erro))
            #expect(mensagem.titulo == "Erro")
            #expect(mensagem.mensagem == "Sem conexão com o servidor. Confira a internet e tente de novo.")
        }

        let apiError = APIError.serverError(message: "subscription_required", requestId: "req-9", statusCode: 403)
        #expect(mensagemDoExportar(apiError) == nil)
    }

    /// Viagem toda enviada: exporta sem chamar o sync.
    @Test func viagemTodaEnviadaExportaSemSync() async throws {
        let (c, _, _) = try viagemSincronizada()
        let vm = viewModel(acesso: await assinatura(), ciclo: c)
        var syncs = 0, rede = 0
        vm.sincronizarAntesDeExportar = { syncs += 1 }
        vm.exportarRemoto = { _, _, _ in rede += 1; return Data([1, 2, 3]) }

        let resultado = try await vm.exportarCiclo(ciclo: c, formato: .pdf)

        #expect(syncs == 0)
        #expect(rede == 1)
        guard case .arquivo(let url) = resultado else {
            Issue.record("esperava .arquivo, veio \(resultado)")
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
    }

    /// Gasto feito sem internet: o sync com teto o envia (`.synced`) e a
    /// exportação sai na mesma chamada.
    @Test func gastoPendenteEnviadoNoSyncExportaUmaVez() async throws {
        let (c, _, g) = try viagemSincronizada()
        g.backendId = nil
        g.syncStatus = .pending
        let vm = viewModel(acesso: await assinatura(), ciclo: c)
        var syncs = 0, rede = 0
        vm.sincronizarAntesDeExportar = {
            syncs += 1
            g.backendId = 40
            g.syncStatus = .synced
        }
        vm.exportarRemoto = { _, _, _ in rede += 1; return Data([1]) }

        let resultado = try await vm.exportarCiclo(ciclo: c, formato: .pdf)

        #expect(syncs == 1)
        #expect(rede == 1)
        guard case .arquivo(let url) = resultado else {
            Issue.record("esperava .arquivo, veio \(resultado)")
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }
    }

    /// O fim do envio relê a lista e pode trocar o `atualCiclo` no meio da
    /// exportação: o download e o nome do arquivo continuam sendo da viagem
    /// que estava na tela de fechar.
    @Test func exportacaoUsaViagemPedidaMesmoQuandoSyncTrocaAtual() async throws {
        let (lisboa, _, gastoLisboa) = try viagemSincronizada(
            backendId: 17, diaBackendId: 170, gastoBackendId: 171, titulo: "Lisboa")
        let (recife, _, _) = try viagemSincronizada(
            backendId: 23, diaBackendId: 230, gastoBackendId: 231, titulo: "Recife")
        gastoLisboa.backendId = nil
        gastoLisboa.syncStatus = .pending
        let vm = viewModel(acesso: await assinatura(), ciclo: lisboa)
        var idExportado: Int?
        vm.sincronizarAntesDeExportar = {
            gastoLisboa.backendId = 171
            gastoLisboa.syncStatus = .synced
            vm.atualCiclo = recife
        }
        vm.exportarRemoto = { id, _, _ in
            idExportado = id
            return Data([1, 2, 3])
        }

        let resultado = try await vm.exportarCiclo(ciclo: lisboa, formato: .pdf)

        #expect(vm.atualCiclo.id == recife.id)
        #expect(idExportado == 17)
        guard case .arquivo(let url) = resultado else {
            Issue.record("esperava .arquivo, veio \(resultado)")
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.lastPathComponent == "relatorio_Lisboa.pdf")
    }

    /// A contagem do aviso "alterações ficam fora do relatório" também é só
    /// da viagem pedida, mesmo quando a releitura troca a viagem aberta para
    /// outra com mais pendências.
    @Test func pendenciasContamSoItensDaViagemPedidaQuandoSyncTrocaAtual() async throws {
        let (lisboa, _, gastoLisboa) = try viagemSincronizada(
            backendId: 17, diaBackendId: 170, gastoBackendId: 171, titulo: "Lisboa")
        let (recife, diaRecife, gastoRecife) = try viagemSincronizada(
            backendId: 23, diaBackendId: 230, gastoBackendId: 231, titulo: "Recife")
        gastoLisboa.syncStatus = .pending
        gastoRecife.syncStatus = .pending
        let outroGastoRecife = GastosDia(valor: 10, titulo: "Táxi", categoria: .TRANSPORTE, dia: diaRecife)
        outroGastoRecife.syncStatus = .pending
        ctx.insert(outroGastoRecife)
        try ctx.save()
        #expect(lisboa.alteracoesNaoEnviadas == 1)
        #expect(recife.alteracoesNaoEnviadas == 2)
        let vm = viewModel(acesso: await assinatura(), ciclo: lisboa)
        var syncs = 0, rede = 0
        vm.sincronizarAntesDeExportar = {
            syncs += 1
            vm.atualCiclo = recife
        }
        vm.exportarRemoto = { _, _, _ in rede += 1; return Data([1]) }

        let resultado = try await vm.exportarCiclo(ciclo: lisboa, formato: .pdf)

        #expect(resultado == .pendencias(1))
        #expect(syncs == 1)
        #expect(rede == 0)
    }

    /// O sync rodou mas não resolveu: `.pendencias(1)` e o `exportarRemoto`
    /// nunca é chamado — o relatório incompleto não sai sem a pessoa saber.
    @Test func syncQueNaoResolveDevolvePendenciasSemExportar() async throws {
        let (c, _, g) = try viagemSincronizada()
        g.syncStatus = .pending // edição que não subiu
        let vm = viewModel(acesso: await assinatura(), ciclo: c)
        var syncs = 0, rede = 0
        vm.sincronizarAntesDeExportar = { syncs += 1 }
        vm.exportarRemoto = { _, _, _ in rede += 1; return Data([1]) }

        let resultado = try await vm.exportarCiclo(ciclo: c, formato: .pdf)

        #expect(resultado == .pendencias(1))
        #expect(syncs == 1)
        #expect(rede == 0)
    }

    /// Sync travado (rede ruim) não segura a exportação: passado o teto de
    /// 50 ms, devolve `.pendencias` — o sync segue sozinho em background,
    /// nunca é cancelado.
    @Test func syncTravadoDevolvePendenciasDepoisDoTeto() async throws {
        let (c, _, g) = try viagemSincronizada()
        g.syncStatus = .pending
        let vm = viewModel(acesso: await assinatura(), ciclo: c)
        vm.tetoSyncExportacao = .milliseconds(50)
        var syncTerminou = false, rede = 0
        vm.sincronizarAntesDeExportar = {
            try? await Task.sleep(for: .seconds(60))
            syncTerminou = true
        }
        vm.exportarRemoto = { _, _, _ in rede += 1; return Data([1]) }

        let resultado = try await vm.exportarCiclo(ciclo: c, formato: .pdf)

        // Sem medir o relógio: com os testes em paralelo, o simulador do CI
        // chegou a levar mais de 30 s só para voltar à MainActor (PR #164).
        // `!syncTerminou` já prova que a exportação não esperou os 60 s.
        #expect(resultado == .pendencias(1))
        #expect(!syncTerminou)
        #expect(rede == 0)
    }

    /// "Gerar assim mesmo": exporta direto, sem sync nem checagem — a
    /// pessoa já foi avisada das pendências.
    @Test func aceitarPendenciasExportaSemSync() async throws {
        let (c, _, g) = try viagemSincronizada()
        g.syncStatus = .pending
        let vm = viewModel(acesso: await assinatura(), ciclo: c)
        var syncs = 0, rede = 0
        vm.sincronizarAntesDeExportar = { syncs += 1 }
        vm.exportarRemoto = { _, _, _ in rede += 1; return Data([1, 2, 3]) }

        let resultado = try await vm.exportarCiclo(ciclo: c, formato: .pdf, aceitarPendencias: true)

        #expect(syncs == 0)
        #expect(rede == 1)
        guard case .arquivo(let url) = resultado else {
            Issue.record("esperava .arquivo, veio \(resultado)")
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
    }

    @Test func viagemNaoEnviadaExplicaQuePrecisaEnviarAntesDeExportar() async throws {
        let (c, _, _) = try viagemSincronizada()
        c.backendId = nil
        c.syncStatus = .pending
        let vm = viewModel(acesso: await assinatura(), ciclo: c)
        vm.sincronizarAntesDeExportar = {}

        do {
            _ = try await vm.exportarCiclo(ciclo: c, formato: .pdf)
            Issue.record("esperava recusa de viagem não enviada")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.exportarSemEnvio)
        }
    }

    /// Sem acesso: a porta da assinatura vem antes de tudo — `.bloqueado`,
    /// planos abertos, nem sync nem download.
    @Test func semAcessoDevolveBloqueadoSemChamarNada() async throws {
        let (c, _, g) = try viagemSincronizada()
        g.syncStatus = .pending
        let acesso = await assinatura(temAcesso: false)
        let vm = viewModel(acesso: acesso, ciclo: c)
        var syncs = 0, rede = 0
        vm.sincronizarAntesDeExportar = { syncs += 1 }
        vm.exportarRemoto = { _, _, _ in rede += 1; return Data([1]) }

        let resultado = try await vm.exportarCiclo(ciclo: c, formato: .pdf)

        #expect(resultado == .bloqueado)
        #expect(acesso.planosAbertos)
        #expect(syncs == 0)
        #expect(rede == 0)
    }
}
