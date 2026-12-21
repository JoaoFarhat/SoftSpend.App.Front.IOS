import Testing
import Foundation
import SwiftData
@testable import SoftSpend

@MainActor
private final class ContadorDeBuscasDeCiclo {
    var valor = 0
}

// Em série com as outras suítes do usuário global: ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// Falha de leitura do SwiftData não pode virar "não achei a viagem" (o que
/// inseria uma cópia) nem autorizar a limpeza de viagens sumidas. Na arrumação
/// de cópias já existentes, a cópia com alteração local ainda não enviada fica.
@MainActor
struct CiclosDuplicadosTests {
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

    /// Entra com o usuário do teste e devolve o anterior para o `defer`.
    func entrarComoUsuario() -> UserModel? {
        let anterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        return anterior
    }

    func ciclo(
        _ backendId: Int?,
        clientId: String = UUID().uuidString,
        status: SyncStatus = .synced,
        criadoEm: Date = .now
    ) -> CicloSoftex {
        let c = CicloSoftex(
            clientId: clientId, userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Viagem \(backendId ?? 0)", dias: []
        )
        c.backendId = backendId
        c.syncStatus = status
        c.criadoEm = criadoEm
        ctx.insert(c)
        return c
    }

    /// Uma viagem como vem na página do servidor; não entra no banco pelo teste.
    func cicloDoServidor(_ backendId: Int, clientId: String = UUID().uuidString) -> CicloSoftex {
        let c = CicloSoftex(
            clientId: clientId, userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Viagem \(backendId)", dias: []
        )
        c.backendId = backendId
        c.syncStatus = .synced
        return c
    }

    func dia(em ciclo: CicloSoftex, offset: Int) -> DiaSoftex {
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        let d = DiaSoftex(
            data: base.addingTimeInterval(TimeInterval(offset) * 86_400),
            saldo: 100
        )
        ctx.insert(d)
        d.ciclo = ciclo
        return d
    }

    func ciclosNoBanco() throws -> [CicloSoftex] {
        try ctx.fetch(FetchDescriptor<CicloSoftex>())
    }

    func diasNoBanco() throws -> [DiaSoftex] {
        try ctx.fetch(FetchDescriptor<DiaSoftex>())
    }

    /// A primeira carga já passa pela deduplicação antes mesmo de falar com a rede.
    func carregarOffline() async {
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { }
        vm.modelContext = ctx
        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
    }

    // MARK: Falha de leitura na página do servidor

    /// Com o fetch de `CicloSoftex` falhando na hora do upsert, a página não
    /// insere a viagem do servidor como cópia, não apaga a que sumiu do servidor
    /// e mostra a frase pronta de leitura. As três primeiras buscas passam para
    /// montar a leitura com candidatos à limpeza; a falha vem na busca da segunda
    /// viagem da página, depois das duas buscas da primeira.
    @Test func falhaNaBuscaNaoInsereNemApagaEMostraFraseDeLeitura() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let casada = ciclo(1, clientId: "cliente-1")
        let sumidaDoServidor = ciclo(99, clientId: "cliente-99")
        try ctx.save()

        let api = FakeListasAPI(paginas: [[
            cicloDoServidor(2),
            cicloDoServidor(1, clientId: casada.clientId),
        ]])
        let erros = ErrorManager()
        let tipoCiclo = String(describing: CicloSoftex.self)
        let contador = ContadorDeBuscasDeCiclo()
        let vm = CiclosViewModel(
            api: api,
            estaConectado: { true },
            falharFetch: { tipo in
                guard tipo == tipoCiclo else { return false }
                contador.valor += 1
                return contador.valor > 5
            }
        )
        vm.pedirEnvio = { }
        vm.modelContext = ctx
        vm.errorManager = erros

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value

        #expect(api.antesDeChamados == [nil])
        // 3 buscas da abertura + 2 da primeira viagem da página; a 6ª falha já
        // na segunda. Sem a fase de busca separada, a primeira já teria entrado.
        #expect(contador.valor == 6)
        #expect(erros.isPresented)
        #expect(erros.title == FrasesDeErroLocal.tituloLeitura)
        #expect(erros.message == FrasesDeErroLocal.leitura)
        #expect(vm.leituraDeCiclos == nil)

        let ids = Set(try ciclosNoBanco().map(\.id))
        #expect(ids == [casada.id, sumidaDoServidor.id])
    }

    // MARK: Arrumação das cópias

    /// A cópia mais nova tem uma edição ainda não enviada: é ela que fica, e os
    /// dias das duas passam para ela. Pela regra antiga a mais antiga ficava e a
    /// edição sumia sem aviso.
    @Test func copiaNovaComAlteracaoLocalFicaComOsDiasDasDuas() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let antiga = ciclo(7, criadoEm: Date(timeIntervalSince1970: 1_000))
        let nova = ciclo(7, status: .pending, criadoEm: Date(timeIntervalSince1970: 2_000))
        nova.titulo = "Título editado"
        let diaDaAntiga = dia(em: antiga, offset: 0)
        let diaDaNova = dia(em: nova, offset: 1)
        try ctx.save()

        await carregarOffline()

        let ciclos = try ciclosNoBanco()
        #expect(ciclos.count == 1)
        #expect(ciclos.first?.id == nova.id)
        #expect(ciclos.first?.titulo == "Título editado")
        #expect(ciclos.first?.syncStatus == .pending)

        let dias = try diasNoBanco()
        #expect(Set(dias.map(\.id)) == [diaDaAntiga.id, diaDaNova.id])
        #expect(dias.allSatisfy { $0.ciclo?.id == nova.id })
    }

    /// Exclusão ainda não enviada também é alteração local: a cópia marcada
    /// para apagar fica, senão o pedido de exclusão sumia sem aviso.
    @Test func copiaComExclusaoPendenteFica() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let antiga = ciclo(7, criadoEm: Date(timeIntervalSince1970: 1_000))
        let nova = ciclo(7, criadoEm: Date(timeIntervalSince1970: 2_000))
        nova.deletadoEm = Date(timeIntervalSince1970: 3_000)
        let diaDaAntiga = dia(em: antiga, offset: 0)
        let diaDaNova = dia(em: nova, offset: 1)
        try ctx.save()

        await carregarOffline()

        let ciclos = try ciclosNoBanco()
        #expect(ciclos.count == 1)
        #expect(ciclos.first?.id == nova.id)
        #expect(ciclos.first?.deletadoEm != nil)

        let dias = try diasNoBanco()
        #expect(Set(dias.map(\.id)) == [diaDaAntiga.id, diaDaNova.id])
        #expect(dias.allSatisfy { $0.ciclo?.id == nova.id })
    }

    /// Sem alteração local em nenhuma das cópias, vale a regra de antes: fica a
    /// mais antiga, recebendo os dias da mais nova.
    @Test func copiasSemAlteracaoLocalDeixamAMaisAntiga() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let antiga = ciclo(7, criadoEm: Date(timeIntervalSince1970: 1_000))
        let nova = ciclo(7, criadoEm: Date(timeIntervalSince1970: 2_000))
        let diaDaAntiga = dia(em: antiga, offset: 0)
        let diaDaNova = dia(em: nova, offset: 1)
        try ctx.save()

        await carregarOffline()

        let ciclos = try ciclosNoBanco()
        #expect(ciclos.count == 1)
        #expect(ciclos.first?.id == antiga.id)

        let dias = try diasNoBanco()
        #expect(Set(dias.map(\.id)) == [diaDaAntiga.id, diaDaNova.id])
        #expect(dias.allSatisfy { $0.ciclo?.id == antiga.id })
    }

    /// Com alteração local nas duas cópias, nenhuma delas sozinha decide: fica a
    /// mais antiga, como antes.
    @Test func copiasComAlteracaoLocalNasDuasDeixamAMaisAntiga() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let antiga = ciclo(7, status: .pending, criadoEm: Date(timeIntervalSince1970: 1_000))
        let nova = ciclo(7, status: .failed, criadoEm: Date(timeIntervalSince1970: 2_000))
        let diaDaAntiga = dia(em: antiga, offset: 0)
        let diaDaNova = dia(em: nova, offset: 1)
        try ctx.save()

        await carregarOffline()

        let ciclos = try ciclosNoBanco()
        #expect(ciclos.count == 1)
        #expect(ciclos.first?.id == antiga.id)

        let dias = try diasNoBanco()
        #expect(Set(dias.map(\.id)) == [diaDaAntiga.id, diaDaNova.id])
        #expect(dias.allSatisfy { $0.ciclo?.id == antiga.id })
    }

    /// A cópia criada no aparelho ainda sem `backendId` (resposta do POST
    /// perdida) liga na cópia do servidor pelo `clientId`. Ela tem alteração
    /// local, fica — e recebe o `backendId` para o próximo envio ser PUT/DELETE,
    /// não um POST que criaria outra viagem no servidor.
    @Test func copiaSemBackendIdComAlteracaoRecebeOIdDaCopiaDoServidor() async throws {
        let usuarioAnterior = entrarComoUsuario()
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let antiga = ciclo(nil, clientId: "cliente-ligado", status: .pending,
                           criadoEm: Date(timeIntervalSince1970: 1_000))
        let nova = ciclo(7, clientId: "cliente-ligado",
                         criadoEm: Date(timeIntervalSince1970: 2_000))
        let diaDaAntiga = dia(em: antiga, offset: 0)
        let diaDaNova = dia(em: nova, offset: 1)
        try ctx.save()

        await carregarOffline()

        let ciclos = try ciclosNoBanco()
        #expect(ciclos.count == 1)
        #expect(ciclos.first?.id == antiga.id)
        #expect(ciclos.first?.backendId == 7)
        #expect(ciclos.first?.syncStatus == .pending)

        let dias = try diasNoBanco()
        #expect(Set(dias.map(\.id)) == [diaDaAntiga.id, diaDaNova.id])
        #expect(dias.allSatisfy { $0.ciclo?.id == antiga.id })
    }
}

}
