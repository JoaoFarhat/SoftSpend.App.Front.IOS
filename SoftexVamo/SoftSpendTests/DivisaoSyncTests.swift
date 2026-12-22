import Testing
import Foundation
import SwiftData
@testable import SoftSpend

// Em série com as outras suítes do usuário global (o `CiclosViewModel` casa os
// ciclos pelo usuário logado): ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// Divisão da viagem (decisão de 14/12, V4 do banco local): o app envia e lê
/// `participantes` da viagem e `divisao` do gasto. Sem tela ainda — os campos
/// entram pelo `CiclosViewModel` (ou direto no modelo) e sobem pelo
/// `SyncActor`. Molde do `MoedaSyncTests`.
@MainActor
struct DivisaoSyncTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    /// O mesmo usuário que o `CiclosViewModel` usa para casar os ciclos.
    let userId: String
    let crypto = ComprovanteCrypto(armazem: ArmazemDeChaveFalso())

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    // MARK: Apoio

    struct Local {
        let ctx: ModelContext
        let ciclo: CicloSoftex
        let dia: DiaSoftex
        let gasto: GastosDia
    }

    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    static let grupo = [Participante(id: "ana", nome: "Ana"), Participante(id: "beto", nome: "Beto")]

    /// R$ 55: Ana pagou; eu 30,50 e Ana 24,50.
    var porValores: DivisaoDoGasto {
        DivisaoDoGasto(pagoPor: "ana", modo: .valores, entre: ["eu", "ana"],
                       partes: ["eu": dec("30.5"), "ana": dec("24.5")])
    }

    static let igual = DivisaoDoGasto(pagoPor: "eu", modo: .igual, entre: ["eu", "ana", "beto"])

    /// Viagem com Ana e Beto → dia → gasto de R$ 55 dividido por valores,
    /// criados sem internet.
    func criarViagemDividida(divisao: DivisaoDoGasto? = nil) throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 3000, gasto_total: 55,
            periodo: "01/09 - 03/09", diaria: 1000, titulo: "Praia", dias: []
        )
        ciclo.definirParticipantes(Self.grupo)
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let gasto = GastosDia(valor: 55, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        MudancaNaDivisao.definir(divisao ?? porValores).aplicar(em: gasto)
        ctx.insert(gasto)
        try ctx.save()
    }

    /// Lê num contexto novo, exigindo um de cada (nada duplicado nem revivido).
    func lerLocal() throws -> Local {
        let ctx = ModelContext(container)
        let ciclos = try ctx.fetch(FetchDescriptor<CicloSoftex>())
        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        try #require(ciclos.count == 1 && dias.count == 1 && gastos.count == 1)
        return Local(ctx: ctx, ciclo: ciclos[0], dia: dias[0], gasto: gastos[0])
    }

    func sync() async -> Int {
        await SyncActor(modelContainer: container, api: api, crypto: crypto)
            .sync(agora: .now, sessao: ControleDeSessao().abrir(userId: userId), forcar: true)
    }

    func iniciarSync() -> Task<Int, Never> {
        let syncActor = SyncActor(modelContainer: container, api: api, crypto: crypto)
        let usuario = userId
        return Task { await syncActor.sync(agora: .now, sessao: ControleDeSessao().abrir(userId: usuario), forcar: true) }
    }

    func viewModel(_ local: Local) -> CiclosViewModel {
        let vm = CiclosViewModel(estaConectado: { false }, crypto: crypto)
        vm.pedirEnvio = {}
        vm.modelContext = local.ctx
        vm.allCiclos = [local.ciclo]
        vm.atualCiclo = local.ciclo
        return vm
    }

    /// A divisão que um JSON livre (pedido ou servidor falso) carrega.
    func lida(_ json: JSONLivre?) -> DivisaoDoGasto? {
        JSONLivre.ler(DivisaoDoGasto.self, de: json?.textoJSON)
    }

    func grupoLido(_ json: JSONLivre?) -> [Participante]? {
        JSONLivre.ler([Participante].self, de: json?.textoJSON)
    }

    func json(_ valor: some Encodable) -> JSONLivre? {
        JSONLivre(textoJSON: JSONLivre.texto(de: valor))
    }

    /// Campo da resposta com valor.
    func valor(_ valor: some Encodable) -> CampoDaResposta<JSONLivre> {
        CampoDaResposta(json(valor))
    }

    /// O que o servidor falso tem agora, no formato do `GET /ciclos/{id}/dias`.
    /// `divisao` troca a do servidor (editada em outro aparelho, `null` ou
    /// sem a chave); `nil` usa a que o servidor falso responderia.
    func diasDoServidor(divisao: CampoDaResposta<JSONLivre>? = nil) -> [DiaSoftex] {
        let gastos = api.gastos
        return api.dias.map { d in
            DiaSoftex(from: DiaSoftexResponse(
                id: d.id, clientId: d.clientId, data: d.data, dataLocal: d.dataLocal, saldo: d.saldo,
                gastos: gastos.filter { $0.diaId == d.id }.map { g in
                    GastosDiaResponse(
                        id: g.id, clientId: g.clientId, dia_id: g.diaId, valor: g.valor, titulo: g.titulo,
                        categoria: g.categoria, comprovante_url: g.comprovanteUrl,
                        openFinanceStatus: nil, openFinanceMatch: nil,
                        moeda_original: g.moedaOriginal, valor_original: g.valorOriginal,
                        cotacao: g.cotacao, divisao: divisao ?? api.campoDivisao(de: g)
                    )
                }
            ))
        }
    }

    /// O ciclo do servidor falso, no formato do `GET /ciclos/resumo`.
    /// `participantes` troca o grupo da resposta; `nil` usa o que o servidor
    /// falso responderia.
    func cicloDoServidor(participantes: CampoDaResposta<JSONLivre>? = nil) throws -> CicloSoftex {
        let c = try #require(api.ciclos.first)
        return CicloSoftex(from: CicloResponse(
            id: c.id, clientId: c.clientId, valor_total: c.valorTotal, gasto_total: 55,
            periodo: c.periodo, diaria: c.diaria, titulo: c.titulo, dias: nil,
            moeda: c.moeda, participantes: participantes ?? api.campoParticipantes(de: c)
        ))
    }

    /// Lê os dias e a lista de viagens do servidor e salva.
    func lerDoServidor(_ local: Local, divisao: CampoDaResposta<JSONLivre>? = nil,
                       participantes: CampoDaResposta<JSONLivre>? = nil) async throws {
        try await refreshDias(local, servidor: diasDoServidor(divisao: divisao))
        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor(participantes: participantes))
        try local.ctx.save()
    }

    func refreshDias(_ local: Local, servidor: [DiaSoftex]) async throws {
        let cicloId = try #require(local.ciclo.backendId)
        await viewModel(local).carregarDiasDoServidor(cicloId: cicloId) { _, _ in servidor }
    }

    /// Item que mudou durante o envio: `.pending`, sem tentativa nem backoff.
    func esperarPendenteSemBackoff(_ item: any Syncavel) {
        #expect(item.syncStatus == .pending)
        #expect(item.tentativas == 0)
        #expect(item.proximaTentativaEm == nil)
        #expect(item.syncError == nil)
    }

    /// JSON do pedido como dicionário (`null` vira `NSNull`).
    func corpo<T: Encodable>(_ valor: T) throws -> [String: Any] {
        let dados = try JSONEncoder().encode(valor)
        return try #require(try JSONSerialization.jsonObject(with: dados) as? [String: Any])
    }

    // MARK: Sobe e volta igual

    @Test func viagemEGastoDivididosSobemEVoltamIguais() async throws {
        try criarViagemDividida()

        #expect(await sync() == 0)

        // O POST da viagem levou o grupo, e o do gasto, a divisão.
        #expect(grupoLido(api.ciclos.first?.participantes) == Self.grupo)
        guard case .criar(let pedido)? = api.pedidosGasto.first else {
            Issue.record("o gasto não subiu por POST")
            return
        }
        #expect(lida(pedido.divisao) == porValores)
        #expect(lida(api.gastos.first?.divisao) == porValores)

        // A leitura do servidor devolve o mesmo, e nada muda no aparelho.
        var local = try lerLocal()
        try await refreshDias(local, servidor: diasDoServidor())
        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor())
        try local.ctx.save()

        local = try lerLocal()
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.gasto.divisao == porValores)
        #expect(local.ciclo.syncStatus == .synced)
        #expect(local.ciclo.participantes == Self.grupo)
    }

    @Test func gastoSemDivisaoMandaNuloEViagemSemGrupoNaoMandaAChave() throws {
        let criar = try corpo(GastoCreateRequest(
            client_id: "c1", titulo: "Café", valor: 8, categoria: .ALIMENTACAO, dia_id: 3
        ))
        #expect(criar.keys.contains("divisao"))
        #expect(criar["divisao"] is NSNull)

        let editar = try corpo(GastoUpdateRequest(
            titulo: "Café", valor: 8, categoria: .ALIMENTACAO, dia_id: 3
        ))
        #expect(editar.keys.contains("divisao"))
        #expect(editar["divisao"] is NSNull)

        // Viagem sem grupo: sem a chave, o servidor mantém a lista que tem.
        let viagem = try corpo(CicloUpdateRequest(
            titulo: "Praia", valor_total: 300, diaria: 100, periodo: "01/09 - 03/09"
        ))
        #expect(!viagem.keys.contains("participantes"))
        let nova = try corpo(CicloCreateRequest(
            client_id: "v1", titulo: "Praia", valor_total: 300, diaria: 100, periodo: "01/09 - 03/09"
        ))
        #expect(!nova.keys.contains("participantes"))
    }

    /// No modo `igual` a chave `partes` não vai (o servidor recusaria).
    @Test func divisaoIgualVaiSemPartesNoCorpo() throws {
        let pedido = GastoCreateRequest(
            client_id: "c1", titulo: "Jantar", valor: 90, categoria: .ALIMENTACAO, dia_id: 3,
            divisao: json(Self.igual)
        )
        let divisao = try #require(try corpo(pedido)["divisao"] as? [String: Any])
        #expect(divisao["pago_por"] as? String == "eu")
        #expect(divisao["modo"] as? String == "igual")
        #expect(divisao["entre"] as? [String] == ["eu", "ana", "beto"])
        #expect(!divisao.keys.contains("partes"))
    }

    // MARK: Edição

    /// A tela de edição de hoje não conhece divisão: sem o parâmetro, o gasto
    /// continua dividido e o `PUT` reenvia a divisão em vez de `null`.
    @Test func editarSemInformarDivisaoMantemNoPut() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        api.limparChamadas()

        let local = try lerLocal()
        try await viewModel(local).editGasto(gastoId: local.gasto.id, novoDia: local.dia,
                                             titulo: "Almoço na praia", value: 55, categoria: .ALIMENTACAO)
        #expect(local.gasto.divisao == porValores)

        #expect(await sync() == 0)

        guard case .editar(_, let pedido)? = api.pedidosGasto.last else {
            Issue.record("a edição não subiu por PUT")
            return
        }
        #expect(pedido.titulo == "Almoço na praia")
        #expect(lida(pedido.divisao) == porValores)
        #expect(lida(api.gastos.first?.divisao) == porValores)
        #expect(try lerLocal().gasto.syncStatus == .synced)
    }

    @Test func removerADivisaoMandaNulo() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        api.limparChamadas()

        let local = try lerLocal()
        try await viewModel(local).editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço",
                                             value: 55, categoria: .ALIMENTACAO, divisao: .remover)
        #expect(local.gasto.divisaoJSON == nil)

        #expect(await sync() == 0)

        guard case .editar(_, let pedido)? = api.pedidosGasto.last else {
            Issue.record("a edição não subiu por PUT")
            return
        }
        #expect(pedido.divisao == nil)
        let enviado = try corpo(pedido)
        #expect(enviado.keys.contains("divisao"))
        #expect(enviado["divisao"] is NSNull)
        #expect(api.gastos.first?.divisao == nil)
        #expect(try lerLocal().gasto.syncStatus == .synced)
    }

    @Test func definirOutraDivisaoSobeANova() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)

        let local = try lerLocal()
        try await viewModel(local).editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço",
                                             value: 55, categoria: .ALIMENTACAO, divisao: .definir(Self.igual))

        #expect(await sync() == 0)
        #expect(lida(api.gastos.first?.divisao) == Self.igual)
    }

    /// Regra 4 do plano: mudar o valor de um gasto dividido por valores (pela
    /// tela de hoje, `.manter`) não é recusado — o gasto vira "divisão a
    /// refazer". O `PUT` sobe o valor novo **sem** a chave `divisao` (com
    /// ela, o servidor recusaria com 422 e o gasto ficaria falhando), e o
    /// servidor mantém as partes antigas, também a refazer lá.
    @Test func mudarOValorDeGastoDivididoPorValoresDeixaADivisaoARefazer() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        api.limparChamadas()

        let local = try lerLocal()
        let vm = viewModel(local)
        try await vm.editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço",
                               value: 60, categoria: .ALIMENTACAO)
        #expect(local.gasto.valor == 60)
        #expect(local.gasto.divisao == porValores)
        #expect(local.gasto.divisaoARefazer)

        #expect(await sync() == 0)

        guard case .editar(_, let pedido)? = api.pedidosGasto.last else {
            Issue.record("a edição não subiu por PUT")
            return
        }
        #expect(pedido.omitirDivisao)
        let corpoDoPut = try corpo(pedido)
        #expect(!corpoDoPut.keys.contains("divisao"))
        #expect(api.gastos.first?.valor == 60)
        #expect(lida(api.gastos.first?.divisao) == porValores)
        let enviado = try lerLocal().gasto
        #expect(enviado.syncStatus == .synced)
        #expect(enviado.divisao == porValores)

        // O acerto mostra a pendência em vez de uma conta que não fecha.
        let acerto = AcertoDaViagem.montar(
            participantes: Self.grupo,
            gastos: [.init(id: enviado.id, titulo: enviado.titulo, valor: enviado.valor, divisao: enviado.divisao)]
        )
        #expect(acerto.aRefazer.map(\.id) == [enviado.id])

        // Refazer a divisão com partes que não somam é recusado sem gravar.
        let errada = DivisaoDoGasto(pagoPor: "ana", modo: .valores, entre: ["eu", "ana"],
                                    partes: ["eu": 30, "ana": 20])
        await #expect(throws: ErroDivisaoNaoFecha.self) {
            try await vm.editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço",
                                   value: 60, categoria: .ALIMENTACAO, divisao: .definir(errada))
        }
        #expect(local.gasto.divisao == porValores)

        // Refeita certa, ela volta a subir.
        let certa = DivisaoDoGasto(pagoPor: "ana", modo: .valores, entre: ["eu", "ana"],
                                   partes: ["eu": 30, "ana": 30])
        try await vm.editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço",
                               value: 60, categoria: .ALIMENTACAO, divisao: .definir(certa))
        #expect(!local.gasto.divisaoARefazer)
        #expect(await sync() == 0)
        guard case .editar(_, let refeito)? = api.pedidosGasto.last else {
            Issue.record("a divisão refeita não subiu por PUT")
            return
        }
        #expect(!refeito.omitirDivisao)
        #expect(lida(api.gastos.first?.divisao) == certa)
    }

    /// No modo `igual` a conta é refeita a cada leitura: mudar o valor não
    /// quebra nada.
    @Test func mudarOValorDeGastoDivididoIgualmentePassa() async throws {
        try criarViagemDividida(divisao: Self.igual)
        #expect(await sync() == 0)

        let local = try lerLocal()
        try await viewModel(local).editGasto(gastoId: local.gasto.id, novoDia: local.dia, titulo: "Almoço",
                                             value: 70, categoria: .ALIMENTACAO)
        #expect(await sync() == 0)
        #expect(api.gastos.first?.valor == 70)
        #expect(lida(api.gastos.first?.divisao) == Self.igual)
    }

    @Test func criarGastoRecebeADivisaoPorParametro() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        let local = try lerLocal()
        let vm = viewModel(local)

        try await vm.createNewGasto(title: "Jantar", value: 90, dia: local.dia, categoria: .ALIMENTACAO,
                                    divisao: Self.igual)
        try await vm.createNewGasto(title: "Café", value: 8, dia: local.dia, categoria: .ALIMENTACAO)
        await #expect(throws: ErroDivisaoNaoFecha.self) {
            try await vm.createNewGasto(title: "Táxi", value: 40, dia: local.dia, categoria: .TRANSPORTE,
                                        divisao: porValores)
        }

        let gastos = try local.ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(gastos.first(where: { $0.titulo == "Jantar" })?.divisao == Self.igual)
        #expect(gastos.first(where: { $0.titulo == "Café" })?.divisaoJSON == nil)
        #expect(!gastos.contains(where: { $0.titulo == "Táxi" }))

        #expect(await sync() == 0)
        let remotos = api.gastos
        #expect(lida(remotos.first(where: { $0.titulo == "Jantar" })?.divisao) == Self.igual)
        #expect(remotos.first(where: { $0.titulo == "Café" })?.divisao == nil)
    }

    // MARK: Mudança durante o envio

    @Test func trocarADivisaoDuranteOEnvioDeixaPendente() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)

        // Edição que sobe por PUT; só a divisão muda no meio dele.
        var local = try lerLocal()
        local.gasto.titulo = "Almoço na praia"
        local.gasto.syncStatus = .pending
        try local.ctx.save()

        let put1 = api.segurar(.putGasto)
        let tarefa = iniciarSync()
        await put1.aguardarChegada()

        local = try lerLocal()
        MudancaNaDivisao.definir(Self.igual).aplicar(em: local.gasto)
        local.gasto.syncStatus = .pending
        try local.ctx.save()

        let put2 = api.segurar(.putGasto)
        await put1.liberar()
        try #require(await put2.chegouAntes(doFimDe: tarefa), "a divisão trocada durante o PUT não foi enviada")

        let meio = try lerLocal().gasto
        esperarPendenteSemBackoff(meio)
        #expect(meio.divisao == Self.igual)
        #expect(lida(api.gastos.first?.divisao) == porValores)

        await put2.liberar()
        #expect(await tarefa.value == 0)
        #expect(lida(api.gastos.first?.divisao) == Self.igual)
        #expect(try lerLocal().gasto.syncStatus == .synced)
    }

    @Test func trocarOGrupoDuranteOEnvioDeixaPendente() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)

        var local = try lerLocal()
        local.ciclo.titulo = "Praia e serra"
        local.ciclo.syncStatus = .pending
        try local.ctx.save()

        let put1 = api.segurar(.putCiclo)
        let tarefa = iniciarSync()
        await put1.aguardarChegada()

        let novoGrupo = Self.grupo + [Participante(id: "caio", nome: "Caio")]
        local = try lerLocal()
        local.ciclo.definirParticipantes(novoGrupo)
        local.ciclo.syncStatus = .pending
        try local.ctx.save()

        let put2 = api.segurar(.putCiclo)
        await put1.liberar()
        try #require(await put2.chegouAntes(doFimDe: tarefa), "o grupo trocado durante o PUT não foi enviado")

        let meio = try lerLocal().ciclo
        esperarPendenteSemBackoff(meio)
        #expect(meio.participantes == novoGrupo)

        await put2.liberar()
        #expect(await tarefa.value == 0)
        #expect(grupoLido(api.ciclos.first?.participantes) == novoGrupo)
        #expect(try lerLocal().ciclo.syncStatus == .synced)
    }

    // MARK: Leitura do servidor

    @Test func leituraDoServidorNaoTrocaADivisaoComAlteracaoLocal() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        let servidor = diasDoServidor()          // ainda por valores
        let cicloServidor = try cicloDoServidor()  // ainda Ana e Beto

        var local = try lerLocal()
        MudancaNaDivisao.remover.aplicar(em: local.gasto)
        local.gasto.syncStatus = .pending
        local.ciclo.definirParticipantes([Participante(id: "ana", nome: "Ana")])
        local.ciclo.syncStatus = .pending
        try local.ctx.save()

        try await refreshDias(local, servidor: servidor)
        try viewModel(local).salvarOuAtualizarCicloLocal(cicloServidor)
        try local.ctx.save()

        local = try lerLocal()
        #expect(local.gasto.divisaoJSON == nil)
        #expect(local.gasto.syncStatus == .pending)
        #expect(local.ciclo.participantes == [Participante(id: "ana", nome: "Ana")])
        #expect(local.ciclo.syncStatus == .pending)
    }

    /// Sem alteração local, a divisão e o grupo do servidor (editados em outro
    /// aparelho) entram.
    @Test func leituraDoServidorTrocaADivisaoSemAlteracaoLocal() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        var local = try lerLocal()

        let novoGrupo = Self.grupo + [Participante(id: "caio", nome: "Caio")]
        try await refreshDias(local, servidor: diasDoServidor(divisao: valor(Self.igual)))
        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor(participantes: valor(novoGrupo)))
        try local.ctx.save()

        local = try lerLocal()
        #expect(local.gasto.divisao == Self.igual)
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.ciclo.participantes == novoGrupo)

        // E o servidor tirando a divisão também entra.
        try await refreshDias(local, servidor: diasDoServidor(divisao: .nulo))
        try local.ctx.save()
        #expect(try lerLocal().gasto.divisaoJSON == nil)
    }

    // MARK: Resposta sem a chave (servidor que não conhece a divisão)

    /// O caso que motivou o `CampoDaResposta`: o servidor sem a divisão (o de
    /// hoje, ou um deploy voltado para trás) recebe a divisão e o grupo,
    /// ignora, e responde sem as chaves. Nem a resposta do envio nem a
    /// leitura seguinte apagam o que está no iPhone.
    @Test func servidorSemDivisaoNaoApagaADivisaoNemOGrupo() async throws {
        api.responderSemDivisaoNemGrupo()
        try criarViagemDividida()
        #expect(await sync() == 0)
        #expect(api.ciclos.first?.participantes == nil)
        #expect(api.gastos.first?.divisao == nil)

        var local = try lerLocal()
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.gasto.divisao == porValores)
        #expect(local.ciclo.participantes == Self.grupo)

        // Leitura da lista e dos dias, sem as chaves.
        try await lerDoServidor(local)
        local = try lerLocal()
        #expect(local.gasto.syncStatus == .synced)
        #expect(local.gasto.divisao == porValores)
        #expect(local.ciclo.syncStatus == .synced)
        #expect(local.ciclo.participantes == Self.grupo)

        // Resposta do `PUT` da viagem, sem a chave.
        local.ciclo.titulo = "Praia e serra"
        local.ciclo.syncStatus = .pending
        try local.ctx.save()
        #expect(await sync() == 0)
        let editada = try lerLocal().ciclo
        #expect(editada.syncStatus == .synced)
        #expect(editada.titulo == "Praia e serra")
        #expect(editada.participantes == Self.grupo)
    }

    /// Gasto `.synced` com divisão lido dos dias: sem a chave mantém, `null`
    /// apaga, valor troca.
    @Test func leituraDosDiasSeparaChaveAusenteDeNulo() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        var local = try lerLocal()

        try await refreshDias(local, servidor: diasDoServidor(divisao: .ausente))
        try local.ctx.save()
        local = try lerLocal()
        #expect(local.gasto.divisao == porValores)
        #expect(local.gasto.syncStatus == .synced)

        try await refreshDias(local, servidor: diasDoServidor(divisao: valor(Self.igual)))
        try local.ctx.save()
        local = try lerLocal()
        #expect(local.gasto.divisao == Self.igual)

        try await refreshDias(local, servidor: diasDoServidor(divisao: .nulo))
        try local.ctx.save()
        local = try lerLocal()
        #expect(local.gasto.divisaoJSON == nil)
        #expect(local.gasto.syncStatus == .synced)
    }

    /// Grupo da viagem `.synced` lido da lista: sem a chave mantém, `null`
    /// apaga, valor troca.
    @Test func leituraDaListaSeparaChaveAusenteDeNulo() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        var local = try lerLocal()
        let novoGrupo = [Participante(id: "caio", nome: "Caio")]

        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor(participantes: .ausente))
        try local.ctx.save()
        local = try lerLocal()
        #expect(local.ciclo.participantes == Self.grupo)
        #expect(local.ciclo.syncStatus == .synced)

        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor(participantes: valor(novoGrupo)))
        try local.ctx.save()
        local = try lerLocal()
        #expect(local.ciclo.participantes == novoGrupo)

        try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor(participantes: .nulo))
        try local.ctx.save()
        local = try lerLocal()
        #expect(local.ciclo.participantesJSON == nil)
        #expect(local.ciclo.syncStatus == .synced)
    }

    /// Resposta do `PUT` da viagem: sem a chave mantém, `null` apaga, valor
    /// troca.
    @Test func respostaDoPutDaViagemSeparaChaveAusenteDeNulo() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        let novoGrupo = [Participante(id: "caio", nome: "Caio")]

        func editarEEnviar(_ titulo: String, resposta: CampoDaResposta<JSONLivre>) async throws -> CicloSoftex {
            let local = try lerLocal()
            local.ciclo.titulo = titulo
            local.ciclo.syncStatus = .pending
            try local.ctx.save()
            api.forcarParticipantesNaResposta(resposta)
            #expect(await sync() == 0)
            let ciclo = try lerLocal().ciclo
            #expect(ciclo.syncStatus == .synced)
            #expect(ciclo.titulo == titulo)
            return ciclo
        }

        let semAChave = try await editarEEnviar("Praia 2", resposta: .ausente)
        #expect(semAChave.participantes == Self.grupo)
        let comOutro = try await editarEEnviar("Praia 3", resposta: valor(novoGrupo))
        #expect(comOutro.participantes == novoGrupo)
        let comNulo = try await editarEEnviar("Praia 4", resposta: .nulo)
        #expect(comNulo.participantesJSON == nil)
    }

    /// Com alteração local, nenhum dos três estados mexe na divisão nem no
    /// grupo do aparelho.
    @Test func comAlteracaoLocalNenhumEstadoDaRespostaMuda() async throws {
        try criarViagemDividida()
        #expect(await sync() == 0)
        let grupoLocal = [Participante(id: "ana", nome: "Ana")]

        var local = try lerLocal()
        MudancaNaDivisao.definir(Self.igual).aplicar(em: local.gasto)
        local.gasto.syncStatus = .pending
        local.ciclo.definirParticipantes(grupoLocal)
        local.ciclo.syncStatus = .pending
        try local.ctx.save()

        // (divisão, grupo) da resposta: sem a chave, `null` e outro valor.
        let respostas: [(CampoDaResposta<JSONLivre>, CampoDaResposta<JSONLivre>)] = [
            (.ausente, .ausente),
            (.nulo, .nulo),
            (valor(porValores), valor([Participante(id: "caio", nome: "Caio")])),
        ]
        for (divisao, participantes) in respostas {
            try await refreshDias(local, servidor: diasDoServidor(divisao: divisao))
            try viewModel(local).salvarOuAtualizarCicloLocal(try cicloDoServidor(participantes: participantes))
            try local.ctx.save()

            local = try lerLocal()
            #expect(local.gasto.divisao == Self.igual)
            #expect(local.gasto.syncStatus == .pending)
            #expect(local.ciclo.participantes == grupoLocal)
            #expect(local.ciclo.syncStatus == .pending)
        }
    }

    /// Viagem sem grupo e gasto sem divisão: resposta sem as chaves os deixa
    /// como estão (sem grupo, sem divisão) — o "manter" não inventa nada.
    @Test func respostaSemAsChavesDeViagemSemGrupoSegueSemGrupo() async throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 8,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Recife", dias: []
        )
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 100)
        ctx.insert(dia)
        dia.ciclo = ciclo
        ctx.insert(GastosDia(valor: 8, titulo: "Café", categoria: .ALIMENTACAO, dia: dia))
        try ctx.save()
        api.responderSemDivisaoNemGrupo()
        #expect(await sync() == 0)

        var local = try lerLocal()
        try await lerDoServidor(local)
        local = try lerLocal()
        #expect(local.ciclo.participantesJSON == nil)
        #expect(local.ciclo.syncStatus == .synced)
        #expect(local.gasto.divisaoJSON == nil)
        #expect(local.gasto.syncStatus == .synced)

        // E o `PUT` da viagem sem a chave também.
        local.ciclo.titulo = "Recife e Olinda"
        local.ciclo.syncStatus = .pending
        try local.ctx.save()
        #expect(await sync() == 0)
        #expect(try lerLocal().ciclo.participantesJSON == nil)
    }

    // MARK: Forma que esta versão não entende

    /// Uma divisão com campo que esta versão não conhece (vinda de um
    /// aparelho mais novo) é guardada e reenviada como veio — nada se perde
    /// no `PUT` de uma edição feita aqui.
    @Test func divisaoComCampoDesconhecidoVoltaIgualNoPut() async throws {
        let respostaJSON = Data("""
        {"id": 1, "client_id": "c1", "dia_id": 3, "valor": 55, "titulo": "Almoço",
         "categoria": "ALIMENTACAO",
         "divisao": {"pago_por": "ana", "modo": "igual", "entre": ["eu", "ana"],
                     "nota": "rodízio", "pesos": {"eu": 2, "ana": 1}, "fechado": true}}
        """.utf8)
        let resposta = try JSONDecoder().decode(GastosDiaResponse.self, from: respostaJSON)
        let modelo = GastosDia(from: resposta)
        let guardado = try #require(modelo.divisaoJSON)
        // O tipo de hoje lê o que entende; o texto guarda o resto.
        #expect(modelo.divisao == DivisaoDoGasto(pagoPor: "ana", modo: .igual, entre: ["eu", "ana"]))

        let pedido = GastoUpdateRequest(titulo: "Almoço", valor: 55, categoria: .ALIMENTACAO, dia_id: 3,
                                        divisao: modelo.divisaoParaEnvio)
        let divisao = try #require(try corpo(pedido)["divisao"] as? [String: Any])
        #expect(divisao["nota"] as? String == "rodízio")
        #expect(divisao["fechado"] as? Bool == true)
        #expect((divisao["pesos"] as? [String: Any])?["eu"] as? Int == 2)
        let relido = try #require(JSONLivre(textoJSON: guardado))
        #expect(resposta.divisao == .valor(relido))
    }

    /// A leitura separa chave ausente de `null`, e nenhum dos dois derruba a
    /// leitura.
    @Test func respostaSemOsCamposNaoQuebra() throws {
        let gastoJSON = Data("""
        {"id": 1, "client_id": "c1", "dia_id": 3, "valor": 25.5, "titulo": "Almoço",
         "categoria": "ALIMENTACAO", "comprovante_url": null}
        """.utf8)
        let gasto = try JSONDecoder().decode(GastosDiaResponse.self, from: gastoJSON)
        #expect(gasto.divisao == .ausente)
        let semAChave = GastosDia(from: gasto)
        #expect(semAChave.divisaoJSON == nil)
        #expect(semAChave.divisaoAusenteNaResposta)

        let nulo = Data("""
        {"id": 1, "valor": 25.5, "titulo": "Almoço", "categoria": "ALIMENTACAO", "divisao": null}
        """.utf8)
        let gastoNulo = try JSONDecoder().decode(GastosDiaResponse.self, from: nulo)
        #expect(gastoNulo.divisao == .nulo)
        #expect(!GastosDia(from: gastoNulo).divisaoAusenteNaResposta)

        let cicloJSON = Data("""
        {"id": 7, "client_id": "v1", "valor_total": 300, "gasto_total": 0,
         "periodo": "01/09 - 03/09", "diaria": 100, "titulo": "Recife", "participantes": null}
        """.utf8)
        let ciclo = try JSONDecoder().decode(CicloResponse.self, from: cicloJSON)
        #expect(ciclo.participantes == .nulo)
        #expect(CicloSoftex(from: ciclo).participantesJSON == nil)
        #expect(!CicloSoftex(from: ciclo).participantesAusentesNaResposta)

        let cicloSemAChave = Data("""
        {"id": 7, "client_id": "v1", "valor_total": 300, "gasto_total": 0,
         "periodo": "01/09 - 03/09", "diaria": 100, "titulo": "Recife", "moeda": "EUR"}
        """.utf8)
        let lido = try JSONDecoder().decode(CicloResponse.self, from: cicloSemAChave)
        #expect(lido.participantes == .ausente)
        #expect(lido.moeda == "EUR")
        #expect(CicloSoftex(from: lido).participantesAusentesNaResposta)

        let cicloComGrupo = Data("""
        {"id": 7, "valor_total": 300, "gasto_total": 0, "periodo": "01/09 - 03/09",
         "diaria": 100, "titulo": "Recife", "participantes": [{"id": "ana", "nome": "Ana"}]}
        """.utf8)
        let comGrupo = CicloSoftex(from: try JSONDecoder().decode(CicloResponse.self, from: cicloComGrupo))
        #expect(comGrupo.participantes == [Participante(id: "ana", nome: "Ana")])
        #expect(!comGrupo.participantesAusentesNaResposta)
    }

    /// Escrever a resposta de volta (`Encodable`) respeita os três estados:
    /// sem a chave, `null` e valor.
    @Test func respostaEscritaMantemOsTresEstados() throws {
        func viagem(_ participantes: CampoDaResposta<JSONLivre>) throws -> [String: Any] {
            try corpo(CicloResponse(
                id: 7, clientId: "v1", valor_total: 300, gasto_total: 0, periodo: "01/09 - 03/09",
                diaria: 100, titulo: "Recife", dias: nil, moeda: "BRL", participantes: participantes
            ))
        }
        let semAChave = try viagem(.ausente)
        let nula = try viagem(.nulo)
        let comGrupo = try viagem(valor(Self.grupo))
        #expect(!semAChave.keys.contains("participantes"))
        #expect(nula["participantes"] is NSNull)
        #expect((comGrupo["participantes"] as? [Any])?.count == 2)

        let gasto = try JSONDecoder().decode(GastosDiaResponse.self, from: try JSONEncoder().encode(
            GastosDiaResponse(id: 1, clientId: "c1", dia_id: 3, valor: 8, titulo: "Café", categoria: .ALIMENTACAO,
                              comprovante_url: nil, openFinanceStatus: nil, openFinanceMatch: nil,
                              divisao: .nulo)
        ))
        #expect(gasto.divisao == .nulo)
    }
}

}  // extension UsuarioGlobalTests
