import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Central de notificações em memória. Como a do sistema, um pedido com o
/// mesmo `id` substitui o anterior. `outros` são pedidos que não são do
/// lembrete (avisos de diária `80-`/`passou-`).
final class CentralDeLembretesFalsa: CentralDeLembretes {
    var lembretes: [String: PedidoDeLembrete] = [:]
    var outros: Set<String> = []
    /// Notificações já entregues, de qualquer tipo.
    var entregues: Set<String> = []
    var estado: PermissaoDeLembrete
    /// Resposta da pessoa ao pedido do sistema.
    var permitirAoPedir = true
    private(set) var pedidosDePermissao = 0
    private(set) var remocoes = 0
    private(set) var limpezasDeEntregues = 0
    private(set) var adicoes: [String: Int] = [:]

    init(permissao: PermissaoDeLembrete = .permitida) {
        estado = permissao
    }

    /// Todos os pendentes, de qualquer tipo.
    var todos: Set<String> { Set(lembretes.keys).union(outros) }

    func idsPendentes() async -> [String] { Array(todos) }

    func adicionar(_ pedido: PedidoDeLembrete) async throws {
        lembretes[pedido.id] = pedido
        adicoes[pedido.id, default: 0] += 1
    }

    func remover(ids: [String]) async {
        guard !ids.isEmpty else { return }
        remocoes += 1
        for id in ids {
            lembretes[id] = nil
            outros.remove(id)
        }
    }

    func removerEntregues() {
        limpezasDeEntregues += 1
        entregues.removeAll()
    }

    func permissao() async -> PermissaoDeLembrete { estado }

    func pedirPermissao() async -> Bool {
        pedidosDePermissao += 1
        estado = permitirAoPedir ? .permitida : .negada
        return permitirAoPedir
    }
}

/// Guarda as tarefas de replanejamento disparadas pelas costuras, para o
/// teste esperar todas antes de olhar a central.
final class TarefasDeLembrete {
    private(set) var tarefas: [Task<Void, Never>] = []

    func guardar(_ tarefa: Task<Void, Never>?) {
        if let tarefa { tarefas.append(tarefa) }
    }

    func aguardar() async {
        for tarefa in tarefas { await tarefa.value }
    }
}

/// Agendamento dos lembretes de fim do dia (`LembreteFimDoDiaApp`) com a
/// central falsa. `.serialized`: os testes do ViewModel trocam o
/// `AuthService.shared.currentUser` (de onde o ViewModel lê o `userId`).
@MainActor
@Suite(.serialized)
struct LembreteFimDoDiaAgendaTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext
    let defaults: UserDefaults
    let userId = "u-lembrete"

    private enum ErroLeitura: Error { case falhou }

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        defaults = UserDefaults(suiteName: "lembrete-\(UUID().uuidString)")!
    }

    // MARK: Apoio (calendário fixo)

    func d(_ dia: Int, hora: Int = 10, minuto: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 7, day: dia, hour: hora, minute: minuto))!
    }

    @discardableResult
    func viagem(de ini: Int, ate fim: Int, titulo: String = "Cuiabá, MT") -> CicloSoftex {
        let c = CicloSoftex(userId: userId, valor_total: 1000, gasto_total: 0,
                            periodo: "", diaria: 200, titulo: titulo, dias: [])
        ctx.insert(c)
        for n in ini...fim {
            let dia = DiaSoftex(data: d(n, hora: 0), fuso: cal.timeZone, saldo: 200)
            ctx.insert(dia)
            dia.ciclo = c
        }
        try? ctx.save()
        return c
    }

    func id(_ ciclo: CicloSoftex, _ dia: Int) -> String {
        String(format: "lembrete-%@-2026-07-%02d", ciclo.id.uuidString, dia)
    }

    func lembretes(_ central: CentralDeLembretesFalsa) -> Set<String> {
        Set(central.lembretes.keys)
    }

    /// `replanejar` com tudo injetado; espera a central terminar.
    func replanejar(_ ciclos: [CicloSoftex], central: CentralDeLembretesFalsa,
                    agora: Date? = nil, userId: String? = nil, semEspaco: Bool = false,
                    bloqueado: Bool = false, calendario: Calendar? = nil) async {
        await LembreteFimDoDiaApp.replanejar(
            ciclos: ciclos, userId: userId ?? self.userId, agora: agora ?? d(21),
            central: central, defaults: defaults, semEspaco: semEspaco,
            bloqueado: bloqueado, calendario: calendario ?? cal
        )?.value
    }

    // MARK: Replanejar

    /// Repetir não duplica: os mesmos quatro pendentes, com os mesmos dados.
    @Test func replanejarDuasVezesDeixaOsMesmosPendentes() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()

        await replanejar([c], central: central)
        let primeira = central.lembretes
        await replanejar([c], central: central)

        #expect(primeira.count == 4)
        #expect(central.lembretes == primeira)
        #expect(lembretes(central) == [id(c, 21), id(c, 22), id(c, 23), id(c, 24)])
        let pedido = central.lembretes[id(c, 22)]
        #expect(pedido?.titulo == "Você não lançou nada hoje em Cuiabá")
        #expect(pedido?.quando.day == 22 && pedido?.quando.hour == 20)
    }

    @Test func pedidoDoDia21TemHora20SemFuso() async throws {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()

        await replanejar([c], central: central)

        let pedido = try #require(central.lembretes[id(c, 21)])
        #expect(pedido.quando.year == 2026)
        #expect(pedido.quando.month == 7)
        #expect(pedido.quando.day == 21)
        #expect(pedido.quando.hour == 20)
        #expect(pedido.quando.minute == 0)
        #expect(pedido.quando.timeZone == nil)
    }

    @Test func trocarParaLisboaAs15ReplanejaHojeAs20SemFuso() async throws {
        var lisboa = Calendar(identifier: .gregorian)
        lisboa.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        let agora = lisboa.date(from: DateComponents(year: 2026, month: 7, day: 21,
                                                     hour: 15, minute: 0))!
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()

        await replanejar([c], central: central, agora: agora)
        await replanejar([c], central: central, agora: agora, calendario: lisboa)

        let pedido = try #require(central.lembretes[id(c, 21)])
        #expect(pedido.quando.year == 2026)
        #expect(pedido.quando.month == 7)
        #expect(pedido.quando.day == 21)
        #expect(pedido.quando.hour == 20)
        #expect(pedido.quando.minute == 0)
        #expect(pedido.quando.timeZone == nil)
        #expect(central.adicoes[id(c, 21)] == 2)
    }

    /// Avisos de diária pendentes (`80-`/`passou-`) nunca saem — nem no
    /// replanejar, nem com a chave desligada, nem no "remover todos".
    @Test func avisosDeDiariaNuncaSaoRemovidos() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        let avisos: Set<String> = ["80-\(c.id.uuidString)-2026-07-21",
                                   "passou-\(c.id.uuidString)-2026-07-21"]
        central.outros = avisos

        await replanejar([c], central: central)
        #expect(central.outros == avisos)

        defaults.set(false, forKey: LembreteFimDoDiaApp.chaveAtivo)
        await replanejar([c], central: central)
        #expect(central.outros == avisos)

        await LembreteFimDoDiaApp.removerTodos(central: central).value
        #expect(central.outros == avisos)
        #expect(central.lembretes.isEmpty)
    }

    /// Chave desligada: tira todos os `lembrete-` e não pede a permissão.
    @Test func chaveDesligadaZeraENaoPedePermissao() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        await replanejar([c], central: central)
        #expect(central.lembretes.count == 4)

        defaults.set(false, forKey: LembreteFimDoDiaApp.chaveAtivo)
        await replanejar([c], central: central)

        #expect(central.lembretes.isEmpty)
        #expect(central.pedidosDePermissao == 0)
    }

    /// Permissão negada nos Ajustes (ou nunca perguntada): zera e não pede.
    @Test(arguments: [PermissaoDeLembrete.negada, .naoPerguntada])
    func semPermissaoZeraENaoPede(_ permissao: PermissaoDeLembrete) async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        await replanejar([c], central: central)
        #expect(central.lembretes.count == 4)

        central.estado = permissao
        await replanejar([c], central: central)

        #expect(central.lembretes.isEmpty)
        #expect(central.pedidosDePermissao == 0)
    }

    @Test func userIdVazioSoRemove() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        await replanejar([c], central: central)

        await replanejar([c], central: central, userId: "")

        #expect(central.lembretes.isEmpty)
    }

    /// Sem espaço no iPhone (banco só em memória): não mexe em nada — nem
    /// com a lista vazia, nem com a chave desligada.
    @Test func semEspacoNaoRemoveNada() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        await replanejar([c], central: central)
        let antes = central.lembretes

        let tarefa = LembreteFimDoDiaApp.replanejar(
            ciclos: [], userId: userId, agora: d(21), central: central,
            defaults: defaults, semEspaco: true, bloqueado: false, calendario: cal)
        #expect(tarefa == nil)
        defaults.set(false, forKey: LembreteFimDoDiaApp.chaveAtivo)
        #expect(LembreteFimDoDiaApp.replanejar(
            contexto: ctx, userId: userId, agora: d(21), central: central,
            defaults: defaults, semEspaco: true, bloqueado: false, calendario: cal) == nil)

        #expect(central.lembretes == antes)
        #expect(central.remocoes == 0)
    }

    /// Viagem encurtada: os dias que saíram (com `deletadoEm`) perdem o lembrete.
    @Test func encurtarAViagemTiraOsDiasQueSairam() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        await replanejar([c], central: central)

        for dia in c.dias ?? [] where dia.diaCivil.dia >= 23 {
            dia.deletadoEm = d(21)
        }
        await replanejar([c], central: central)

        #expect(lembretes(central) == [id(c, 21), id(c, 22)])
    }

    /// Com "Bloquear o app" ligado, a notificação não mostra a cidade.
    @Test func comBloqueioOTituloNaoTemCidade() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()

        await replanejar([c], central: central, bloqueado: true)

        #expect(central.lembretes.count == 4)
        #expect(central.lembretes.values.allSatisfy {
            $0.titulo == LembreteFimDoDiaApp.tituloBloqueado && !$0.titulo.contains("Cuiabá")
        })
    }

    /// A leitura pelo banco (`replanejar(contexto:)`) acha as mesmas viagens.
    @Test func replanejarPeloBancoLeAsViagensVivas() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()

        await LembreteFimDoDiaApp.replanejar(
            contexto: ctx, userId: userId, agora: d(21), central: central,
            defaults: defaults, semEspaco: false, bloqueado: false, calendario: cal)?.value

        #expect(lembretes(central) == [id(c, 21), id(c, 22), id(c, 23), id(c, 24)])
    }

    /// Erro do banco não é "sem viagem": os lembretes pendentes ficam como
    /// estavam e nenhum trabalho de remoção entra na central.
    @Test func leituraQueLancaMantemOsPendentes() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        await replanejar([c], central: central)
        let antes = central.lembretes

        let tarefa = LembreteFimDoDiaApp.replanejar(
            contexto: ctx, userId: userId, agora: d(21), central: central,
            defaults: defaults, semEspaco: false, bloqueado: false, calendario: cal,
            buscarCiclos: { (_: String, _: ModelContext) throws -> [CicloSoftex] in
                throw ErroLeitura.falhou
            }
        )

        #expect(tarefa == nil)
        #expect(central.lembretes == antes)
        #expect(lembretes(central) == [id(c, 21), id(c, 22), id(c, 23), id(c, 24)])
    }

    // MARK: Apple Pay

    /// Gasto lançado pelo atalho do Apple Pay hoje tira o lembrete de hoje.
    @Test func gastoPeloApplePayTiraOLembreteDeHoje() async throws {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        await replanejar([c], central: central)
        #expect(lembretes(central).contains(id(c, 21)))

        let tarefas = TarefasDeLembrete()
        let pasta = FileManager.default.temporaryDirectory
        let resultado = try RegistroApplePay.registrar(
            valor: "12,34", estabelecimento: "Padaria", userId: userId, em: ctx,
            fila: ComprasAguardandoViagem(arquivo: pasta.appendingPathComponent("fila-\(UUID().uuidString).json")),
            cartoes: CartoesApplePay(arquivo: pasta.appendingPathComponent("cartoes-\(UUID().uuidString).json")),
            agora: d(21), calendario: cal,
            avisar: { _, _ in },
            replanejarLembretes: { ciclos, usuario, agora in
                tarefas.guardar(LembreteFimDoDiaApp.replanejar(
                    ciclos: ciclos, userId: usuario, agora: agora, central: central,
                    defaults: defaults, semEspaco: false, bloqueado: false, calendario: cal))
            }
        )
        await tarefas.aguardar()

        guard case .gravado = resultado else {
            Issue.record("Esperava .gravado, veio \(resultado)")
            return
        }
        #expect(tarefas.tarefas.count == 1)
        #expect(lembretes(central) == [id(c, 22), id(c, 23), id(c, 24)])
    }

    // MARK: Saída da conta

    /// Sair, login ilegível e exclusão de conta zeram os `lembrete-`.
    @Test func logoutZeraOsLembretes() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa()
        central.outros = ["80-\(c.id.uuidString)-2026-07-21"]
        let tarefas = TarefasDeLembrete()
        let auth = AuthService.deTeste()
        auth.apagarLembretes = {
            tarefas.guardar(LembreteFimDoDiaApp.removerTodos(central: central))
        }
        auth.apagarResumoDoWidget = {}
        auth.desligarBloqueio = {}
        auth.encerrarSync = {}
        auth.encerrarTokens = { nil }
        auth.deletarContaNoServidor = {}
        auth.apagarDadosLocais = { _ in }

        await replanejar([c], central: central)
        auth.logout()
        await tarefas.aguardar()
        #expect(central.lembretes.isEmpty)

        await replanejar([c], central: central)
        auth.logoutPorLoginIlegivel()
        await tarefas.aguardar()
        #expect(central.lembretes.isEmpty)

        await replanejar([c], central: central)
        await auth.deleteAccount()
        await tarefas.aguardar()
        #expect(central.lembretes.isEmpty)

        #expect(central.outros == ["80-\(c.id.uuidString)-2026-07-21"])
    }

    // MARK: Permissão (regra 7)

    /// O primeiro gasto numa viagem em andamento pede a permissão uma vez.
    @Test func primeiroGastoEmViagemEmAndamentoPedePermissao() async {
        let c = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa(permissao: .naoPerguntada)

        let pediu = await LembreteFimDoDiaApp.pedirPermissaoDepoisDoGasto(
            ciclo: c, hoje: d(21), central: central, defaults: defaults, calendario: cal)
        let pediuDeNovo = await LembreteFimDoDiaApp.pedirPermissaoDepoisDoGasto(
            ciclo: c, hoje: d(21), central: central, defaults: defaults, calendario: cal)

        #expect(pediu)
        #expect(!pediuDeNovo)
        #expect(central.pedidosDePermissao == 1)
    }

    /// Viagem futura ou encerrada, chave desligada ou permissão já
    /// respondida: o gasto não pede.
    @Test func gastoForaDaRegraNaoPedePermissao() async {
        let futura = viagem(de: 25, ate: 28)
        let encerrada = viagem(de: 10, ate: 12)
        let emAndamento = viagem(de: 20, ate: 24)
        let central = CentralDeLembretesFalsa(permissao: .naoPerguntada)

        func pede(_ ciclo: CicloSoftex) async -> Bool {
            await LembreteFimDoDiaApp.pedirPermissaoDepoisDoGasto(
                ciclo: ciclo, hoje: d(21), central: central, defaults: defaults, calendario: cal)
        }

        let pediuFutura = await pede(futura)
        let pediuEncerrada = await pede(encerrada)
        central.estado = .negada
        let pediuNegada = await pede(emAndamento)
        central.estado = .naoPerguntada
        defaults.set(false, forKey: LembreteFimDoDiaApp.chaveAtivo)
        let pediuDesligada = await pede(emAndamento)

        #expect(!pediuFutura)
        #expect(!pediuEncerrada)
        #expect(!pediuNegada)
        #expect(!pediuDesligada)
        #expect(central.pedidosDePermissao == 0)
    }

    /// Ligar a chave pede só quando a permissão ainda não foi perguntada.
    @Test func ligarAChavePedeSoSeNuncaPerguntou() async {
        let central = CentralDeLembretesFalsa(permissao: .naoPerguntada)
        let primeira = await LembreteFimDoDiaApp.pedirPermissaoAoLigar(central: central)
        let segunda = await LembreteFimDoDiaApp.pedirPermissaoAoLigar(central: central)

        let negada = CentralDeLembretesFalsa(permissao: .negada)
        let comNegada = await LembreteFimDoDiaApp.pedirPermissaoAoLigar(central: negada)

        #expect(primeira)
        #expect(!segunda)
        #expect(!comNegada)
        #expect(central.pedidosDePermissao == 1)
        #expect(negada.pedidosDePermissao == 0)
    }

    // MARK: ViewModel (relógio e calendário do aparelho)

    /// Viagem de ontem até depois de amanhã no `Calendar.current`, já
    /// sincronizada, aberta num ViewModel cujo replanejamento usa a central
    /// falsa e "agora" às 10h de hoje.
    struct CenaViewModel {
        let vm: CiclosViewModel
        let ciclo: CicloSoftex
        let hoje: Date
        let central: CentralDeLembretesFalsa
        let tarefas: TarefasDeLembrete

        func dia(_ deslocamento: Int) -> DiaSoftex {
            let data = Calendar.current.date(byAdding: .day, value: deslocamento, to: hoje)!
            let alvo = DiaCivil(instante: data, fuso: TimeZone.current)
            return ciclo.dias!.first { $0.diaCivil == alvo }!
        }

        func id(_ deslocamento: Int) -> String {
            let data = Calendar.current.date(byAdding: .day, value: deslocamento, to: hoje)!
            var gregoriano = Calendar(identifier: .gregorian)
            gregoriano.timeZone = Calendar.current.timeZone
            let c = gregoriano.dateComponents([.year, .month, .day], from: data)
            return String(format: "lembrete-%@-%04d-%02d-%02d", ciclo.id.uuidString,
                          c.year!, c.month!, c.day!)
        }

        var pendentes: Set<String> { Set(central.lembretes.keys) }
    }

    func cenaViewModel() -> CenaViewModel {
        let atual = Calendar.current
        let hoje = atual.startOfDay(for: .now)
        let agora = atual.date(byAdding: .hour, value: 10, to: hoje)!
        let ciclo = CicloSoftex(userId: userId, valor_total: 1000, gasto_total: 0,
                                periodo: "", diaria: 250, titulo: "Cuiabá, MT", dias: [])
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        for deslocamento in -1...2 {
            let dia = DiaSoftex(data: atual.date(byAdding: .day, value: deslocamento, to: hoje)!,
                                saldo: 250)
            dia.backendId = 50 + deslocamento
            dia.syncStatus = .synced
            ctx.insert(dia)
            dia.ciclo = ciclo
        }
        try? ctx.save()

        let central = CentralDeLembretesFalsa()
        let tarefas = TarefasDeLembrete()
        let defaults = self.defaults
        let vm = CiclosViewModel(estaConectado: { false }, soEmMemoria: { nil },
                                 observarRede: false,
                                 crypto: ComprovanteCrypto(armazem: ArmazemDeChaveFalso()))
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        let usuario = UserModel(id: userId, nome: "Teste", username: "teste", email: "t@t.com")
        vm.lerUsuario = { usuario }
        vm.replanejarLembretes = { ciclos, usuario in
            tarefas.guardar(LembreteFimDoDiaApp.replanejar(
                ciclos: ciclos, userId: usuario, agora: agora, central: central,
                defaults: defaults, semEspaco: false, bloqueado: false))
        }
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return CenaViewModel(vm: vm, ciclo: ciclo, hoje: hoje, central: central, tarefas: tarefas)
    }

    /// Salvar um gasto hoje tira só o lembrete de hoje; apagá-lo traz de volta.
    @Test func gastoDeHojeTiraOLembreteEApagarTrazDeVolta() async throws {
        let cena = cenaViewModel()
        cena.vm.replanejarLembretesAgora()
        await cena.tarefas.aguardar()
        #expect(cena.pendentes == [cena.id(0), cena.id(1), cena.id(2)])

        try await cena.vm.createNewGasto(title: "Almoço", value: 25, dia: cena.dia(0),
                                         categoria: .ALIMENTACAO)
        await cena.tarefas.aguardar()
        #expect(cena.pendentes == [cena.id(1), cena.id(2)])

        let gasto = try #require(cena.dia(0).gastos.first { $0.deletadoEm == nil })
        try await cena.vm.deleteGasto(gastoID: gasto.id)
        await cena.tarefas.aguardar()
        #expect(cena.pendentes == [cena.id(0), cena.id(1), cena.id(2)])
    }

    /// Mudar o gasto de dia pelo `editGasto`: o lembrete do dia de origem
    /// volta e o do dia novo sai.
    @Test func editarGastoParaOutroDiaTrocaOLembrete() async throws {
        let cena = cenaViewModel()
        try await cena.vm.createNewGasto(title: "Almoço", value: 25, dia: cena.dia(0),
                                         categoria: .ALIMENTACAO)
        await cena.tarefas.aguardar()
        #expect(cena.pendentes == [cena.id(1), cena.id(2)])

        let gasto = try #require(cena.dia(0).gastos.first)
        try await cena.vm.editGasto(gastoId: gasto.id, novoDia: cena.dia(1), titulo: "Almoço",
                                    value: 25, categoria: .ALIMENTACAO)
        await cena.tarefas.aguardar()

        #expect(cena.pendentes == [cena.id(0), cena.id(2)])
    }

    /// Encurtar a viagem pelo `editCiclo` tira os dias que saíram.
    @Test func encurtarPeloViewModelTiraOsDiasQueSairam() async throws {
        let cena = cenaViewModel()
        cena.vm.replanejarLembretesAgora()
        await cena.tarefas.aguardar()
        #expect(cena.pendentes.count == 3)

        let edicao = CicloSoftex(valor_total: 500, gasto_total: 0, periodo: "",
                                 diaria: 250, titulo: "Cuiabá, MT", dias: nil)
        try await cena.vm.editCiclo(cicloId: 7, ciclo: edicao, dias: [
            DiaLoteRequest(clientId: nil, dia: cena.dia(-1).diaCivil),
            DiaLoteRequest(clientId: nil, dia: cena.dia(0).diaCivil),
        ])
        await cena.tarefas.aguardar()

        #expect(cena.pendentes == [cena.id(0)])
    }
}
