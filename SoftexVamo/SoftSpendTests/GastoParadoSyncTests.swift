import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Conta os pedidos de envio do `CiclosViewModel` (`pedirEnvio`) e deixa o
/// teste esperar o primeiro — o ViewModel o dispara num `Task` à parte.
@MainActor
final class PedidosDeEnvio {
    private(set) var quantidade = 0
    private var esperando: [CheckedContinuation<Void, Never>] = []

    func registrar() {
        quantidade += 1
        let fila = esperando
        esperando = []
        fila.forEach { $0.resume() }
    }

    func esperarOPrimeiro() async {
        if quantidade > 0 { return }
        await withCheckedContinuation { esperando.append($0) }
    }
}

/// P4 de `docs/tratamento-erros-rede.md` (casos 15 a 22 do §7, iguais aos do
/// Android): o gasto que o servidor recusa pelo conteúdo (400, 409, 413, 422)
/// para na 3ª falha, fica de fora do envio (nem com `forcar`) e só volta por
/// "Tentar de novo", editar ou apagar.
@MainActor
/// Limite folgado: nos Macs do GitHub os testes `@MainActor` rodam juntos e um
/// deles já esperou 95 s a vez. O limite só existe para não travar o CI.
@Suite(.timeLimit(.minutes(10)))
struct GastoParadoSyncTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    let userId = "usuario-teste"
    let armazem = ArmazemDeChaveFalso(chave: ArmazemDeChaveFalso.chaveAleatoria())

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
    }

    nonisolated static func recusa(_ status: Int) -> APIError {
        APIError.serverError(message: "Conteúdo recusado", requestId: "r1", statusCode: status)
    }

    // MARK: Apoio

    var crypto: ComprovanteCrypto { ComprovanteCrypto(armazem: armazem) }

    func sync(forcar: Bool = true) async -> Int {
        await SyncActor(modelContainer: container, api: api, crypto: crypto)
            .sync(agora: .now, sessao: ControleDeSessao().abrir(userId: userId), forcar: forcar)
    }

    /// Viagem e dia já no servidor; o log de chamadas é zerado.
    func criarViagemSincronizada(gastoTotal: Decimal = 0) async throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: gastoTotal,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Cuiabá, MT", dias: []
        )
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 100)
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()
        #expect(await sync() == 0)
        try #require(api.ciclos.count == 1 && api.dias.count == 1)
        api.limparChamadas()
    }

    /// Gasto novo (pendente) no dia da viagem.
    @discardableResult
    func lancarGasto(_ titulo: String = "Almoço", valor: Decimal = 25, criadoEm: Date? = nil) throws -> UUID {
        let ctx = ModelContext(container)
        let dia = try #require(try ctx.fetch(FetchDescriptor<DiaSoftex>()).first)
        let gasto = GastosDia(valor: valor, titulo: titulo, categoria: .ALIMENTACAO, dia: dia)
        if let criadoEm { gasto.criadoEm = criadoEm }
        ctx.insert(gasto)
        try ctx.save()
        return gasto.id
    }

    func gastoLocal(_ id: UUID) throws -> GastosDia {
        let gastos = try ModelContext(container).fetch(FetchDescriptor<GastosDia>(predicate: #Predicate { $0.id == id }))
        return try #require(gastos.first)
    }

    func alterarGasto(_ id: UUID, _ alterar: (GastosDia) -> Void) throws {
        let ctx = ModelContext(container)
        let gasto = try #require(try ctx.fetch(FetchDescriptor<GastosDia>(predicate: #Predicate { $0.id == id })).first)
        alterar(gasto)
        try ctx.save()
    }

    /// O estado que a 3ª recusa deixa, montado direto no banco.
    func marcarParado(_ id: UUID) throws {
        try alterarGasto(id) { gasto in
            gasto.syncStatus = .failed
            gasto.tentativas = 3
            gasto.proximaTentativaEm = nil
            gasto.syncError = PoliticaDeReenvio.erroParouDeEnviar
        }
    }

    func esperarFalhaComum(_ id: UUID, tentativas: Int, mensagem: String = "Conteúdo recusado") throws {
        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .failed)
        #expect(gasto.tentativas == tentativas)
        #expect(gasto.proximaTentativaEm != nil)
        #expect(gasto.syncError == mensagem)
        #expect(!gasto.parouDeEnviar)
    }

    func esperarParado(_ id: UUID) throws {
        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .failed)
        #expect(gasto.tentativas == 3)
        #expect(gasto.proximaTentativaEm == nil)
        #expect(gasto.syncError == PoliticaDeReenvio.erroParouDeEnviar)
        #expect(gasto.parouDeEnviar)
    }

    /// ViewModel no mesmo banco, com a viagem aberta e o pedido de envio contado.
    func viewModel(
        pedidos: PedidosDeEnvio,
        salvarModelContext: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> (CiclosViewModel, ModelContext) {
        let ctx = ModelContext(container)
        let ciclo = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        let vm = CiclosViewModel(
            estaConectado: { false }, observarRede: false,
            crypto: crypto, salvarModelContext: salvarModelContext
        )
        vm.modelContext = ctx
        vm.pedirEnvio = { pedidos.registrar() }
        vm.replanejarLembretes = { _, _ in }
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return (vm, ctx)
    }

    // MARK: Caso 15 — falhas 1 e 2 com backoff, a 3ª para

    @Test(arguments: [400, 409, 413, 422])
    func postRecusadoParaNaTerceiraFalha(status: Int) async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        api.falhar(.postGasto, com: Self.recusa(status))

        _ = await sync()
        try esperarFalhaComum(id, tentativas: 1)
        _ = await sync()
        try esperarFalhaComum(id, tentativas: 2)
        _ = await sync()
        try esperarParado(id)

        #expect(api.chamadas == [.postGasto, .postGasto, .postGasto])
        #expect(api.gastos.isEmpty)
    }

    @Test func putRecusadoParaNaTerceiraFalha() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        #expect(await sync() == 0)
        try alterarGasto(id) { gasto in
            gasto.titulo = "Almoço editado"
            gasto.syncStatus = .pending
        }
        api.limparChamadas()
        api.falhar(.putGasto, com: Self.recusa(422))

        _ = await sync()
        try esperarFalhaComum(id, tentativas: 1)
        _ = await sync()
        try esperarFalhaComum(id, tentativas: 2)
        _ = await sync()
        try esperarParado(id)

        #expect(api.chamadas == [.putGasto, .putGasto, .putGasto])
        #expect(api.gastos.first?.titulo == "Almoço")
    }

    /// 413 no envio da nota para o gasto; os bytes da nota ficam guardados.
    @Test func comprovante413ParaOGasto() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        #expect(await sync() == 0)
        let cifrada = try crypto.criptografar(Data("nota grande demais".utf8))
        try alterarGasto(id) { gasto in
            gasto.comprovanteDataCriptografado = cifrada
            gasto.syncStatus = .pending
        }
        api.limparChamadas()
        api.falhar(.uploadComprovante, com: Self.recusa(413))

        _ = await sync()
        try esperarFalhaComum(id, tentativas: 1)
        _ = await sync()
        try esperarFalhaComum(id, tentativas: 2)
        _ = await sync()
        try esperarParado(id)

        #expect(api.chamadas.filter { $0 == .uploadComprovante }.count == 3)
        #expect(try gastoLocal(id).comprovanteDataCriptografado == cifrada)

        // Parado: nem o PUT nem a nota saem de novo.
        api.limparChamadas()
        _ = await sync()
        #expect(api.chamadas.isEmpty)
    }

    // MARK: Caso 16 — os outros erros nunca param

    nonisolated struct ErroQueNaoPara: Sendable, CustomTestStringConvertible {
        let nome: String
        let erro: any Error & Sendable
        var testDescription: String { nome }
    }

    nonisolated static let errosQueNaoParam: [ErroQueNaoPara] = [
        ErroQueNaoPara(nome: "500", erro: APIError.serverError(message: "Falha", requestId: "r1", statusCode: 500)),
        ErroQueNaoPara(nome: "503", erro: APIError.serverError(message: "Indisponível", requestId: "r1", statusCode: 503)),
        ErroQueNaoPara(nome: "rede", erro: URLError(.timedOut)),
        // Só o 403 de proxy ou firewall (sem `request_id`): o da API é `.semPermissao`,
        // que desfaz a alteração em vez de falhar (viagem compartilhada).
        ErroQueNaoPara(nome: "403 sem request_id",
                       erro: APIError.serverError(message: "forbidden", requestId: "-", statusCode: 403)),
        ErroQueNaoPara(nome: "404 sem request_id", erro: FakeSyncAPI.rotaInexistente),
        ErroQueNaoPara(nome: "429 daily_ai_limit",
                       erro: APIError.serverError(message: APIError.codigoLimiteDiarioIA, requestId: "r1", statusCode: 429)),
    ]

    @Test(arguments: errosQueNaoParam)
    func dezFalhasQueNaoSaoDeConteudoNuncaParam(_ caso: ErroQueNaoPara) async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        api.falhar(.postGasto, com: caso.erro)

        for vez in 1...10 {
            _ = await sync()
            let gasto = try gastoLocal(id)
            #expect(gasto.syncStatus == .failed)
            #expect(gasto.tentativas == vez)
            #expect(gasto.proximaTentativaEm != nil)
            #expect(!gasto.parouDeEnviar)
        }
        #expect(api.chamadas.filter { $0 == .postGasto }.count == 10)
    }

    // MARK: Caso 17 — parado não é tentado, nem com forcar

    @Test func paradoNaoEhTentadoNemComForcarEOsOutrosSobem() async throws {
        try await criarViagemSincronizada()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let parado = try lancarGasto("Parado", criadoEm: base)
        let outro = try lancarGasto("Outro", criadoEm: base.addingTimeInterval(1))
        try marcarParado(parado)

        _ = await sync(forcar: false)
        #expect(api.chamadas == [.postGasto])
        #expect(api.gastos.map(\.titulo) == ["Outro"])
        #expect(try gastoLocal(outro).syncStatus == .synced)

        api.limparChamadas()
        _ = await sync(forcar: true)
        #expect(api.chamadas.isEmpty)
        try esperarParado(parado)
    }

    /// Parado com a exclusão marcada sem passar pelo `deleteGasto` (que o
    /// recomeça): o `syncDeletions` também o deixa de fora.
    @Test func paradoFicaDeForaDasExclusoes() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        #expect(await sync() == 0)
        try marcarParado(id)
        try alterarGasto(id) { $0.deletadoEm = .now }
        api.limparChamadas()

        _ = await sync(forcar: true)

        #expect(api.chamadas.isEmpty)
    }

    // MARK: Caso 18 — Tentar de novo

    @Test func tentarDeNovoVoltaParaAFilaEPedeEnvio() async throws {
        try await criarViagemSincronizada(gastoTotal: 25)
        let id = try lancarGasto()
        try marcarParado(id)
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)

        try await vm.tentarDeNovoGasto(gastoId: id)
        await pedidos.esperarOPrimeiro()

        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .pending)
        #expect(gasto.tentativas == 0)
        #expect(gasto.syncError == nil)
        #expect(gasto.proximaTentativaEm == nil)
        #expect(pedidos.quantidade == 1)

        // O pedido é um `sync(forcar: true)`: o gasto sobe e vira enviado.
        #expect(await sync(forcar: true) == 0)
        #expect(api.chamadas == [.postGasto])
        #expect(try gastoLocal(id).syncStatus == .synced)
    }

    /// Gasto que não está parado não muda com o "Tentar de novo".
    @Test func tentarDeNovoEmGastoNaoParadoNaoMexe() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        let espera = Date().addingTimeInterval(600)
        try alterarGasto(id) { gasto in
            gasto.syncStatus = .failed
            gasto.tentativas = 2
            gasto.proximaTentativaEm = espera
            gasto.syncError = "Conteúdo recusado"
        }
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)

        try await vm.tentarDeNovoGasto(gastoId: id)

        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .failed)
        #expect(gasto.tentativas == 2)
        #expect(gasto.syncError == "Conteúdo recusado")
        #expect(pedidos.quantidade == 0)
    }

    // MARK: Caso 19 — Editar o parado

    @Test func editarParadoZeraEsobe() async throws {
        try await criarViagemSincronizada(gastoTotal: 25)
        let id = try lancarGasto()
        try marcarParado(id)
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)
        let dia = try #require(vm.atualCiclo.dias?.first)

        try await vm.editGasto(gastoId: id, novoDia: dia, titulo: "Almoço corrigido", value: 25, categoria: .ALIMENTACAO)

        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .pending)
        #expect(gasto.tentativas == 0)
        #expect(gasto.proximaTentativaEm == nil)
        #expect(gasto.syncError == nil)

        // Sobe na rodada seguinte, mesmo sem `forcar`.
        #expect(await sync(forcar: false) == 0)
        #expect(api.chamadas == [.postGasto])
        #expect(api.gastos.first?.titulo == "Almoço corrigido")
    }

    // MARK: Mexer na nota do parado

    /// A nota nova é conteúdo novo: anexar no gasto parado volta tudo ao zero.
    @Test func anexarNotaNoParadoRecomecaAContagem() async throws {
        try await criarViagemSincronizada(gastoTotal: 25)
        let id = try lancarGasto()
        try marcarParado(id)
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)

        try await vm.anexarComprovante(gastoId: id, imageData: Data("nota menor".utf8))
        await pedidos.esperarOPrimeiro()

        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .pending)
        #expect(gasto.tentativas == 0)
        #expect(gasto.syncError == nil)
        #expect(gasto.proximaTentativaEm == nil)
        #expect(gasto.comprovanteDataCriptografado != nil)
        #expect(!gasto.comprovanteParaRemover)
        #expect(pedidos.quantidade == 1)
    }

    /// Tirar a nota também é conteúdo novo: a remoção no parado volta ao zero.
    @Test func removerNotaDoParadoRecomecaAContagem() async throws {
        try await criarViagemSincronizada(gastoTotal: 25)
        let id = try lancarGasto()
        let cifrada = try crypto.criptografar(Data("nota grande".utf8))
        try alterarGasto(id) { $0.comprovanteDataCriptografado = cifrada }
        try marcarParado(id)
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)

        try await vm.removerComprovante(gastoId: id)
        await pedidos.esperarOPrimeiro()

        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .pending)
        #expect(gasto.tentativas == 0)
        #expect(gasto.syncError == nil)
        #expect(gasto.proximaTentativaEm == nil)
        #expect(gasto.comprovanteDataCriptografado == nil)
        #expect(gasto.comprovanteParaRemover)
        #expect(pedidos.quantidade == 1)
    }

    /// Em falha comum, anexar segue como antes: `.pending`, mas sem zerar as
    /// tentativas nem o prazo (o `sync(forcar: true)` da ação tenta na hora).
    @Test func anexarNotaEmFalhaComumMantemTentativasEPrazo() async throws {
        try await criarViagemSincronizada(gastoTotal: 25)
        let id = try lancarGasto()
        let espera = Date().addingTimeInterval(600)
        try alterarGasto(id) { gasto in
            gasto.syncStatus = .failed
            gasto.tentativas = 2
            gasto.proximaTentativaEm = espera
            gasto.syncError = "Conteúdo recusado"
        }
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)

        try await vm.anexarComprovante(gastoId: id, imageData: Data("nota menor".utf8))
        await pedidos.esperarOPrimeiro()

        let gasto = try gastoLocal(id)
        #expect(gasto.syncStatus == .pending)
        #expect(gasto.tentativas == 2)
        #expect(gasto.syncError == "Conteúdo recusado")
        // O banco pode perder uma fração mínima de segundo ao reler a data.
        #expect(abs((gasto.proximaTentativaEm ?? .distantPast).timeIntervalSince(espera)) < 0.001)
        #expect(pedidos.quantidade == 1)
    }

    /// O 413 depois da nota trocada é a primeira falha da contagem nova: fica
    /// com espera para tentar de novo, em vez de parar já na tentativa 4.
    @Test func notaTrocadaNoParadoRecusa413ViraPrimeiraFalhaComEspera() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        #expect(await sync() == 0)
        try marcarParado(id)
        api.limparChamadas()
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)
        try await vm.anexarComprovante(gastoId: id, imageData: Data("nota menor".utf8))
        await pedidos.esperarOPrimeiro()
        api.falhar(.uploadComprovante, com: Self.recusa(413))

        _ = await sync(forcar: true)

        try esperarFalhaComum(id, tentativas: 1)
        #expect(api.chamadas.filter { $0 == .uploadComprovante }.count == 1)
    }

    /// Falha ao salvar o recomeço: o erro sobe com a frase de gravação que o
    /// detalhe já mostra no alerta — o toque não termina em silêncio.
    @Test func tentarDeNovoComFalhaAoSalvarMostraErroDeGravacao() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        try marcarParado(id)
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos, salvarModelContext: { _ in
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError)
        })

        do {
            try await vm.tentarDeNovoGasto(gastoId: id)
            Issue.record("esperava a falha ao salvar o recomeço")
        } catch {
            #expect(error.localizedDescription == FrasesDeErroLocal.gravacao)
        }
        #expect(pedidos.quantidade == 0)
    }

    // MARK: Caso 20 — Apagar o parado

    @Test func apagarParadoSemBackendIdSaiSemChamada() async throws {
        try await criarViagemSincronizada(gastoTotal: 25)
        let id = try lancarGasto()
        try marcarParado(id)
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)

        try await vm.deleteGasto(gastoID: id)
        #expect(vm.atualCiclo.gasto_total == 0)

        _ = await sync(forcar: true)

        #expect(api.chamadas.isEmpty)
        let gasto = try gastoLocal(id)
        #expect(gasto.deletadoEm != nil)
        #expect(gasto.syncStatus == .synced)
        let ciclo = try #require(try ModelContext(container).fetch(FetchDescriptor<CicloSoftex>()).first)
        #expect(ciclo.gasto_total == 0)
    }

    @Test func apagarParadoComBackendIdMandaODelete() async throws {
        try await criarViagemSincronizada(gastoTotal: 25)
        let id = try lancarGasto()
        #expect(await sync() == 0)
        try marcarParado(id)
        api.limparChamadas()
        let pedidos = PedidosDeEnvio()
        let (vm, _) = try viewModel(pedidos: pedidos)

        try await vm.deleteGasto(gastoID: id)
        let marcado = try gastoLocal(id)
        #expect(marcado.syncStatus == .pending)
        #expect(marcado.tentativas == 0)
        #expect(marcado.syncError == nil)

        _ = await sync(forcar: true)

        #expect(api.chamadas == [.deleteGasto])
        #expect(api.gastos.isEmpty)
        #expect(try gastoLocal(id).syncStatus == .synced)
    }

    // MARK: Caso 21 — falha, falha, sucesso, falha, falha não para

    @Test func sucessoNoMeioZeraAContagem() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        api.roteirizar(.postGasto, erros: [Self.recusa(422), Self.recusa(422), nil])

        _ = await sync()
        _ = await sync()
        _ = await sync()
        #expect(try gastoLocal(id).syncStatus == .synced)
        #expect(try gastoLocal(id).tentativas == 0)

        try alterarGasto(id) { gasto in
            gasto.titulo = "Almoço editado"
            gasto.syncStatus = .pending
        }
        api.falhar(.putGasto, com: Self.recusa(422))
        _ = await sync()
        _ = await sync()

        try esperarFalhaComum(id, tentativas: 2)
    }

    // MARK: Caso 22 — troca de conta durante a 3ª falha

    @Test func trocaDeContaNaTerceiraFalhaNaoGravaNada() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        api.falhar(.postGasto, com: Self.recusa(422))
        _ = await sync()
        _ = await sync()
        try esperarFalhaComum(id, tentativas: 2)
        let antes = try gastoLocal(id).proximaTentativaEm

        let usuario = UsuarioFalso(userId)
        let syncActor = SyncActor(modelContainer: container, api: api, crypto: crypto, usuarioAtual: { usuario.id })
        let portao = api.segurar(.postGasto)
        let sessao = ControleDeSessao().abrir(userId: userId)
        let tarefa = Task { await syncActor.sync(agora: .now, sessao: sessao, forcar: true) }
        try #require(await portao.chegouAntes(doFimDe: tarefa), "o sync não chegou ao postGasto")
        usuario.trocar(para: "outra-conta")
        await portao.liberar()
        _ = await tarefa.value

        // A resposta (a 3ª recusa) foi ignorada: o gasto segue na 2ª falha.
        try esperarFalhaComum(id, tentativas: 2)
        #expect(try gastoLocal(id).proximaTentativaEm == antes)
    }

    // MARK: Mudança durante o envio

    /// A 3ª recusa foi da versão antiga: com o gasto editado no meio, ele não
    /// para nem conta a falha — a versão nova sobe na passada seguinte do
    /// mesmo sync, contando do zero.
    @Test func editadoDuranteATerceiraRecusaNaoPara() async throws {
        try await criarViagemSincronizada()
        let id = try lancarGasto()
        api.falhar(.postGasto, com: Self.recusa(422))
        _ = await sync()
        _ = await sync()

        let portao = api.segurar(.postGasto)
        let tarefa = Task { await sync() }
        try #require(await portao.chegouAntes(doFimDe: tarefa), "o sync não chegou ao postGasto")
        try alterarGasto(id) { $0.titulo = "Almoço corrigido" }
        // A chamada segurada já passou da leitura do roteiro e, depois do
        // portão, lê a falha contínua: a 3ª ainda recusa. A da passada
        // seguinte consome este roteiro e passa.
        api.roteirizar(.postGasto, erros: [nil])
        await portao.liberar()
        _ = await tarefa.value

        let gasto = try gastoLocal(id)
        #expect(!gasto.parouDeEnviar)
        #expect(gasto.syncStatus == .synced)
        #expect(gasto.tentativas == 0)
        #expect(api.gastos.first?.titulo == "Almoço corrigido")
    }
}
