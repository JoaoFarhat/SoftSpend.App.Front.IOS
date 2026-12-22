import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Caixa de avisos da viagem compartilhada só em memória (a do app grava no
/// `UserDefaults`).
nonisolated final class CaixaDeAvisosEmMemoria: CaixaDeAvisosDaViagem, @unchecked Sendable {
    private let lock = NSLock()
    private var porConta: [String: [AvisoDaViagem]] = [:]

    func guardar(_ aviso: AvisoDaViagem, userId: String) {
        lock.withLock { porConta[userId, default: []].append(aviso) }
    }

    func tirar(userId: String) -> [AvisoDaViagem] {
        lock.withLock { porConta.removeValue(forKey: userId) ?? [] }
    }

    /// Lê sem tirar.
    func avisos(de userId: String) -> [AvisoDaViagem] {
        lock.withLock { porConta[userId] ?? [] }
    }
}

/// Viagem compartilhada no `SyncActor` (`docs/viagem-compartilhada.md` do
/// servidor): o convidado nunca manda `PUT`/`DELETE` da viagem nem cria ou
/// apaga dia; o 403 desfaz a alteração sem contar tentativa; o 404 de quem
/// saiu da viagem a tira do aparelho com a frase para a tela.
extension SyncActorTests {

    // MARK: Apoio

    func sync(avisos: CaixaDeAvisosEmMemoria, forcar: Bool = false) async -> Int {
        let syncActor = SyncActor(modelContainer: container, api: api, avisos: avisos)
        return await syncActor.sync(agora: .now, sessao: ControleDeSessao().abrir(userId: userId), forcar: forcar)
    }

    /// Viagem já no aparelho, `.synced`, com um dia `.synced`.
    @discardableResult
    func viagemLocal(
        cicloId: Int, diaId: Int, papel: PapelNaViagem, titulo: String = "Lisboa", data: String = "2026-07-01"
    ) throws -> (ciclo: UUID, dia: UUID) {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/07 - 03/07", diaria: 100, titulo: titulo, dias: []
        )
        ciclo.backendId = cicloId
        ciclo.papel = papel.rawValue
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        let dia = DiaSoftex(dia: DiaCivil.de(data), saldo: 100)
        dia.backendId = diaId
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()
        return (ciclo.id, dia.id)
    }

    /// Gasto novo (nunca enviado) no dia.
    @discardableResult
    func gastoNovo(no diaUUID: UUID, valor: Decimal = 25) throws -> UUID {
        let ctx = ModelContext(container)
        let dia = try #require(try ctx.fetch(FetchDescriptor<DiaSoftex>(predicate: #Predicate { $0.id == diaUUID })).first)
        let gasto = GastosDia(valor: valor, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(gasto)
        dia.ciclo?.gasto_total += valor
        try ctx.save()
        return gasto.id
    }

    func ciclosLocais() throws -> [CicloSoftex] { try ModelContext(container).fetch(FetchDescriptor<CicloSoftex>()) }
    func diasLocais() throws -> [DiaSoftex] { try ModelContext(container).fetch(FetchDescriptor<DiaSoftex>()) }
    func gastosLocais() throws -> [GastosDia] { try ModelContext(container).fetch(FetchDescriptor<GastosDia>()) }

    // MARK: Convidado não manda o que só o dono pode

    /// Edição da viagem e dia novo feitos num aparelho de convidado: o `PUT`
    /// da viagem e o `POST` do dia nunca saem. A edição é desfeita com a
    /// viagem relida do servidor, o dia novo sai do aparelho, nada vira
    /// falha e fica o aviso "Só quem criou…".
    @Test func putDaViagemEPostDeDiaNuncaSaemParaConvidado() async throws {
        let remoto = api.semearViagem(titulo: "Lisboa", papel: "convidado", datas: ["2026-07-01"])
        let local = try viagemLocal(cicloId: remoto.cicloId, diaId: remoto.diaIds[0], papel: .convidado)
        let ctx = ModelContext(container)
        let ciclo = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        ciclo.titulo = "Lisboa editada"
        ciclo.syncStatus = .pending
        let diaNovo = DiaSoftex(dia: DiaCivil.de("2026-07-02"), saldo: 100)
        ctx.insert(diaNovo)
        diaNovo.ciclo = ciclo
        try ctx.save()
        let avisos = CaixaDeAvisosEmMemoria()

        let restantes = await sync(avisos: avisos)

        #expect(restantes == 0)
        #expect(!api.chamadas.contains(.putCiclo))
        #expect(!api.chamadas.contains(.postDiasLote))
        #expect(api.chamadas == [.getCiclo])
        #expect(api.lotesDias.isEmpty)
        let viagem = try #require(try ciclosLocais().first)
        #expect(viagem.id == local.ciclo)
        #expect(viagem.titulo == "Lisboa")
        #expect(viagem.syncStatus == .synced)
        #expect(viagem.tentativas == 0)
        #expect(viagem.syncError == nil)
        #expect(viagem.proximaTentativaEm == nil)
        #expect(viagem.ehConvidado)
        #expect(try diasLocais().map(\.id) == [local.dia])
        #expect(avisos.avisos(de: userId) == [.soODono(titulo: "Lisboa")])
    }

    /// O aparelho achava que era o dono (papel antigo) e o `PUT` saiu: o 403
    /// "Só quem criou a viagem pode fazer isso" desfaz a edição relendo a
    /// viagem, não conta tentativa e não vira "falha".
    @Test func semPermissaoDesfazAEdicaoSemContarTentativa() async throws {
        let remoto = api.semearViagem(titulo: "Lisboa", papel: "convidado", datas: ["2026-07-01"])
        try viagemLocal(cicloId: remoto.cicloId, diaId: remoto.diaIds[0], papel: .dono)
        let ctx = ModelContext(container)
        let ciclo = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        ciclo.titulo = "Lisboa editada"
        ciclo.diaria = 150
        ciclo.tentativas = 1
        ciclo.syncStatus = .pending
        try ctx.save()
        let avisos = CaixaDeAvisosEmMemoria()

        _ = await sync(avisos: avisos)

        #expect(api.chamadas == [.putCiclo, .getCiclo])
        let viagem = try #require(try ciclosLocais().first)
        #expect(viagem.titulo == "Lisboa")
        #expect(viagem.diaria == 100)
        #expect(viagem.syncStatus == .synced)
        #expect(viagem.syncStatus != .failed)
        #expect(viagem.tentativas == 1)
        #expect(viagem.syncError == nil)
        #expect(viagem.proximaTentativaEm == nil)
        // O papel certo veio na releitura: o próximo envio nem sai.
        #expect(viagem.ehConvidado)
        #expect(api.ciclos.first?.titulo == "Lisboa")
        #expect(avisos.avisos(de: userId) == [.soODono(titulo: "Lisboa")])
    }

    /// Dia apagado no aparelho do convidado: o `DELETE` não sai, o dia e o
    /// gasto que saiu com ele voltam e o total volta a contar o gasto.
    @Test func apagarDiaDeConvidadoEDesfeitoSemDelete() async throws {
        let remoto = api.semearViagem(titulo: "Lisboa", papel: "convidado", datas: ["2026-07-01"])
        let local = try viagemLocal(cicloId: remoto.cicloId, diaId: remoto.diaIds[0], papel: .convidado)
        let ctx = ModelContext(container)
        let dia = try #require(try ctx.fetch(FetchDescriptor<DiaSoftex>()).first)
        let gasto = GastosDia(valor: 30, titulo: "Táxi", categoria: .TRANSPORTE, dia: dia, backendId: 77)
        gasto.syncStatus = .pending
        gasto.deletadoEm = .now
        ctx.insert(gasto)
        dia.deletadoEm = .now
        dia.syncStatus = .pending
        try ctx.save()
        let avisos = CaixaDeAvisosEmMemoria()

        _ = await sync(avisos: avisos)

        #expect(!api.chamadas.contains(.deleteDia))
        #expect(!api.chamadas.contains(.deleteGasto))
        let diaLocal = try #require(try diasLocais().first { $0.id == local.dia })
        #expect(diaLocal.deletadoEm == nil)
        #expect(diaLocal.syncStatus == .synced)
        let gastoLocal = try #require(try gastosLocais().first)
        #expect(gastoLocal.deletadoEm == nil)
        #expect(gastoLocal.syncStatus == .synced)
        #expect(try ciclosLocais().first?.gasto_total == 30)
        #expect(avisos.avisos(de: userId) == [.soODono(titulo: "Lisboa")])
    }

    // MARK: Convidado lança, edita e apaga gasto

    /// Gasto novo do convidado sobe como qualquer outro e volta com quem o
    /// lançou (`lancado_por`).
    @Test func gastoDoConvidadoSobeComLancadoPor() async throws {
        let remoto = api.semearViagem(titulo: "Lisboa", papel: "convidado", datas: ["2026-07-01"])
        api.contaLogada = userId
        let local = try viagemLocal(cicloId: remoto.cicloId, diaId: remoto.diaIds[0], papel: .convidado)
        let gastoId = try gastoNovo(no: local.dia)

        let restantes = await sync(avisos: CaixaDeAvisosEmMemoria())

        #expect(restantes == 0)
        #expect(api.chamadas == [.postGasto])
        let gasto = try #require(try gastosLocais().first { $0.id == gastoId })
        #expect(gasto.syncStatus == .synced)
        #expect(gasto.backendId == api.gastos.first?.id)
        #expect(gasto.lancadoPor == userId)
    }

    // MARK: 404 de quem saiu da viagem

    /// A conta saiu (ou foi removida) da viagem compartilhada: o `POST` do
    /// gasto novo volta 404, o `GET` da viagem confirma, e a viagem sai do
    /// aparelho inteira — dias e gastos, inclusive os que não tinham subido —
    /// com a frase e a contagem. O segundo gasto da viagem nem é enviado.
    @Test func quatrocentosEQuatroNumGastoNovoDeConvidadoDescartaAViagem() async throws {
        let local = try viagemLocal(cicloId: 900, diaId: 901, papel: .convidado)
        let ctx = ModelContext(container)
        let dia = try #require(try ctx.fetch(FetchDescriptor<DiaSoftex>()).first)
        let enviado = GastosDia(valor: 10, titulo: "Café", categoria: .ALIMENTACAO, dia: dia, backendId: 902)
        enviado.syncStatus = .synced
        ctx.insert(enviado)
        try ctx.save()
        try gastoNovo(no: local.dia)
        try gastoNovo(no: local.dia, valor: 40)
        let avisos = CaixaDeAvisosEmMemoria()

        let restantes = await sync(avisos: avisos)

        #expect(restantes == 0)
        #expect(api.chamadas == [.postGasto, .getCiclo])
        #expect(try ciclosLocais().isEmpty)
        #expect(try diasLocais().isEmpty)
        #expect(try gastosLocais().isEmpty)
        #expect(avisos.avisos(de: userId) == [.naoParticipaMais(titulo: "Lisboa", gastosNaoEnviados: 2)])
        let texto = try #require(avisos.avisos(de: userId).first?.texto)
        #expect(texto.hasPrefix("Você não participa mais desta viagem."))
        #expect(texto.contains("2 gastos"))
    }

    /// Na viagem do dono, o mesmo 404 segue a regra de sempre (T4): só o
    /// gasto novo sai, sem perguntar pela viagem e sem aviso.
    @Test func quatrocentosEQuatroNumGastoNovoDoDonoSegueComoHoje() async throws {
        let local = try viagemLocal(cicloId: 900, diaId: 901, papel: .dono)
        let gastoId = try gastoNovo(no: local.dia)
        let avisos = CaixaDeAvisosEmMemoria()

        _ = await sync(avisos: avisos)

        #expect(api.chamadas == [.postGasto])
        #expect(try ciclosLocais().map(\.id) == [local.ciclo])
        #expect(try diasLocais().map(\.id) == [local.dia])
        #expect(try gastosLocais().contains { $0.id == gastoId } == false)
        #expect(try ciclosLocais().first?.gasto_total == 0)
        #expect(avisos.avisos(de: userId).isEmpty)
    }

    /// O 404 era só o dia apagado pelo dono (a viagem continua acessível): a
    /// viagem fica, o gasto novo sai como no T4 e não há aviso de saída.
    @Test func quatrocentosEQuatroDeDiaApagadoPeloDonoNaoTiraAViagem() async throws {
        let remoto = api.semearViagem(titulo: "Lisboa", papel: "convidado", datas: [])
        let local = try viagemLocal(cicloId: remoto.cicloId, diaId: 999, papel: .convidado)
        let gastoId = try gastoNovo(no: local.dia)
        let avisos = CaixaDeAvisosEmMemoria()

        _ = await sync(avisos: avisos)

        #expect(api.chamadas == [.postGasto, .getCiclo])
        #expect(try ciclosLocais().map(\.id) == [local.ciclo])
        #expect(try gastosLocais().contains { $0.id == gastoId } == false)
        #expect(avisos.avisos(de: userId).isEmpty)
    }
}
