import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Viagem compartilhada nas telas: a lista "Quem está na viagem" (ordem,
/// papel, sem e-mail), o menu do dono e do convidado (editar/apagar ×
/// sair), "Remover" e "Sair" (rede, desligados sem internet, a viagem saindo
/// do aparelho), a linha "Lançado por" e o "Compartilhada · N pessoas" do
/// cartão. Viagem sem convidados não ganha nada.
@MainActor
struct ParticipantesDaViagemTests {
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

    static let dona = "conta-ana"
    static let bia = "conta-bia"
    static let caio = "conta-caio"

    static func membro(_ id: String, _ username: String, _ papel: String, _ entrou: String?) -> JSONLivre {
        .objeto([
            "id": .texto(id), "username": .texto(username), "papel": .texto(papel),
            "entrou_em": entrou.map(JSONLivre.texto) ?? .nulo,
            // O servidor nunca manda e-mail; se mandasse, a tela não mostra.
            "email": .texto("\(username)@segredo.com"),
        ])
    }

    /// Fora de ordem de propósito: Caio entrou antes de Bia, e o dono vem no fim.
    static let membrosTres = JSONLivre.lista([
        membro(bia, "bia", "convidado", "2026-12-21T12:00:00+00:00"),
        membro(caio, "caio", "convidado", "2026-12-20T09:00:00+00:00"),
        membro(dona, "ana", "dono", nil),
    ])

    static let soODono = JSONLivre.lista([membro(dona, "ana", "dono", nil)])

    func viagem(papel: PapelNaViagem, membros: JSONLivre?, userId: String) throws -> CicloSoftex {
        let ciclo = CicloSoftex(userId: userId, valor_total: 300, gasto_total: 0,
                                periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: [])
        ciclo.backendId = 7
        ciclo.papel = papel.rawValue
        ciclo.membrosJSON = membros?.textoJSON
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        try ctx.save()
        return ciclo
    }

    /// A viagem como o `GET /ciclos/{id}` devolve depois do "Remover".
    nonisolated static func viagemRelida(_ id: Int = 7, membros: JSONLivre) -> CicloSoftex {
        CicloSoftex(from: CicloResponse(
            id: id, clientId: "client-\(id)", valor_total: 300, gasto_total: 0,
            periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: nil,
            moeda: "BRL", participantes: .ausente, papel: "dono", membros: .valor(membros)
        ))
    }

    func ciclosVM(conta: String, avisos: CaixaDeAvisosEmMemoria = CaixaDeAvisosEmMemoria()) -> CiclosViewModel {
        let vm = CiclosViewModel(api: FakeListasAPI(paginas: []), estaConectado: { true },
                                 soEmMemoria: { nil }, observarRede: false)
        let usuario = UserModel(id: conta, nome: "Pessoa", username: "pessoa", email: "pessoa@teste.com")
        vm.lerUsuario = { usuario }
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        vm.avisosDaViagem = avisos
        vm.sincronizarAntesDeSair = {}
        // O envio falso volta na hora; o teto só valeria se ele travasse.
        vm.tetoSyncAntesDeSair = .seconds(5)
        return vm
    }

    func participantes(_ api: FakeConviteAPI, conectado: Bool = true) -> ParticipantesDaViagemViewModel {
        ParticipantesDaViagemViewModel(api: api, estaConectado: { conectado })
    }

    func membros(_ json: JSONLivre) -> [MembroDaViagem]? {
        JSONLivre.ler([MembroDaViagem].self, de: json.textoJSON)
    }

    // MARK: Lista "Quem está na viagem"

    @Test func listaComDonoPrimeiroEConvidadosPorOrdemDeEntrada() {
        let linhas = MembrosNaTela.linhas(membros: membros(Self.membrosTres), papelDeQuemVe: .dono,
                                          userIdLogado: Self.dona)

        #expect(linhas.map(\.nome) == ["ana", "caio", "bia"])
        #expect(linhas.map(\.papel) == ["Dono", "Convidado", "Convidado"])
        #expect(linhas.map(\.ehVoce) == [true, false, false])
    }

    @Test func listaNuncaMostraEmail() {
        let linhas = MembrosNaTela.linhas(membros: membros(Self.membrosTres), papelDeQuemVe: .convidado,
                                          userIdLogado: Self.bia)

        #expect(linhas.count == 3)
        for linha in linhas {
            let textos = [linha.id, linha.nome, linha.papel]
            #expect(!textos.contains { $0.contains("@") || $0.contains("segredo") })
        }
    }

    @Test func viagemSoDoDonoNaoGanhaLista() {
        #expect(MembrosNaTela.linhas(membros: membros(Self.soODono), papelDeQuemVe: .dono,
                                     userIdLogado: Self.dona).isEmpty)
        #expect(MembrosNaTela.linhas(membros: nil, papelDeQuemVe: .dono, userIdLogado: Self.dona).isEmpty)
    }

    // MARK: Menu do dono e do convidado

    @Test func donoTemEditarEApagarSemSairEComRemover() throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let acoes = AcoesDaViagem(ciclo)

        #expect(acoes.editarEApagar)
        #expect(!acoes.sair)
        #expect(acoes.quemEsta)
        let linhas = MembrosNaTela.linhas(membros: ciclo.membros, papelDeQuemVe: .dono, userIdLogado: Self.dona)
        // "Remover" em cada convidado, nunca no próprio dono.
        #expect(linhas.map(\.podeRemover) == [false, true, true])
    }

    @Test func convidadoSemEditarApagarNemDiasEComSair() throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let acoes = AcoesDaViagem(ciclo)

        // Criar e apagar dia só existem pela edição da viagem: somem junto.
        #expect(!acoes.editarEApagar)
        #expect(acoes.sair)
        #expect(acoes.quemEsta)
        let linhas = MembrosNaTela.linhas(membros: ciclo.membros, papelDeQuemVe: .convidado, userIdLogado: Self.bia)
        #expect(linhas.allSatisfy { !$0.podeRemover })
        #expect(linhas.first { $0.id == Self.bia }?.ehVoce == true)
    }

    @Test func viagemSemConvidadosFicaComoHoje() throws {
        let ciclo = try viagem(papel: .dono, membros: Self.soODono, userId: Self.dona)
        let antiga = CicloSoftex(valor_total: 1, gasto_total: 0, periodo: "", diaria: 1, titulo: "Recife")

        for viagem in [ciclo, antiga] {
            let acoes = AcoesDaViagem(viagem)
            #expect(acoes.editarEApagar)
            #expect(!acoes.sair)
            #expect(!acoes.quemEsta)
        }
    }

    @Test func sairERemoverDesligadosSemInternet() {
        #expect(!AcoesDaViagem.ligada(conectado: false))
        #expect(AcoesDaViagem.motivoDesligada(conectado: false) == "Precisa de conexão.")
        #expect(AcoesDaViagem.ligada(conectado: true))
        #expect(AcoesDaViagem.motivoDesligada(conectado: true) == nil)
    }

    // MARK: Remover

    @Test func donoRemoveConvidadoEALinhaSai() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let vm = ciclosVM(conta: Self.dona)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        let depois = JSONLivre.lista([
            Self.membro(Self.dona, "ana", "dono", nil),
            Self.membro(Self.caio, "caio", "convidado", "2026-12-20T09:00:00+00:00"),
        ])
        api.responderViagem { Self.viagemRelida(membros: depois) }
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: vm)

        #expect(removeu)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia), .viagem(cicloId: 7)])
        #expect(modelo.erro == nil)
        #expect(ciclo.membros?.map(\.id) == [Self.dona, Self.caio])
        // A viagem continua do dono, sem nada a enviar.
        #expect(ciclo.syncStatus == .synced)
        #expect(!modelo.ficouSozinho)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)
    }

    @Test func removerSemInternetNaoChamaOServidor() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let api = FakeConviteAPI()
        let modelo = participantes(api, conectado: false)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: ciclosVM(conta: Self.dona))

        #expect(!removeu)
        #expect(api.chamadas.isEmpty)
        #expect(modelo.erro == "Precisa de conexão.")
        #expect(ciclo.membros?.count == 3)
    }

    @Test func convidadoNaoRemoveNinguem() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let api = FakeConviteAPI()
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: Self.caio, de: ciclo, ciclos: ciclosVM(conta: Self.bia))

        #expect(!removeu)
        #expect(api.chamadas.isEmpty)
        #expect(ciclo.membros?.count == 3)
    }

    @Test func removerComFalhaMantemALista() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let api = FakeConviteAPI()
        api.falhar(com: APIError.serverError(message: "Rate limit exceeded", requestId: "r1", statusCode: 429))
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: ciclosVM(conta: Self.dona))

        #expect(!removeu)
        #expect(modelo.erro == ConviteDaViagem.fraseLimite)
        #expect(ciclo.membros?.count == 3)
    }

    /// 404 do `DELETE`: Ana já tinha saído em outro aparelho. Vale como
    /// remoção feita, a viagem é relida e Ana sai da lista sem erro na tela.
    @Test func removerComDeleteQuatrocentosEQuatroAtualizaSemErro() async throws {
        let anaConvidada = "conta-ana-convidada"
        let antes = JSONLivre.lista([
            Self.membro(anaConvidada, "ana", "convidado", "2026-12-19T09:00:00+00:00"),
            Self.membro(Self.caio, "caio", "convidado", "2026-12-20T09:00:00+00:00"),
            Self.membro(Self.dona, "dona", "dono", nil),
        ])
        let ciclo = try viagem(papel: .dono, membros: antes, userId: Self.dona)
        let vm = ciclosVM(conta: Self.dona)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        api.falharRemocao(com: APIError.serverError(message: "Participante não encontrado", requestId: "r1", statusCode: 404))
        let depois = JSONLivre.lista([
            Self.membro(Self.dona, "dona", "dono", nil),
            Self.membro(Self.caio, "caio", "convidado", "2026-12-20T09:00:00+00:00"),
        ])
        api.responderViagem { Self.viagemRelida(membros: depois) }
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: anaConvidada, de: ciclo, ciclos: vm)

        #expect(removeu)
        #expect(modelo.erro == nil)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: anaConvidada), .viagem(cicloId: 7)])
        #expect(ciclo.membros?.map(\.id) == [Self.dona, Self.caio])
    }

    /// O `DELETE` deu certo, mas a releitura falhou: a remoção continua
    /// valendo e a tela não mostra erro de algo que funcionou.
    @Test func falhaDaReleituraDepoisDoDeleteNaoViraErro() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let vm = ciclosVM(conta: Self.dona)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        api.falharViagem(com: URLError(.networkConnectionLost))
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: vm)

        #expect(removeu)
        #expect(modelo.erro == nil)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia), .viagem(cicloId: 7)])
        #expect(ciclo.membros?.map(\.id) == [Self.caio, Self.dona])
    }

    /// Com 404 no `DELETE` a remoção também já valeu: falha da releitura
    /// depois dele continua sem erro na tela.
    @Test func falhaDaReleituraDepoisDoQuatrocentosEQuatroNaoViraErro() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let vm = ciclosVM(conta: Self.dona)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        api.falharRemocao(com: APIError.serverError(message: "Participante não encontrado", requestId: "r1", statusCode: 404))
        api.falharViagem(com: URLError(.networkConnectionLost))
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: vm)

        #expect(removeu)
        #expect(modelo.erro == nil)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia), .viagem(cicloId: 7)])
        #expect(ciclo.membros?.map(\.id) == [Self.caio, Self.dona])
    }

    @Test func removerComQuinhentosMostraErroENaoRele() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let api = FakeConviteAPI()
        api.falharRemocao(com: APIError.serverError(message: "erro interno", requestId: "r1", statusCode: 500))
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: ciclosVM(conta: Self.dona))

        #expect(!removeu)
        #expect(modelo.erro == ConviteDaViagem.fraseInesperada)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia)])
        #expect(ciclo.membros?.count == 3)
    }

    @Test func removerComFalhaDeRedeMostraErroENaoRele() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let api = FakeConviteAPI()
        api.falharRemocao(com: URLError(.notConnectedToInternet))
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: ciclosVM(conta: Self.dona))

        #expect(!removeu)
        #expect(modelo.erro == ConviteDaViagem.fraseSemConexao)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia)])
        #expect(ciclo.membros?.count == 3)
    }

    /// Mesmo quando Ana já tinha saído (404 no `DELETE`), era a última
    /// convidada visível nesta tela: o dono fica com a explicação.
    @Test func removerOUltimoConvidadoComQuatrocentosEQuatroMostraSoVoce() async throws {
        let anaConvidada = "conta-ana-convidada"
        let antes = JSONLivre.lista([
            Self.membro(anaConvidada, "ana", "convidado", "2026-12-19T09:00:00+00:00"),
            Self.membro(Self.dona, "dona", "dono", nil),
        ])
        let ciclo = try viagem(papel: .dono, membros: antes, userId: Self.dona)
        let vm = ciclosVM(conta: Self.dona)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        api.falharRemocao(com: APIError.serverError(message: "Participante não encontrado", requestId: "r1", statusCode: 404))
        let depois = JSONLivre.lista([Self.membro(Self.dona, "dona", "dono", nil)])
        api.responderViagem { Self.viagemRelida(membros: depois) }
        let modelo = participantes(api)

        let removeu = await modelo.remover(membroId: anaConvidada, de: ciclo, ciclos: vm)

        #expect(removeu)
        #expect(modelo.erro == nil)
        #expect(modelo.ficouSozinho)
        #expect(ciclo.membros?.map(\.id) == [Self.dona])
        let lista = MembrosNaTela.lista(membros: ciclo.membros, papelDeQuemVe: .dono,
                                        userIdLogado: Self.dona, ficouSozinho: modelo.ficouSozinho)
        #expect(lista.linhas.map(\.id) == [Self.dona])
        #expect(lista.aviso == "Só você está nesta viagem.")
    }

    @Test func confirmacaoDoRemover() {
        #expect(MembrosNaTela.tituloRemover("bia") == "Remover bia da viagem?")
        #expect(MembrosNaTela.mensagemRemover == "Os gastos que a pessoa lançou ficam nela.")
    }

    /// O dono tira a única convidada: a tela já aberta fica com o dono e a
    /// explicação, e o resumo da viagem volta a ser o de uma viagem só sua.
    @Test func removerOUltimoConvidadoMostraSoVoceECartaoSemCompartilhada() async throws {
        let donoEBia = JSONLivre.lista([
            Self.membro(Self.bia, "bia", "convidado", "2026-12-20T09:00:00+00:00"),
            Self.membro(Self.dona, "ana", "dono", nil),
        ])
        let ciclo = try viagem(papel: .dono, membros: donoEBia, userId: Self.dona)
        let vm = ciclosVM(conta: Self.dona)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        let depois = JSONLivre.lista([Self.membro(Self.dona, "ana", "dono", nil)])
        api.responderViagem { Self.viagemRelida(membros: depois) }
        let modelo = participantes(api)
        let calendario = Calendar(identifier: .gregorian)

        let antes = MembrosNaTela.lista(membros: ciclo.membros, papelDeQuemVe: .dono, userIdLogado: Self.dona)
        #expect(antes.linhas.count == 2)
        #expect(antes.aviso == nil)
        #expect(ViagemObservada(ciclo: ciclo, calendario: calendario).pessoas == 2)

        let removeu = await modelo.remover(membroId: Self.bia, de: ciclo, ciclos: vm)

        #expect(removeu)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia), .viagem(cicloId: 7)])
        #expect(ciclo.membros?.map(\.id) == [Self.dona])
        #expect(modelo.ficouSozinho)
        let lista = MembrosNaTela.lista(membros: ciclo.membros, papelDeQuemVe: .dono,
                                        userIdLogado: Self.dona, ficouSozinho: modelo.ficouSozinho)
        #expect(lista.linhas.map(\.id) == [Self.dona])
        #expect(lista.linhas.first?.ehVoce == true)
        #expect(lista.aviso == "Só você está nesta viagem.")
        let observada = ViagemObservada(ciclo: ciclo, calendario: calendario)
        #expect(observada.pessoas == nil)
        #expect(MembrosNaTela.textoDoCartao(pessoas: observada.pessoas) == nil)
    }

    /// O servidor manda `[dono]` inclusive numa viagem que nunca foi
    /// compartilhada. Sem a remoção ter acontecido nesta sessão da tela, a
    /// frase não aparece.
    @Test func soODonoForaDaSessaoDaRemocaoNaoMostraSoVoce() {
        let lista = MembrosNaTela.lista(membros: membros(Self.soODono), papelDeQuemVe: .dono,
                                        userIdLogado: Self.dona)

        #expect(lista.linhas.isEmpty)
        #expect(lista.aviso == nil)
    }

    // MARK: Sair

    @Test func convidadoSaiEAViagemSomeDoAparelho() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let avisos = CaixaDeAvisosEmMemoria()
        let vm = ciclosVM(conta: Self.bia, avisos: avisos)
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        let api = FakeConviteAPI()
        let modelo = participantes(api)

        let resultado = await modelo.sair(de: ciclo, ciclos: vm)

        #expect(resultado == .saiu)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia)])
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).isEmpty)
        #expect(vm.allCiclos.isEmpty)
        // Foi a pessoa quem saiu: sem o aviso "Você não participa mais".
        #expect(avisos.avisos(de: Self.bia).isEmpty)
        #expect(MembrosNaTela.mensagemSair == "Você deixa de ver esta viagem. Os gastos que você lançou ficam nela.")
    }

    @Test func sairSemInternetNaoChamaOServidor() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let vm = ciclosVM(conta: Self.bia)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        let modelo = participantes(api, conectado: false)

        let resultado = await modelo.sair(de: ciclo, ciclos: vm)

        #expect(resultado == .naoSaiu)
        #expect(modelo.erro == "Precisa de conexão.")
        #expect(api.chamadas.isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)
    }

    @Test func donoNuncaSai() async throws {
        let ciclo = try viagem(papel: .dono, membros: Self.membrosTres, userId: Self.dona)
        let api = FakeConviteAPI()
        let modelo = participantes(api)

        let resultado = await modelo.sair(de: ciclo, ciclos: ciclosVM(conta: Self.dona))

        #expect(resultado == .naoSaiu)
        #expect(api.chamadas.isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)
    }

    /// Gasto lançado aqui que ainda não subiu: o envio é tentado antes; se
    /// continuar pendente, a tela pergunta antes de sair (e só então sai).
    @Test func sairComGastoNaoEnviadoPerguntaAntes() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let dia = DiaSoftex(dia: DiaCivil.de("2026-07-01"), saldo: 88)
        dia.backendId = 70
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo
        let pendente = GastosDia(valor: 12, titulo: "Água", categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(pendente)
        try ctx.save()
        let vm = ciclosVM(conta: Self.bia)
        var envios = 0
        vm.sincronizarAntesDeSair = { envios += 1 }
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        let modelo = participantes(api)

        let primeira = await modelo.sair(de: ciclo, ciclos: vm)

        #expect(primeira == .pendencias(1))
        #expect(envios == 1)
        #expect(api.chamadas.isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)

        let segunda = await modelo.sair(de: ciclo, ciclos: vm, aceitarPendencias: true)

        #expect(segunda == .saiu)
        #expect(api.chamadas == [.remover(cicloId: 7, userId: Self.bia)])
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).isEmpty)
        #expect(MembrosNaTela.mensagemPendenciasAoSair(1)
                == "1 alteração desta viagem ainda não foi enviada e se perde ao sair.")
    }

    /// 404 da API: a conta já não participava. Sai do aparelho do mesmo jeito.
    @Test func sairComQuatrocentosEQuatroTiraAViagem() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let vm = ciclosVM(conta: Self.bia)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        api.falhar(com: APIError.serverError(message: "Não encontrado", requestId: "r1", statusCode: 404))
        let modelo = participantes(api)

        let resultado = await modelo.sair(de: ciclo, ciclos: vm)

        #expect(resultado == .saiu)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).isEmpty)
    }

    @Test func sairComFalhaDeRedeFicaNaViagem() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let vm = ciclosVM(conta: Self.bia)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        api.falhar(com: URLError(.notConnectedToInternet))
        let modelo = participantes(api)

        let resultado = await modelo.sair(de: ciclo, ciclos: vm)

        #expect(resultado == .naoSaiu)
        #expect(modelo.erro == ConviteDaViagem.fraseSemConexao)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)
    }

    /// Referência da frase: uma falha comum do `DELETE` da saída usa a frase
    /// inesperada já conhecida da tela.
    @Test func sairComFalhaComumDoDeleteUsaFraseInesperada() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let vm = ciclosVM(conta: Self.bia)
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        api.falhar(com: APIError.serverError(message: "erro interno", requestId: "r1", statusCode: 500))
        let modelo = participantes(api)

        let resultado = await modelo.sair(de: ciclo, ciclos: vm)

        #expect(resultado == .naoSaiu)
        #expect(modelo.erro == "Não foi possível concluir agora. Tente de novo.")
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)
    }

    /// Sessão sendo encerrada (ou usuário ainda não lido): sem id não há
    /// como montar o `DELETE`; a saída falha visível, sem rede e sem tirar a
    /// viagem do aparelho.
    @Test func sairComIdDaContaNuloMostraErroSemChamarNemTirar() async throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let vm = ciclosVM(conta: Self.bia)
        vm.lerUsuario = { nil }
        vm.allCiclos = [ciclo]
        let api = FakeConviteAPI()
        let modelo = participantes(api)

        let resultado = await modelo.sair(de: ciclo, ciclos: vm)

        #expect(resultado == .naoSaiu)
        #expect(modelo.erro == "Não foi possível concluir agora. Tente de novo.")
        #expect(api.chamadas.isEmpty)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)
        #expect(vm.allCiclos.map(\.id) == [ciclo.id])
    }

    // MARK: "Lançado por"

    @Test func lancadoPorOutraPessoa() {
        #expect(MembrosNaTela.textoLancadoPor(lancadoPor: Self.caio, membros: membros(Self.membrosTres),
                                              userIdLogado: Self.bia) == "Lançado por caio")
    }

    @Test func lancadoPorVoce() {
        #expect(MembrosNaTela.textoLancadoPor(lancadoPor: Self.bia, membros: membros(Self.membrosTres),
                                              userIdLogado: Self.bia) == "Lançado por você")
    }

    @Test func semLancadoPorNaoMostraNada() {
        #expect(MembrosNaTela.textoLancadoPor(lancadoPor: nil, membros: membros(Self.membrosTres),
                                              userIdLogado: Self.bia) == nil)
        #expect(MembrosNaTela.textoLancadoPor(lancadoPor: "", membros: membros(Self.membrosTres),
                                              userIdLogado: Self.bia) == nil)
        // Quem saiu continua no gasto, mas não está mais nos membros.
        #expect(MembrosNaTela.textoLancadoPor(lancadoPor: "conta-que-saiu", membros: membros(Self.membrosTres),
                                              userIdLogado: Self.bia) == nil)
    }

    @Test func viagemSoDoDonoNaoGanhaLancadoPor() {
        #expect(MembrosNaTela.textoLancadoPor(lancadoPor: Self.dona, membros: membros(Self.soODono),
                                              userIdLogado: Self.dona) == nil)
        #expect(MembrosNaTela.textoLancadoPor(lancadoPor: Self.dona, membros: nil,
                                              userIdLogado: Self.dona) == nil)
    }

    // MARK: Cartão da lista

    @Test func cartaoDaViagemCompartilhada() throws {
        let compartilhada = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let calendario = Calendar(identifier: .gregorian)

        let observada = ViagemObservada(ciclo: compartilhada, calendario: calendario)

        #expect(observada.pessoas == 3)
        #expect(MembrosNaTela.textoDoCartao(pessoas: observada.pessoas) == "Compartilhada · 3 pessoas")
    }

    @Test func cartaoDaViagemSoDoDonoNaoMuda() throws {
        let soDono = try viagem(papel: .dono, membros: Self.soODono, userId: Self.dona)
        let antiga = CicloSoftex(valor_total: 1, gasto_total: 0, periodo: "", diaria: 1, titulo: "Recife")
        let calendario = Calendar(identifier: .gregorian)

        for ciclo in [soDono, antiga] {
            let observada = ViagemObservada(ciclo: ciclo, calendario: calendario)
            #expect(observada.pessoas == nil)
            #expect(MembrosNaTela.textoDoCartao(pessoas: observada.pessoas) == nil)
        }
    }

    // MARK: "A reembolsar" soma só os gastos lançados por mim

    @Test func aReembolsarSomaSoOsMeus() throws {
        let ciclo = try viagem(papel: .convidado, membros: Self.membrosTres, userId: Self.bia)
        let dia = DiaSoftex(dia: DiaCivil.de("2026-07-01"), saldo: 0)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let lancados: [(Decimal, String?, Int?)] = [(30, Self.dona, 301), (20, Self.bia, 302), (10, nil, nil)]
        for (valor, quem, backendId) in lancados {
            let gasto = GastosDia(valor: valor, titulo: "Gasto", categoria: .OUTROS, dia: dia)
            gasto.pagoPor = QuemPagou.proprio.rawValue
            gasto.lancadoPor = quem
            gasto.backendId = backendId
            ctx.insert(gasto)
        }
        try ctx.save()

        // Bia (convidada) vê os R$ 20 que lançou mais os R$ 10 ainda não
        // enviados deste aparelho; os R$ 30 da dona ficam fora.
        #expect(ReembolsoDaViagem.total(de: ciclo) == 30)
    }
}
