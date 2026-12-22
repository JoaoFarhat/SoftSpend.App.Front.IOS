import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Viagem compartilhada na leitura do `CiclosViewModel`: o resumo é pedido
/// com `compartilhadas=true`, a viagem de convidado entra com os gastos das
/// duas contas e com quem lançou cada um, `membros` nunca mexe no grupo
/// "Dividir com amigos" e a viagem de que a conta saiu some da lista.
extension CiclosViewModelTests {

    // MARK: Apoio

    var contaCompartilhada: String { "conta-convidada" }

    func usuarioCompartilhado() -> UserModel {
        UserModel(id: contaCompartilhada, nome: "Bia", username: "bia", email: "bia@teste.com")
    }

    func vmCompartilhado(api: FakeListasAPI = FakeListasAPI(paginas: []),
                         avisos: CaixaDeAvisosEmMemoria = CaixaDeAvisosEmMemoria()) -> CiclosViewModel {
        let vm = CiclosViewModel(api: api, estaConectado: { true }, semEspaco: { false }, observarRede: false)
        let usuario = usuarioCompartilhado()
        vm.lerUsuario = { usuario }
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        vm.avisosDaViagem = avisos
        return vm
    }

    static let membrosJSON = JSONLivre.lista([
        .objeto(["id": .texto("conta-dona"), "username": .texto("ana"), "papel": .texto("dono"), "entrou_em": .nulo]),
        .objeto(["id": .texto("conta-convidada"), "username": .texto("bia"), "papel": .texto("convidado"),
                 "entrou_em": .texto("2026-12-21T10:00:00+00:00")]),
    ])

    /// A viagem como vem do resumo com `compartilhadas=true`.
    func viagemDoServidor(_ id: Int, papel: String?, membros: CampoDaResposta<JSONLivre>,
                          participantes: CampoDaResposta<JSONLivre> = .ausente,
                          titulo: String = "Lisboa") -> CicloSoftex {
        CicloSoftex(from: CicloResponse(
            id: id, clientId: "client-\(id)", valor_total: 300, gasto_total: 35,
            periodo: "01/07 - 03/07", diaria: 100, titulo: titulo, dias: nil,
            moeda: "BRL", participantes: participantes, papel: papel, membros: membros
        ))
    }

    func gastoDoServidor(_ id: Int, dia: Int, valor: Decimal, lancadoPor: String?) -> GastosDiaResponse {
        GastosDiaResponse(
            id: id, clientId: "gasto-\(id)", dia_id: dia, valor: valor, titulo: "Gasto \(id)",
            categoria: .ALIMENTACAO, comprovante_url: nil, openFinanceStatus: nil, openFinanceMatch: nil,
            lancado_por: CampoDaResposta(lancadoPor)
        )
    }

    // MARK: Resumo com compartilhadas=true

    @Test func resumoEPedidoComCompartilhadas() async throws {
        let api = FakeListasAPI(paginas: [[]])
        let vm = vmCompartilhado(api: api)

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value

        #expect(api.compartilhadasChamados == [true])
    }

    @Test func urlDoResumoLevaCompartilhadasTrue() throws {
        let com = try #require(NetworkManager.urlResumoCiclos(
            base: "https://api.teste", antesDe: 42, skip: 0, limit: 5, compartilhadas: true))
        let itens = URLComponents(url: com, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(itens.contains(URLQueryItem(name: "compartilhadas", value: "true")))
        #expect(itens.contains(URLQueryItem(name: "antes_de", value: "42")))
        #expect(com.path == "/usuario/ciclos/resumo")

        let sem = try #require(NetworkManager.urlResumoCiclos(
            base: "https://api.teste", antesDe: nil, skip: 0, limit: 5, compartilhadas: false))
        #expect(!(sem.query ?? "").contains("compartilhadas"))
    }

    // MARK: Viagem de convidado entra com os gastos dos dois

    @Test func viagemDeConvidadoEntraComOsGastosDosDoisELancadoPor() async throws {
        let dia = DiaSoftex(from: DiaSoftexResponse(
            id: 71, clientId: "dia-71", data: DiaCivil.de("2026-07-01").meiaNoiteUTC,
            dataLocal: "2026-07-01", saldo: 65,
            gastos: [
                gastoDoServidor(81, dia: 71, valor: 20, lancadoPor: "conta-dona"),
                gastoDoServidor(82, dia: 71, valor: 15, lancadoPor: contaCompartilhada),
            ]
        ))
        let api = FakeListasAPI(
            paginas: [[viagemDoServidor(7, papel: "convidado", membros: .valor(Self.membrosJSON))]],
            diasPorCiclo: [7: [dia]]
        )
        let vm = vmCompartilhado(api: api)

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        let viagem = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        #expect(viagem.backendId == 7)
        #expect(viagem.userId == contaCompartilhada)
        #expect(viagem.papelNaViagem == .convidado)
        #expect(viagem.ehConvidado)
        #expect(viagem.membros?.map(\.username) == ["ana", "bia"])
        #expect(viagem.membros?.last?.entrouEm != nil)
        #expect(viagem.participantesJSON == nil)
        #expect(vm.allCiclos.map(\.id) == [viagem.id])

        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(Set(gastos.compactMap(\.backendId)) == [81, 82])
        #expect(gastos.first { $0.backendId == 81 }?.lancadoPor == "conta-dona")
        #expect(gastos.first { $0.backendId == 82 }?.lancadoPor == contaCompartilhada)
        #expect(gastos.allSatisfy { $0.dia?.ciclo?.id == viagem.id })
    }

    // MARK: Servidor antigo

    /// Resposta sem `papel`, sem `membros` e gasto sem `lancado_por`: a
    /// viagem é do dono, sem membros e sem "lançado por".
    @Test func respostaSemPapelViraDono() throws {
        let json = """
        {"id": 3, "client_id": "c3", "valor_total": 300, "gasto_total": 10, "periodo": "01/07 - 03/07",
         "diaria": 100, "titulo": "Recife", "dias": [
           {"id": 5, "client_id": "d5", "data": "2026-07-01T00:00:00Z", "data_local": "2026-07-01", "saldo": 90,
            "gastos": [{"id": 9, "client_id": "g9", "dia_id": 5, "valor": 10, "titulo": "Café",
                        "categoria": "ALIMENTACAO", "comprovante_url": null}]}
         ]}
        """
        let resposta = try DatasDaAPI.decoder().decode(CicloResponse.self, from: Data(json.utf8))
        let viagem = CicloSoftex(from: resposta)

        #expect(resposta.papel == nil)
        #expect(viagem.papel == "dono")
        #expect(viagem.papelNaViagem == .dono)
        #expect(!viagem.ehConvidado)
        #expect(viagem.membrosJSON == nil)
        #expect(viagem.membros == nil)
        let gasto = try #require(viagem.dias?.first?.gastos.first)
        #expect(gasto.lancadoPor == nil)
        #expect(gasto.lancadoPorAusenteNaResposta)
    }

    /// Papel que esta versão não conhece também vira dono (o servidor ainda
    /// recusa o que só o dono pode, e o sync desfaz).
    @Test func papelDesconhecidoViraDono() {
        #expect(PapelNaViagem(texto: "editor") == .dono)
        #expect(PapelNaViagem(texto: nil) == .dono)
        #expect(PapelNaViagem(texto: "convidado") == .convidado)
    }

    // MARK: membros × grupo "Dividir com amigos"

    /// `membros` nunca mexe no grupo do aparelho (`participantesJSON`), e o
    /// grupo sobrevive à leitura. `membros` nulo (resumo sem o parâmetro) não
    /// apaga a lista já lida.
    @Test func membrosNuncaMexemNoGrupoLocal() throws {
        let local = CicloSoftex(
            userId: contaCompartilhada, valor_total: 300, gasto_total: 0,
            periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: []
        )
        local.backendId = 7
        local.syncStatus = .synced
        local.definirParticipantes([Participante(id: "pai", nome: "Pai"), Participante(id: "mae", nome: "Mãe")])
        ctx.insert(local)
        try ctx.save()
        let grupo = local.participantesJSON
        let vm = vmCompartilhado()

        try vm.salvarOuAtualizarCicloLocal(viagemDoServidor(7, papel: "dono", membros: .valor(Self.membrosJSON)))

        #expect(local.participantesJSON == grupo)
        #expect(local.participantes?.map(\.nome) == ["Pai", "Mãe"])
        #expect(local.membros?.count == 2)
        #expect(local.papelNaViagem == .dono)

        // Leitura seguinte sem a lista (`null`, "não carregado"): fica tudo.
        try vm.salvarOuAtualizarCicloLocal(viagemDoServidor(7, papel: "dono", membros: .nulo))

        #expect(local.participantesJSON == grupo)
        #expect(local.membros?.count == 2)
    }

    // MARK: Viagem de que a conta saiu

    /// Viagem compartilhada que não veio na leitura completa (a conta saiu ou
    /// foi removida) sai da lista, como a viagem apagada em outro aparelho.
    @Test func viagemRemovidaDoServidorSaiDaLista() throws {
        let compartilhada = CicloSoftex(
            userId: contaCompartilhada, valor_total: 300, gasto_total: 0,
            periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: []
        )
        compartilhada.backendId = 7
        compartilhada.papel = PapelNaViagem.convidado.rawValue
        compartilhada.syncStatus = .synced
        ctx.insert(compartilhada)
        let propria = CicloSoftex(
            userId: contaCompartilhada, valor_total: 200, gasto_total: 0,
            periodo: "01/08 - 02/08", diaria: 100, titulo: "Recife", dias: []
        )
        propria.backendId = 8
        propria.syncStatus = .synced
        ctx.insert(propria)
        try ctx.save()
        let idCompartilhada = compartilhada.id
        let idPropria = propria.id
        let vm = vmCompartilhado()

        vm.iniciarLeituraDeCiclos()
        let removidos = try vm.registrarPaginaDeCiclos(
            [viagemDoServidor(8, papel: "dono", membros: .nulo, titulo: "Recife")], antesDe: nil, limit: 5
        )

        #expect(removidos == [idCompartilhada])
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).map(\.id) == [idPropria])
    }

    /// Ao reler a viagem aberta (app de volta ao primeiro plano), o 404 da
    /// API de uma viagem compartilhada tira a viagem do aparelho e deixa a
    /// frase para a tela, com a contagem do que não tinha subido.
    @Test func releituraComQuatrocentosEQuatroTiraAViagemCompartilhada() async throws {
        let viagem = CicloSoftex(
            userId: contaCompartilhada, valor_total: 300, gasto_total: 12,
            periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: []
        )
        viagem.backendId = 7
        viagem.papel = PapelNaViagem.convidado.rawValue
        viagem.syncStatus = .synced
        ctx.insert(viagem)
        let dia = DiaSoftex(dia: DiaCivil.de("2026-07-01"), saldo: 88)
        dia.backendId = 70
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = viagem
        let pendente = GastosDia(valor: 12, titulo: "Água", categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(pendente)
        try ctx.save()

        let api = FakeListasAPI(paginas: [])
        api.falharDias(naChamada: 1, com: APIError.serverError(message: "Não encontrado", requestId: "r1", statusCode: 404))
        let avisos = CaixaDeAvisosEmMemoria()
        let vm = vmCompartilhado(api: api, avisos: avisos)
        vm.allCiclos = [viagem]
        vm.atualCiclo = viagem

        await vm.releerViagemAberta()

        #expect(api.diasBuscados == [7])
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<GastosDia>()).isEmpty)
        #expect(vm.allCiclos.isEmpty)
        #expect(avisos.avisos(de: contaCompartilhada)
                == [.naoParticipaMais(titulo: "Lisboa", gastosNaoEnviados: 1)])
    }

    // MARK: Só o dono edita ou apaga a viagem

    @Test func convidadoNaoEditaNemApagaAViagem() async throws {
        let viagem = CicloSoftex(
            userId: contaCompartilhada, valor_total: 300, gasto_total: 0,
            periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: []
        )
        viagem.backendId = 7
        viagem.papel = PapelNaViagem.convidado.rawValue
        viagem.syncStatus = .synced
        ctx.insert(viagem)
        try ctx.save()
        var envios = 0
        let vm = vmCompartilhado()
        vm.pedirEnvio = { envios += 1 }
        vm.allCiclos = [viagem]
        vm.atualCiclo = viagem
        let edicao = CicloSoftex(valor_total: 900, gasto_total: 0, periodo: "01/07 - 03/07",
                                 diaria: 300, titulo: "Lisboa editada", dias: [])

        await #expect(throws: SoODonoPodeFazerIsso.self) {
            try await vm.editCiclo(cicloId: 7, ciclo: edicao)
        }
        await #expect(throws: SoODonoPodeFazerIsso.self) {
            try await vm.deleteCiclo(ciclo: viagem)
        }

        #expect(viagem.titulo == "Lisboa")
        #expect(viagem.syncStatus == .synced)
        #expect(viagem.deletadoEm == nil)
        #expect(vm.allCiclos.map(\.id) == [viagem.id])
        #expect(envios == 0)
        #expect(SoODonoPodeFazerIsso().localizedDescription == "Só quem criou a viagem pode fazer isso.")
    }
}
