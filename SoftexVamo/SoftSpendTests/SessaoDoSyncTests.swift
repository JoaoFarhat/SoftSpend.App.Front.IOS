import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Um sync por sessão (`SessaoDeSync`: dono + época), um de cada vez.
/// O usuário logado vem de um `UsuarioFalso` (ver `TrocaDeContaSyncTests`),
/// sem mexer no `AuthService.shared`.
@MainActor
struct SessaoDoSyncTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    let usuario = UsuarioFalso("A")

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
    }

    /// Viagem criada sem internet (nada com `backendId`), já salva.
    func criarViagem(userId: String, comDiaEGasto: Bool) throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: comDiaEGasto ? 25 : 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Viagem \(userId)", dias: []
        )
        ctx.insert(ciclo)
        if comDiaEGasto {
            let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 100)
            ctx.insert(dia)
            dia.ciclo = ciclo
            let gasto = GastosDia(valor: 25, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
            ctx.insert(gasto)
        }
        try ctx.save()
    }

    /// `SyncManager` com o usuário falso; o motor **sem** `usuarioAtual`: só
    /// a época da sessão protege a troca de conta.
    func novoManager() -> SyncManager {
        let usuario = self.usuario
        let manager = SyncManager(estaConectado: { true }, usuarioLogado: { usuario.id })
        manager.injetarSyncActor(SyncActor(modelContainer: container, api: api))
        return manager
    }

    /// Dá vez às tarefas prontas sem consultar o relógio: se um segundo sync
    /// furasse a fila, ele teria caminho livre para registrar a chamada na
    /// API falsa enquanto a primeira continua parada no portão.
    func darVezAsTarefas() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func esperarIntocado(_ item: any Syncavel) {
        #expect(item.syncStatus == .pending)
        #expect(item.tentativas == 0)
        #expect(item.syncError == nil)
        #expect(item.proximaTentativaEm == nil)
    }

    // MARK: - Logout no meio do sync

    /// A sai (logout) e B entra com o `POST` da viagem de A em voo: a resposta
    /// é ignorada, nada de A é gravado nem enviado depois, e o sync de B só
    /// começa quando o de A termina.
    @Test func logoutNoMeioNaoGravaNadaNoUsuarioSeguinte() async throws {
        try criarViagem(userId: "A", comDiaEGasto: true)
        let portao = api.segurar(.postCiclo)
        let manager = novoManager()

        let primeira = Task { await manager.sync() }
        try #require(await portao.chegouAntes(doFimDe: primeira), "o sync não chegou ao postCiclo")

        manager.encerrarSessao() // logout de A
        #expect(manager.pendentesRestantes == 0)
        usuario.trocar(para: "B")
        try criarViagem(userId: "B", comDiaEGasto: false)
        let segunda = Task { await manager.sync() }

        // O sync de B espera o de A (parado no portão) terminar: com a
        // primeira chamada segurada, qualquer sincronização que furasse a
        // fila registraria uma segunda chamada na API falsa.
        await darVezAsTarefas()
        #expect(api.chamadas == [.postCiclo])

        await portao.liberar()
        await primeira.value
        await segunda.value

        // Só o POST de A que já estava em voo e o de B.
        #expect(api.chamadas == [.postCiclo, .postCiclo])
        let ctx = ModelContext(container)
        let ciclos = try ctx.fetch(FetchDescriptor<CicloSoftex>())
        let cicloA = try #require(ciclos.first { $0.userId == "A" })
        #expect(cicloA.backendId == nil)
        esperarIntocado(cicloA)
        let dia = try #require(try ctx.fetch(FetchDescriptor<DiaSoftex>()).first)
        #expect(dia.backendId == nil)
        esperarIntocado(dia)
        let gasto = try #require(try ctx.fetch(FetchDescriptor<GastosDia>()).first)
        #expect(gasto.backendId == nil)
        esperarIntocado(gasto)

        let cicloB = try #require(ciclos.first { $0.userId == "B" })
        #expect(cicloB.syncStatus == .synced)
        #expect(cicloB.backendId != nil)
        #expect(manager.pendentesRestantes == 0)
        #expect(manager.isSyncing == false)
    }

    /// Logout e a MESMA conta de volta: a época mudou, então a resposta do
    /// sync antigo também é ignorada — quem sobe é o sync novo.
    @Test func mesmaContaDeVoltaTambemIgnoraOSyncAntigo() async throws {
        try criarViagem(userId: "A", comDiaEGasto: true)
        let portao = api.segurar(.postCiclo)
        let manager = novoManager()

        let primeira = Task { await manager.sync() }
        try #require(await portao.chegouAntes(doFimDe: primeira), "o sync não chegou ao postCiclo")
        manager.encerrarSessao()
        let segunda = Task { await manager.sync() }
        await portao.liberar()
        await primeira.value
        await segunda.value

        // O POST antigo (resposta ignorada) e a volta nova, que acha a viagem
        // pelo `client_id` sem duplicar.
        #expect(api.chamadas == [.postCiclo, .postCiclo, .postDiasLote, .postGasto])
        #expect(api.ciclos.count == 1)
        let gasto = try #require(try ModelContext(container).fetch(FetchDescriptor<GastosDia>()).first)
        #expect(gasto.syncStatus == .synced)
        #expect(manager.pendentesRestantes == 0)
    }

    // MARK: - Pedidos seguidos

    /// Pedidos feitos com o sync rodando não abrem outro sync: viram uma volta
    /// a mais da mesma tarefa, depois da atual.
    @Test func pedidosSeguidosNaoRodamDoisSyncsAoMesmoTempo() async throws {
        try criarViagem(userId: "A", comDiaEGasto: true)
        let portao = api.segurar(.postCiclo)
        let manager = novoManager()

        let primeira = Task { await manager.sync() }
        try #require(await portao.chegouAntes(doFimDe: primeira), "o sync não chegou ao postCiclo")
        await manager.sync()
        await manager.sync(forcar: true)
        await manager.sync()
        #expect(api.chamadas == [.postCiclo])

        await portao.liberar()
        await primeira.value

        #expect(api.chamadas == [.postCiclo, .postDiasLote, .postGasto])
        #expect(api.ciclos.count == 1)
        #expect(manager.isSyncing == false)
        #expect(manager.pendentesRestantes == 0)
    }

    /// O motor também não roda dois `sync` ao mesmo tempo, mesmo chamado
    /// direto: o segundo espera na fila. Sem a fila, ele entraria no actor
    /// durante o `await` do primeiro e mandaria o POST da viagem de novo.
    @Test func doisSyncsNoMotorEsperamAVez() async throws {
        try criarViagem(userId: "A", comDiaEGasto: true)
        let portao = api.segurar(.postCiclo)
        let motor = SyncActor(modelContainer: container, api: api)

        let sessao = ControleDeSessao().abrir(userId: "A")
        let primeira = Task { await motor.sync(agora: .now, sessao: sessao) }
        try #require(await portao.chegouAntes(doFimDe: primeira), "o sync não chegou ao postCiclo")
        let segunda = Task { await motor.sync(agora: .now, sessao: sessao) }
        await darVezAsTarefas()
        #expect(api.chamadas == [.postCiclo])

        await portao.liberar()
        #expect(await primeira.value == 0)
        #expect(await segunda.value == 0)
        #expect(api.chamadas == [.postCiclo, .postDiasLote, .postGasto])
        #expect(api.ciclos.count == 1)
    }

    // MARK: - Controle da sessão

    @Test func epocaMudaNoLogoutENaTrocaDeConta() {
        let controle = ControleDeSessao()
        let a = controle.abrir(userId: "A")
        #expect(a.valida)
        #expect(controle.abrir(userId: "A").mesmaSessao(que: a))

        controle.encerrar()
        #expect(!a.valida)
        #expect(controle.seValida(a) { 1 } == nil)

        let deNovo = controle.abrir(userId: "A")
        #expect(deNovo.valida)
        #expect(!deNovo.mesmaSessao(que: a))
        #expect(controle.seValida(deNovo) { 1 } == 1)

        // Outra conta sem passar pelo logout também encerra a anterior.
        let b = controle.abrir(userId: "B")
        #expect(b.valida)
        #expect(!deNovo.valida)
    }

    /// Toda saída de sessão encerra o sync primeiro, antes de apagar tokens.
    @Test func logoutEncerraOSyncAntesDoResto() {
        let auth = AuthService.deTeste()
        var ordem: [String] = []
        auth.encerrarSync = { ordem.append("sync") }
        auth.apagarTokensDoKeychain = { ordem.append("keychain") }
        auth.desligarBloqueio = { ordem.append("bloqueio") }
        auth.descartarTokensEmMemoria = {}
        auth.apagarResumoDoWidget = {}
        auth.lerRefreshTokenParaRevogar = { nil }

        auth.logout(revogandoNoServidor: false)

        #expect(ordem == ["sync", "keychain", "bloqueio"])
    }
}
