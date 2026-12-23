import Testing
import Foundation
import SwiftData
import UserNotifications
@testable import SoftSpend

private enum ErroDeCentralSimulado: Error {
    case pedirPermissao
    case mostrar
}

private struct PedidoDeAviso: Equatable {
    let id: String
    let titulo: String
    let corpo: String
}

/// Central de avisos em memória. `tentativasDeMostrar` registra a chamada
/// mesmo quando ela lança; `mostrados` só os avisos entregues com sucesso.
private final class CentralDeAvisosFalsa: CentralDeAvisos {
    var estado: UNAuthorizationStatus
    var permitirAoPedir = true
    var erroAoPedir: (any Error)?
    var erroAoMostrar: (any Error)?
    private(set) var pedidosDePermissao = 0
    private(set) var tentativasDeMostrar: [PedidoDeAviso] = []
    private(set) var mostrados: [PedidoDeAviso] = []
    private var portaoPermissao: Portao?
    private var portaoMostrar: Portao?

    init(estado: UNAuthorizationStatus) {
        self.estado = estado
    }

    func segurarPermissao(com portao: Portao) {
        portaoPermissao = portao
    }

    func segurarMostrar(com portao: Portao) {
        portaoMostrar = portao
    }

    func status() async -> UNAuthorizationStatus { estado }

    func pedirPermissao() async throws -> Bool {
        pedidosDePermissao += 1
        if let portaoPermissao { await portaoPermissao.esperar() }
        if let erroAoPedir { throw erroAoPedir }
        estado = permitirAoPedir ? .authorized : .denied
        return permitirAoPedir
    }

    func mostrarAgora(id: String, titulo: String, corpo: String) async throws {
        let pedido = PedidoDeAviso(id: id, titulo: titulo, corpo: corpo)
        tentativasDeMostrar.append(pedido)
        if let portaoMostrar { await portaoMostrar.esperar() }
        if let erroAoMostrar { throw erroAoMostrar }
        mostrados.append(pedido)
    }
}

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

/// Ponta a ponta do disparo do aviso de diária: viagem/gasto de verdade no
/// SwiftData em memória, `verificar`, central falsa e `UserDefaults` próprio.
/// `.serialized`: a trava `chavesEmAgendamento` é memória compartilhada do
/// processo, como no app.
@MainActor
@Suite(.serialized)
struct AvisoDiariaAgendaTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    // MARK: Apoio

    func d(_ dia: Int, hora: Int = 10) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 7, day: dia, hour: hora))!
    }

    func dec(_ texto: String) -> Decimal { Decimal(string: texto)! }

    func defaultsProprios() -> (valores: UserDefaults, suite: String) {
        let suite = "AvisoDiariaAgendaTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    /// Viagem de 20 a 25/07/2026, com a diária usada pelo aviso.
    func viagem(diaria: Decimal = 450) -> CicloSoftex {
        let ciclo = CicloSoftex(userId: "u-aviso", valor_total: diaria * 6, gasto_total: 0,
                                periodo: "20/07 - 25/07", diaria: diaria,
                                titulo: "Cuiabá, MT", dias: [])
        ctx.insert(ciclo)
        for n in 20...25 {
            let dia = DiaSoftex(dia: DiaCivil(ano: 2026, mes: 7, dia: n)!, saldo: diaria)
            ctx.insert(dia)
            dia.ciclo = ciclo
        }
        try? ctx.save()
        return ciclo
    }

    func gasto(_ valor: String, noDia n: Int, da viagem: CicloSoftex) {
        guard let dia = viagem.dias?.first(where: { $0.diaCivil.dia == n }) else {
            fatalError("dia \(n) ausente na viagem de teste")
        }
        ctx.insert(GastosDia(valor: dec(valor), titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia))
        try? ctx.save()
    }

    func chave(_ tipo: String, _ ciclo: CicloSoftex, _ dia: String = "2026-07-21") -> String {
        "\(tipo)-\(ciclo.id.uuidString)-\(dia)"
    }

    fileprivate func verificar(_ ciclo: CicloSoftex, central: CentralDeAvisosFalsa,
                   defaults: UserDefaults, podePedirPermissao: Bool = true) -> Task<Void, Never>? {
        AvisoDiaria.verificar(ciclo: ciclo, hoje: d(21), calendario: cal,
                              central: central, defaults: defaults,
                              podePedirPermissao: podePedirPermissao)
    }

    // MARK: Ponta a ponta

    /// Permissão já concedida: o aviso de 80% vira exatamente um pedido, com
    /// o id igual à chave do dia, e a chave fica gravada.
    @Test func permitidaAgendaUmPedidoPorAvisoEGravaAChave() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .authorized)

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults))
        await tarefa.value

        #expect(central.pedidosDePermissao == 0)
        #expect(central.tentativasDeMostrar.count == 1)
        #expect(central.mostrados.count == 1)
        let pedido = try #require(central.mostrados.first)
        #expect(pedido.id == chave("80", ciclo))
        #expect(pedido.titulo == "Você usou 80% da diária de hoje")
        #expect(pedido.corpo == "Ainda dá para gastar R$ 90,00 em Cuiabá.")
        #expect(AvisoDiaria.avisados(em: defaults) == [chave("80", ciclo)])
    }

    /// A primeira verificação com tela abre o pedido do sistema; concedida, o
    /// aviso sai e a chave fica gravada.
    @Test func permissaoConcedidaNoPedidoAgendaEGravaAChave() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .notDetermined)

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults))
        await tarefa.value

        #expect(central.pedidosDePermissao == 1)
        #expect(central.mostrados.map(\.id) == [chave("80", ciclo)])
        #expect(AvisoDiaria.avisados(em: defaults) == [chave("80", ciclo)])
    }

    /// Quando o gasto já entra acima da diária, o aviso de 80% não é mostrado
    /// (seria "ainda dá para gastar R$ 0,00"), mas as duas chaves ficam
    /// gravadas quando o aviso de "passou" sai.
    @Test func gastoDiretoAcimaDaDiariaMostraSoPassouEGravaAsDuasChaves() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("488", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .authorized)

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults))
        await tarefa.value

        #expect(central.tentativasDeMostrar.count == 1)
        #expect(central.mostrados.map(\.id) == [chave("passou", ciclo)])
        #expect(AvisoDiaria.avisados(em: defaults) == [
            chave("80", ciclo),
            chave("passou", ciclo),
        ])
    }

    /// Permissão negada nos Ajustes: nenhum pedido é feito, mas a chave fica
    /// gravada — a pessoa escolheu não receber o aviso.
    @Test func permissaoNegadaNaoMostraEGravaAChave() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .denied)

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults))
        await tarefa.value

        #expect(central.pedidosDePermissao == 0)
        #expect(central.tentativasDeMostrar.isEmpty)
        #expect(AvisoDiaria.avisados(em: defaults) == [chave("80", ciclo)])
    }

    /// A recusa no pedido do sistema vale como permissão negada: nenhum aviso
    /// sai e a chave fica gravada.
    @Test func permissaoRecusadaNoPedidoNaoMostraEGravaAChave() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .notDetermined)
        central.permitirAoPedir = false

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults))
        await tarefa.value

        #expect(central.pedidosDePermissao == 1)
        #expect(central.tentativasDeMostrar.isEmpty)
        #expect(AvisoDiaria.avisados(em: defaults) == [chave("80", ciclo)])
    }

    /// Automação sem tela (`podePedirPermissao: false`) não abre o pedido do
    /// sistema nem queima a chave do dia: uma verificação com tela ainda pode
    /// perguntar e avisar.
    @Test func naoPerguntadaSemTelaNaoPedeNaoMostraENaoGravaChave() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .notDetermined)

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults,
                                            podePedirPermissao: false))
        await tarefa.value

        #expect(central.pedidosDePermissao == 0)
        #expect(central.tentativasDeMostrar.isEmpty)
        #expect(AvisoDiaria.avisados(em: defaults).isEmpty)
    }

    /// Erro do sistema no pedido de permissão não é recusa da pessoa: nenhuma
    /// chave é gravada e a próxima verificação pode tentar perguntar de novo.
    @Test func pedidoDePermissaoQueLancaNaoGravaChave() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .notDetermined)
        central.erroAoPedir = ErroDeCentralSimulado.pedirPermissao

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults))
        await tarefa.value

        #expect(central.pedidosDePermissao == 1)
        #expect(central.tentativasDeMostrar.isEmpty)
        #expect(AvisoDiaria.avisados(em: defaults).isEmpty)
    }

    /// O aviso que o sistema não conseguiu mostrar não fica marcado como dado.
    @Test func mostrarAgoraQueLancaNaoGravaChave() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .authorized)
        central.erroAoMostrar = ErroDeCentralSimulado.mostrar

        let tarefa = try #require(verificar(ciclo, central: central, defaults: defaults))
        await tarefa.value

        #expect(central.tentativasDeMostrar.count == 1)
        #expect(central.mostrados.isEmpty)
        #expect(AvisoDiaria.avisados(em: defaults).isEmpty)
    }

    /// Dois lançamentos colados não mandam o mesmo aviso duas vezes: a trava
    /// `chavesEmAgendamento` segura o segundo enquanto o primeiro ainda espera
    /// a resposta do pedido de permissão.
    @Test func doisVerificarAntesDaRespostaFazemUmPedidoSo() async throws {
        let (defaults, suite) = defaultsProprios()
        defer { defaults.removePersistentDomain(forName: suite) }
        let ciclo = viagem()
        gasto("360", noDia: 21, da: ciclo)
        let central = CentralDeAvisosFalsa(estado: .notDetermined)
        let portao = Portao()
        central.segurarPermissao(com: portao)

        let primeira = try #require(verificar(ciclo, central: central, defaults: defaults))
        #expect(await portaoChegou(portao))
        let segunda = verificar(ciclo, central: central, defaults: defaults)
        #expect(segunda == nil)

        await portao.liberar()
        await primeira.value
        _ = await segunda?.value

        #expect(central.tentativasDeMostrar.count == 1)
        #expect(central.mostrados.map(\.id) == [chave("80", ciclo)])
        #expect(AvisoDiaria.avisados(em: defaults) == [chave("80", ciclo)])
    }
}
