import Testing
import Foundation
import SwiftData
import UserNotifications
@testable import SoftSpend

/// Central de avisos em memória, só para o teste ponta a ponta do aviso de
/// diária da viagem de convidado.
private final class CentralDeAvisosConvidadoFalsa: CentralDeAvisos {
    struct Pedido: Equatable {
        let id: String
        let titulo: String
        let corpo: String
    }

    private(set) var mostrados: [Pedido] = []

    func status() async -> UNAuthorizationStatus { .authorized }
    func pedirPermissao() async throws -> Bool { true }
    func mostrarAgora(id: String, titulo: String, corpo: String) async throws {
        mostrados.append(Pedido(id: id, titulo: titulo, corpo: corpo))
    }
}

/// O que as automações fazem hoje numa viagem em que a conta logada é
/// convidada (`papel == "convidado"`) e os gastos vêm com `lancadoPor` de
/// outras contas. Os testes leem as viagens pelo `CiclosLocais.vivosOuErro`,
/// como as automações de verdade: assim também fixam que a viagem gravada com
/// o `userId` da conta logada não fica de fora por esse filtro.
///
/// `membros` (contas da viagem compartilhada) não é `participantes` (grupo
/// de dividir com amigos): nenhuma viagem destes testes tem `participantes`,
/// então a regra da divisão não reduz os valores — o gasto conta inteiro,
/// independentemente de quem lançou.
/// `.serialized`: o aviso ponta a ponta passa pela trava estática
/// `chavesEmAgendamento` do `AvisoDiaria`.
@Suite(.serialized)
@MainActor
struct ViagemDeConvidadoAutomacoesTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext

    let userId = "conta-bia"
    let dono = "conta-ana"
    let outraConvidada = "conta-caio"

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    // MARK: Apoio

    func dec(_ texto: String) -> Decimal { Decimal(string: texto)! }

    func agora(_ dia: Int, mes: Int = 7, hora: Int = 10, minuto: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: mes, day: dia,
                                      hour: hora, minute: minuto))!
    }

    func membro(_ id: String, _ username: String, _ papel: PapelNaViagem) -> JSONLivre {
        .objeto([
            "id": .texto(id),
            "username": .texto(username),
            "papel": .texto(papel.rawValue),
            "entrou_em": .nulo,
        ])
    }

    /// Marca a viagem como compartilhada, na conta de uma convidada: Ana é a
    /// dona, Bia (a conta logada) e Caio entraram por convite.
    func marcarComoConvidada(_ ciclo: CicloSoftex) {
        ciclo.papel = PapelNaViagem.convidado.rawValue
        ciclo.membrosJSON = JSONLivre.lista([
            membro(dono, "ana", .dono),
            membro(userId, "bia", .convidado),
            membro(outraConvidada, "caio", .convidado),
        ]).textoJSON
    }

    /// Viagem com um dia por data entre `ini` e `fim` no mês dado.
    func viagem(titulo: String = "Cuiabá, MT", de ini: Int, ate fim: Int,
                mes: Int = 7, userId: String? = nil, convidada: Bool = false,
                diaria: Decimal = 180, gastoTotalGravado: Decimal = 0) -> CicloSoftex {
        let total = diaria * Decimal(fim - ini + 1)
        let ciclo = CicloSoftex(userId: userId ?? self.userId, valor_total: total,
                                gasto_total: gastoTotalGravado, periodo: "",
                                diaria: diaria, titulo: titulo, dias: [])
        ciclo.criadoEm = agora(max(ini - 1, 1), mes: mes, hora: 9)
        if convidada { marcarComoConvidada(ciclo) }
        ctx.insert(ciclo)
        for n in ini...fim {
            let dia = DiaSoftex(dia: DiaCivil(ano: 2026, mes: mes, dia: n)!, saldo: diaria)
            ctx.insert(dia)
            dia.ciclo = ciclo
        }
        return ciclo
    }

    func dia(_ ciclo: CicloSoftex, _ n: Int, mes: Int = 7) -> DiaSoftex {
        ciclo.dias!.first { $0.diaCivil.dia == n && $0.diaCivil.mes == mes }!
    }

    @discardableResult
    func gasto(_ valor: String, em dia: DiaSoftex, autor: String? = nil,
               categoria: Categoria = .ALIMENTACAO) -> GastosDia {
        let gasto = GastosDia(valor: dec(valor), titulo: "x", categoria: categoria, dia: dia)
        gasto.lancadoPor = autor
        ctx.insert(gasto)
        return gasto
    }

    func vivos() throws -> [CicloSoftex] {
        try CiclosLocais.vivosOuErro(userId: userId, em: ctx)
    }

    /// Conferência do arranjo: os testes só valem se a viagem for mesmo de
    /// convidado e os gastos citarem as outras contas em `lancadoPor`.
    func conferirArranjo(_ ciclo: CicloSoftex, autores: Set<String>) {
        #expect(ciclo.papelNaViagem == .convidado)
        #expect(ciclo.membros?.map(\.id) == [dono, userId, outraConvidada])
        #expect(ciclo.participantes == nil)
        let lidos = Set((ciclo.dias ?? []).flatMap(\.gastos).compactMap(\.lancadoPor))
        #expect(lidos == autores)
    }

    // MARK: Leitura do servidor

    /// Caminho real da lista: a resposta montada ainda não tem conta no
    /// `userId` local (o servidor nem manda esse campo); quem grava é o upsert do
    /// `CiclosViewModel`. A viagem em que Bia é convidada precisa ficar com o
    /// id da Bia — não com o da Ana — porque painel, lembrete, aviso, Apple
    /// Pay, comparação e sugestão leem por `CiclosLocais.vivosOuErro(userId:)`.
    @Test func leituraDoServidorGravaConvidadaComUserIdDaContaEAutomacoesAEncontram() async throws {
        let membros = JSONLivre.lista([
            membro(dono, "ana", .dono),
            membro(userId, "bia", .convidado),
        ])
        let resposta = CicloSoftex(from: CicloResponse(
            id: 77, clientId: "servidor-77", valor_total: 540, gasto_total: 0,
            periodo: "10/07 - 12/07", diaria: 180, titulo: "Lisboa", dias: nil,
            moeda: "BRL", participantes: .ausente,
            papel: PapelNaViagem.convidado.rawValue, membros: .valor(membros)
        ))
        #expect(resposta.userId == "")

        let api = FakeListasAPI(paginas: [[resposta]], diasPorCiclo: [77: []])
        let vm = CiclosViewModel(api: api, estaConectado: { true }, semEspaco: { false }, observarRede: false)
        let usuario = UserModel(id: userId, nome: "Bia", username: "bia", email: "bia@teste.com")
        vm.lerUsuario = { usuario }
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        let gravada = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>())
            .first { $0.backendId == 77 })
        #expect(gravada.userId == userId)
        #expect(gravada.userId != dono)
        #expect(gravada.papelNaViagem == .convidado)
        #expect(gravada.membros?.map(\.id) == [dono, userId])

        let lidasPelaConta = try CiclosLocais.vivosOuErro(userId: userId, em: ctx)
        #expect(lidasPelaConta.map(\.id).contains(gravada.id))
    }

    // MARK: Painel "quanto posso gastar hoje"

    /// Separados, os gastos não contam a história inteira; somados, os
    /// lançamentos das outras contas entram no total da viagem e no gasto de
    /// hoje que desconta da diária. O `PainelHoje` do iOS não guarda um campo
    /// `total` (diferente do Android): o total é conferido no `ResumoViagem`
    /// e pela soma dos dias gravados no painel.
    @Test func painelSomaGastosDeOutrasContasNaDiariaENoTotal() throws {
        let ciclo = viagem(de: 10, ate: 12, convidada: true, diaria: 180,
                           gastoTotalGravado: 126)
        gasto("20", em: dia(ciclo, 10), autor: dono)
        gasto("10", em: dia(ciclo, 10), autor: outraConvidada)
        gasto("70", em: dia(ciclo, 11), autor: dono)
        gasto("26", em: dia(ciclo, 11), autor: outraConvidada)
        try ctx.save()
        conferirArranjo(ciclo, autores: [dono, outraConvidada])

        let lidas = try vivos()
        let lida = try #require(lidas.first { $0.id == ciclo.id })
        let resumo = ResumoViagem(ciclo: lida, hoje: agora(11), calendario: cal)
        #expect(resumo.gastoTotal == dec("126"))
        #expect(resumo.gastoHoje == dec("96"))

        let painel = try #require(PainelHojeApp.montar(
            ciclos: lidas, userId: userId, hoje: agora(11), calendario: cal))

        #expect(painel.cicloId == ciclo.id)
        #expect(painel.diaria == dec("180"))
        #expect(painel.dias.map(\.gasto) == [dec("30"), dec("96"), dec("0")])
        #expect(painel.dias.reduce(Decimal(0)) { $0 + $1.gasto } == dec("126"))
        #expect(painel.situacao(em: agora(11), calendario: cal)
            == .durante(livre: dec("84"), gasto: dec("96"), dia: 2, de: 3))
    }

    // MARK: Lembrete de fim do dia

    /// Na viagem de convidado, um gasto lançado pela dona já marca o dia como
    /// lançado: o lembrete das 20h daquele dia não é planejado.
    @Test func gastoDeOutraContaTiraOLembreteDoDia() throws {
        let ciclo = viagem(de: 20, ate: 24, convidada: true, diaria: 200)
        gasto("10", em: dia(ciclo, 21), autor: dono)
        try ctx.save()
        conferirArranjo(ciclo, autores: [dono])

        let lembretes = LembreteFimDoDia.planejar(
            ciclos: try vivos(), userId: userId, agora: agora(21), calendario: cal)

        #expect(lembretes.map(\.id) == [
            "lembrete-\(ciclo.id.uuidString)-2026-07-22",
            "lembrete-\(ciclo.id.uuidString)-2026-07-23",
            "lembrete-\(ciclo.id.uuidString)-2026-07-24",
        ])
        #expect(!lembretes.contains { $0.id.hasSuffix("2026-07-21") })
    }

    // MARK: Aviso de 80% da diária

    /// R$ 300 da dona e R$ 60 da outra convidada, separados, não chegam a
    /// 80% da diária de R$ 450; somados (R$ 360) chegam exatamente. O aviso
    /// ponta a ponta sai com os R$ 90 que ainda restam.
    @Test func avisoDeOitentaPorCentoSomaGastosDeOutrasContas() async throws {
        let ciclo = viagem(de: 20, ate: 25, convidada: true, diaria: 450)
        gasto("300", em: dia(ciclo, 21), autor: dono)
        gasto("60", em: dia(ciclo, 21), autor: outraConvidada)
        try ctx.save()
        conferirArranjo(ciclo, autores: [dono, outraConvidada])

        let suite = "ViagemDeConvidadoAutomacoesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let central = CentralDeAvisosConvidadoFalsa()
        let lidas = try vivos()
        let lida = try #require(lidas.first { $0.id == ciclo.id })

        let tarefa = try #require(AvisoDiaria.verificar(
            ciclo: lida, hoje: agora(21), calendario: cal,
            central: central, defaults: defaults, podePedirPermissao: false))
        await tarefa.value

        let chave = "80-\(ciclo.id.uuidString)-2026-07-21"
        #expect(central.mostrados == [
            .init(id: chave, titulo: "Você usou 80% da diária de hoje",
                  corpo: "Ainda dá para gastar R$ 90,00 em Cuiabá.")
        ])
        #expect(AvisoDiaria.avisados(em: defaults) == [chave])
    }

    // MARK: Viagem do Apple Pay em sobreposição

    /// A viagem de convidado entra na escolha do Apple Pay como qualquer
    /// outra: contendo hoje e tendo começado antes, ela vence a viagem própria.
    @Test func viagemEDiaEscolheConvidadaQuandoElaComecouPrimeiro() throws {
        let convidada = viagem(titulo: "Convidada", de: 18, ate: 24, convidada: true)
        let propria = viagem(titulo: "Própria", de: 20, ate: 25)
        gasto("30", em: dia(convidada, 21), autor: dono)
        gasto("12", em: dia(convidada, 21), autor: outraConvidada)
        try ctx.save()
        conferirArranjo(convidada, autores: [dono, outraConvidada])

        let destino = try #require(RegistroApplePay.viagemEDia(
            para: agora(21), userId: userId, ciclos: try vivos(), calendario: cal))

        #expect(destino.ciclo.id == convidada.id)
        #expect(destino.ciclo.id != propria.id)
        #expect(destino.dia.diaCivil == DiaCivil.de("2026-07-21"))
    }

    /// A regra continua simétrica: quando a viagem própria começou antes, é
    /// ela que vence a convidada no mesmo dia.
    @Test func viagemEDiaEscolhePropriaQuandoElaComecouPrimeiro() throws {
        let propria = viagem(titulo: "Própria", de: 18, ate: 24)
        let convidada = viagem(titulo: "Convidada", de: 20, ate: 25, convidada: true)
        gasto("30", em: dia(convidada, 21), autor: dono)
        gasto("12", em: dia(convidada, 21), autor: outraConvidada)
        try ctx.save()
        conferirArranjo(convidada, autores: [dono, outraConvidada])

        let destino = try #require(RegistroApplePay.viagemEDia(
            para: agora(21), userId: userId, ciclos: try vivos(), calendario: cal))

        #expect(destino.ciclo.id == propria.id)
        #expect(destino.ciclo.id != convidada.id)
        #expect(destino.dia.diaCivil == DiaCivil.de("2026-07-21"))
    }

    // MARK: Comparar viagens e sugestão da próxima diária

    /// A convidada encerrada entra na comparação e os gastos valem
    /// independentemente de quem lançou. Com R$ 300 em 2 dias (média 150) e
    /// uma viagem própria com média 200, a sugestão é a mediana R$ 175.
    @Test func viagemDeConvidadoEncerradaEntraNaComparacaoENaSugestao() throws {
        let convidada = viagem(titulo: "Convidada", de: 1, ate: 2,
                               convidada: true, diaria: 100, gastoTotalGravado: 300)
        gasto("200", em: dia(convidada, 1), autor: dono, categoria: .ALIMENTACAO)
        gasto("100", em: dia(convidada, 1), autor: outraConvidada, categoria: .TRANSPORTE)

        let propria = viagem(titulo: "Própria", de: 4, ate: 5,
                             diaria: 100, gastoTotalGravado: 400)
        gasto("400", em: dia(propria, 4), categoria: .ALIMENTACAO)
        try ctx.save()
        conferirArranjo(convidada, autores: [dono, outraConvidada])

        let lidas = try vivos()
        let comparadas = ComparacaoViagens.comparar(lidas, hoje: agora(20), calendario: cal)
        let comparada = try #require(comparadas.first { $0.cicloId == convidada.id })
        #expect(comparada.dias == 2)
        #expect(comparada.gastoTotal == dec("300"))
        #expect(comparada.mediaPorDia == dec("150"))
        #expect(comparada.porCategoria[.ALIMENTACAO] == dec("200"))
        #expect(comparada.porCategoria[.TRANSPORTE] == dec("100"))

        var sugestao = SugestaoDiariaNovaViagem()
        sugestao.carregar(hoje: agora(20), calendario: cal) { lidas }

        #expect(sugestao.diaria == dec("175"))
        #expect(sugestao.texto(criando: true, diariaTexto: "")
            == "Nas suas últimas viagens: R$ 175 por dia")
    }
}
