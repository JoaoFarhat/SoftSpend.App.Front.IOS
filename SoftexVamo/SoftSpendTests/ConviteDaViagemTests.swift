import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Telas do convite da viagem compartilhada (`ConvidarViewModel`,
/// `EntrarComCodigoViewModel`, `ConviteDaViagem`): gerar e cancelar o
/// código (que nunca é gravado), normalizar o texto digitado, entrar com
/// sucesso (a viagem aparece com os gastos), as frases de cada erro, o 403
/// de assinatura abrindo os planos e o "Convidar" só para o dono.
@MainActor
struct ConviteDaViagemTests {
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

    static let conta = "conta-convidada"

    func assinatura() -> AssinaturaViewModel {
        AssinaturaViewModel(loja: FakeLojaAssinatura(), api: FakeAssinaturaAPI(),
                            usuarioLogado: { Self.conta }, sincronizar: {})
    }

    func convidar(_ api: FakeConviteAPI, conectado: Bool = true,
                  assinatura: AssinaturaViewModel? = nil) -> ConvidarViewModel {
        ConvidarViewModel(api: api, estaConectado: { conectado }, assinatura: assinatura ?? self.assinatura())
    }

    /// Viagem local lida pela abertura do "Convidar" (dono, já no servidor,
    /// salvo quando o teste manda o contrário).
    func guardarViagemConvite(backendId: Int? = 7,
                              papel: PapelNaViagem = .dono) throws -> CicloSoftex {
        let viagem = CicloSoftex(userId: Self.conta, valor_total: 300, gasto_total: 0,
                                 periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: [])
        viagem.backendId = backendId
        viagem.papel = papel.rawValue
        ctx.insert(viagem)
        try ctx.save()
        return viagem
    }

    func abrir(_ vm: ConvidarViewModel, viagem: CicloSoftex) {
        vm.abrir {
            try CiclosLocais.comIdOuErro(id: viagem.id, em: ctx)
        }
    }

    func convidarAberto(_ api: FakeConviteAPI, backendId: Int? = 7,
                        papel: PapelNaViagem = .dono, conectado: Bool = true,
                        assinatura: AssinaturaViewModel? = nil) throws -> ConvidarViewModel {
        let vm = convidar(api, conectado: conectado, assinatura: assinatura)
        abrir(vm, viagem: try guardarViagemConvite(backendId: backendId, papel: papel))
        return vm
    }

    func entrar(_ api: FakeConviteAPI, conectado: Bool = true,
                assinatura: AssinaturaViewModel? = nil) -> EntrarComCodigoViewModel {
        EntrarComCodigoViewModel(api: api, estaConectado: { conectado }, assinatura: assinatura ?? self.assinatura())
    }

    func ciclosVM(dias: [Int: [DiaSoftex]] = [:]) -> (CiclosViewModel, FakeListasAPI) {
        let listas = FakeListasAPI(paginas: [], diasPorCiclo: dias)
        let vm = CiclosViewModel(api: listas, estaConectado: { true }, soEmMemoria: { nil }, observarRede: false)
        let usuario = UserModel(id: Self.conta, nome: "Bia", username: "bia", email: "bia@teste.com")
        vm.lerUsuario = { usuario }
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        return (vm, listas)
    }

    /// A viagem como o `POST /convites/aceitar` devolve.
    nonisolated static func viagemDoAceite(_ id: Int = 7, papel: String = "convidado") -> CicloSoftex {
        CicloSoftex(from: CicloResponse(
            id: id, clientId: "client-\(id)", valor_total: 300, gasto_total: 35,
            periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: nil,
            moeda: "BRL", participantes: .ausente, papel: papel, membros: .ausente
        ))
    }

    func diaComGastos() -> DiaSoftex {
        func gasto(_ id: Int, _ valor: Decimal) -> GastosDiaResponse {
            GastosDiaResponse(
                id: id, clientId: "gasto-\(id)", dia_id: 71, valor: valor, titulo: "Gasto \(id)",
                categoria: .ALIMENTACAO, comprovante_url: nil, openFinanceStatus: nil, openFinanceMatch: nil,
                lancado_por: CampoDaResposta("conta-dona")
            )
        }
        return DiaSoftex(from: DiaSoftexResponse(
            id: 71, clientId: "dia-71", data: DiaCivil.de("2026-07-01").meiaNoiteUTC,
            dataLocal: "2026-07-01", saldo: 65, gastos: [gasto(81, 20), gasto(82, 15)]
        ))
    }

    func erroServidor(_ codigo: String, _ status: Int) -> APIError {
        .serverError(message: codigo, requestId: "r1", statusCode: status)
    }

    // MARK: Gerar

    private enum ErroLeituraConvite: Error {
        case falhou
    }

    /// Abrir a tela não gera código: um código já enviado continua valendo
    /// até a pessoa pedir outro.
    @Test func abrirNaoChamaAGeracao() throws {
        let api = FakeConviteAPI(codigos: ["AAAA1111"])

        let vm = try convidarAberto(api)

        #expect(api.chamadas.isEmpty)
        #expect(vm.codigo == nil)
        #expect(!vm.ocupado)
        #expect(vm.erro == nil)
    }

    @Test func gerarCodigoChamaUmaVezEPoeOCodigo() async throws {
        let api = FakeConviteAPI(codigos: ["AAAA1111"])
        let vm = try convidarAberto(api)

        await vm.gerar()

        #expect(api.chamadas == [.gerar(cicloId: 7)])
        #expect(vm.codigo == "AAAA1111")
        #expect(vm.erro == nil)
    }

    @Test func gerarMostraOCodigoSemGravarEmDisco() async throws {
        // Código único, para a busca no disco não achar outro texto igual.
        let codigo = "Q" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(7))
        let api = FakeConviteAPI(codigos: [codigo])
        let vm = try convidarAberto(api)

        await vm.gerar()

        #expect(vm.codigo == codigo)
        #expect(vm.expiraEm == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(vm.erro == nil)
        #expect(api.chamadas == [.gerar(cicloId: 7)])

        // Nada no UserDefaults…
        let valores = UserDefaults.standard.dictionaryRepresentation().values.map { "\($0)" }
        #expect(!valores.contains { $0.contains(codigo) })
        // …nem em arquivo do app (Application Support, Documents, Caches, Preferences).
        #expect(try !arquivosDoAppContem(codigo))
    }

    /// Procura o texto em todo arquivo pequeno das pastas do app.
    private func arquivosDoAppContem(_ texto: String) throws -> Bool {
        let fm = FileManager.default
        let pastas: [URL] = [
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            fm.urls(for: .documentDirectory, in: .userDomainMask).first,
            fm.urls(for: .cachesDirectory, in: .userDomainMask).first,
            fm.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Preferences"),
        ].compactMap { $0 }
        let alvo = Data(texto.utf8)
        for pasta in pastas {
            guard let itens = fm.enumerator(at: pasta, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in itens {
                let valores = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard valores?.isRegularFile == true, (valores?.fileSize ?? 0) < 20_000_000,
                      let dados = try? Data(contentsOf: url) else { continue }
                if dados.range(of: alvo) != nil { return true }
            }
        }
        return false
    }

    @Test func gerarOutroTrocaOCodigo() async throws {
        let api = FakeConviteAPI(codigos: ["AAAA1111", "BBBB2222"])
        let vm = try convidarAberto(api)

        await vm.gerar()
        await vm.gerar()

        #expect(vm.codigo == "BBBB2222")
        #expect(api.chamadas == [.gerar(cicloId: 7), .gerar(cicloId: 7)])
        #expect(ConviteDaViagem.fraseNovoCodigoCancela == "Gerar um novo código cancela o anterior.")
    }

    @Test func viagemNaoSincronizadaNaoChamaServidor() async throws {
        let api = FakeConviteAPI()
        let vm = try convidarAberto(api, backendId: nil)

        #expect(vm.codigo == nil)
        #expect(vm.erro == ConviteDaViagem.fraseViagemNaoEnviada)
        #expect(api.chamadas.isEmpty)

        await vm.gerar()

        #expect(vm.codigo == nil)
        #expect(vm.erro == ConviteDaViagem.fraseViagemNaoEnviada)
        #expect(api.chamadas.isEmpty)
    }

    /// O envio terminou com a tela aberta: o próximo "Gerar código" relê a
    /// viagem e usa o id que chegou, sem a pessoa sair e voltar.
    @Test func gerarReleAViagemQuandoOEnvioTermina() async throws {
        let api = FakeConviteAPI(codigos: ["AAAA1111"])
        let viagem = try guardarViagemConvite(backendId: nil)
        let vm = convidar(api)
        abrir(vm, viagem: viagem)

        await vm.gerar()

        #expect(vm.erro == ConviteDaViagem.fraseViagemNaoEnviada)
        #expect(api.chamadas.isEmpty)

        viagem.backendId = 7
        try ctx.save()
        await vm.gerar()

        #expect(api.chamadas == [.gerar(cicloId: 7)])
        #expect(vm.codigo == "AAAA1111")
        #expect(vm.erro == nil)
    }

    /// A releitura confere o papel de novo: se a viagem virou de convidado,
    /// o POST não sai.
    @Test func viagemQueViraDeConvidadoAntesDoGerarNaoChamaServidor() async throws {
        let api = FakeConviteAPI()
        let viagem = try guardarViagemConvite(backendId: nil)
        let vm = convidar(api)
        abrir(vm, viagem: viagem)

        viagem.backendId = 7
        viagem.papel = PapelNaViagem.convidado.rawValue
        try ctx.save()
        await vm.gerar()

        #expect(api.chamadas.isEmpty)
        #expect(vm.codigo == nil)
        #expect(vm.erro == AvisoDaViagem.fraseSoODono)
    }

    @Test func falhaNaReleituraMostraErroDeLeituraSemChamarServidor() async throws {
        let api = FakeConviteAPI()
        let viagem = try guardarViagemConvite(backendId: nil)
        let vm = convidar(api)
        var falhar = false
        vm.abrir {
            if falhar { throw ErroLeituraConvite.falhou }
            return try CiclosLocais.comIdOuErro(id: viagem.id, em: ctx)
        }

        #expect(vm.erro == ConviteDaViagem.fraseViagemNaoEnviada)

        falhar = true
        await vm.gerar()

        #expect(vm.erro == FrasesDeErroLocal.leitura)
        #expect(api.chamadas.isEmpty)
    }

    @Test func viagemDeConvidadoNaoChamaServidor() async throws {
        let api = FakeConviteAPI()
        let vm = try convidarAberto(api, papel: .convidado)

        #expect(vm.codigo == nil)
        #expect(vm.erro == AvisoDaViagem.fraseSoODono)
        #expect(api.chamadas.isEmpty)

        await vm.gerar()

        #expect(vm.codigo == nil)
        #expect(vm.erro == AvisoDaViagem.fraseSoODono)
        #expect(api.chamadas.isEmpty)
    }

    @Test func falhaDeLeituraNaoChamaServidor() async {
        let api = FakeConviteAPI()
        let vm = convidar(api)

        vm.abrir(buscarCiclo: { () throws -> CicloSoftex? in
            throw ErroLeituraConvite.falhou
        })

        #expect(vm.codigo == nil)
        #expect(vm.erro == FrasesDeErroLocal.leitura)
        #expect(api.chamadas.isEmpty)

        await vm.gerar()

        #expect(vm.codigo == nil)
        #expect(vm.erro == FrasesDeErroLocal.leitura)
        #expect(api.chamadas.isEmpty)
    }

    @Test func gerarSemInternetNaoEnfileira() async throws {
        let api = FakeConviteAPI()
        let vm = try convidarAberto(api, conectado: false)

        await vm.gerar()

        #expect(vm.erro == "Sem conexão. Tente de novo quando voltar.")
        #expect(api.chamadas.isEmpty)
    }

    @Test func gerarSemAssinaturaAbreOsPlanos() async throws {
        let api = FakeConviteAPI()
        api.falhar(com: erroServidor("subscription_required", 403))
        let planos = assinatura()
        let vm = try convidarAberto(api, assinatura: planos)

        await vm.gerar()

        #expect(planos.planosAbertos)
        #expect(vm.erro == nil)
        #expect(vm.codigo == nil)
    }

    @Test func gerarComLimiteMostraAFraseDeLimite() async throws {
        let api = FakeConviteAPI()
        api.falhar(com: erroServidor("Rate limit exceeded", 429))
        let vm = try convidarAberto(api)

        await vm.gerar()

        #expect(vm.erro == RedefinirSenhaViewModel.Texto.muitasTentativas)
    }

    // MARK: Cancelar

    @Test func cancelarApagaOCodigoDaTela() async throws {
        let api = FakeConviteAPI()
        let vm = try convidarAberto(api)
        await vm.gerar()

        await vm.cancelar()

        #expect(vm.codigo == nil)
        #expect(vm.expiraEm == nil)
        #expect(vm.cancelado)
        #expect(vm.erro == nil)
        #expect(api.chamadas == [.gerar(cicloId: 7), .cancelar(cicloId: 7)])
    }

    @Test func cancelarSemInternetMantemOCodigo() async throws {
        let api = FakeConviteAPI()
        var conectado = true
        let vm = ConvidarViewModel(api: api, estaConectado: { conectado }, assinatura: assinatura())
        abrir(vm, viagem: try guardarViagemConvite())
        await vm.gerar()
        conectado = false

        await vm.cancelar()

        #expect(vm.codigo == "ABCD2345")
        #expect(!vm.cancelado)
        #expect(vm.erro == ConviteDaViagem.fraseSemConexao)
        #expect(api.chamadas == [.gerar(cicloId: 7)])
    }

    // MARK: Normalizar o texto digitado

    @Test func normalizaMinusculasEEspacos() {
        #expect(ConviteDaViagem.normalizar("abcd1234") == "ABCD1234")
        #expect(ConviteDaViagem.normalizar(" ab cd 12 34 ") == "ABCD1234")
        #expect(ConviteDaViagem.normalizar("ab\tcd\n1234") == "ABCD1234")
        #expect(ConviteDaViagem.normalizar("abcd12345678") == "ABCD1234")
        #expect(ConviteDaViagem.normalizar("") == "")
    }

    @Test func mensagemDeCompartilharViraSoOCodigo() {
        let mensagem = ConviteDaViagem.textoParaCompartilhar("ABCD2345")
        #expect(ConviteDaViagem.normalizar(mensagem) == "ABCD2345")
    }

    @Test func codigoDepoisDeDoisPontosAceitaHifenNoMeio() {
        #expect(ConviteDaViagem.normalizar("Código: abcd-2345") == "ABCD2345")
        #expect(ConviteDaViagem.normalizar("CÓDIGO: abcd-2345") == "ABCD2345")
        #expect(ConviteDaViagem.normalizar("codigo abcd2345") == "ABCD2345")
        #expect(ConviteDaViagem.normalizar("código:abcd2345") == "ABCD2345")
    }

    @Test func mensagemColadaDepoisDeDigitadoViraSoOCodigo() {
        let mensagem = "AB" + ConviteDaViagem.textoParaCompartilhar("ABCD2345")
        #expect(ConviteDaViagem.normalizar(mensagem) == "ABCD2345")
    }

    @Test func soEntraComOitoCaracteres() {
        let vm = entrar(FakeConviteAPI())

        vm.editar("abc d12")
        #expect(vm.codigo == "ABCD12")
        #expect(!vm.podeEntrar)

        vm.editar("abc d1234")
        #expect(vm.codigo == "ABCD1234")
        #expect(vm.podeEntrar)
    }

    // MARK: Entrar

    @Test func entrarComSucessoAViagemApareceComOsGastos() async throws {
        let api = FakeConviteAPI(viagemDoAceite: { Self.viagemDoAceite(7) })
        let (ciclos, listas) = ciclosVM(dias: [7: [diaComGastos()]])
        let vm = entrar(api)
        vm.editar(" abcd 1234 ")

        let id = await vm.entrar { try await ciclos.receberViagemDoConvite($0) }

        let viagem = try #require(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        #expect(id == viagem.id)
        #expect(api.chamadas == [.aceitar(codigo: "ABCD1234")])
        #expect(vm.erro == nil)
        #expect(vm.codigo == "")
        #expect(viagem.backendId == 7)
        #expect(viagem.userId == Self.conta)
        #expect(viagem.ehConvidado)
        // Na lista e já com os gastos (a viagem foi relida).
        #expect(ciclos.ciclo(id: viagem.id) != nil)
        #expect(listas.diasBuscados == [7])
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(Set(gastos.compactMap(\.backendId)) == [81, 82])
        #expect(gastos.allSatisfy { $0.dia?.ciclo?.id == viagem.id })
    }

    @Test func entrarColandoAMensagemDoCompartilharMandaSoOCodigo() async throws {
        let api = FakeConviteAPI(viagemDoAceite: { Self.viagemDoAceite(7) })
        let (ciclos, _) = ciclosVM()
        let vm = entrar(api)
        vm.editar("AB")
        vm.editar("AB" + ConviteDaViagem.textoParaCompartilhar("ABCD2345"))
        #expect(vm.codigo == "ABCD2345")

        let id = await vm.entrar { try await ciclos.receberViagemDoConvite($0) }

        #expect(id != nil)
        #expect(api.chamadas == [.aceitar(codigo: "ABCD2345")])
        #expect(vm.erro == nil)
    }

    /// Quem já participa (ou é o dono) recebe a viagem (200): abre a mesma
    /// viagem do aparelho, sem erro e sem duplicar.
    @Test func jaParticipaAbreAViagemSemErro() async throws {
        let local = CicloSoftex(userId: Self.conta, valor_total: 300, gasto_total: 0,
                                periodo: "01/07 - 03/07", diaria: 100, titulo: "Lisboa", dias: [])
        local.backendId = 7
        local.syncStatus = .synced
        ctx.insert(local)
        try ctx.save()
        let api = FakeConviteAPI(viagemDoAceite: { Self.viagemDoAceite(7, papel: "dono") })
        let (ciclos, _) = ciclosVM()
        let vm = entrar(api)
        vm.editar("ABCD1234")

        let id = await vm.entrar { try await ciclos.receberViagemDoConvite($0) }

        #expect(id == local.id)
        #expect(vm.erro == nil)
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).count == 1)
        #expect(local.papelNaViagem == .dono)
    }

    @Test(arguments: [
        ("invalid_invite_code", 400, "Código inválido, vencido ou já usado."),
        ("trip_full", 409, "Esta viagem já tem 5 convidados."),
        ("Rate limit exceeded", 429, "Muitas tentativas. Tente de novo em instantes."),
    ])
    func cadaErroComAFraseCerta(codigo: String, status: Int, frase: String) async {
        let api = FakeConviteAPI()
        api.falhar(com: erroServidor(codigo, status))
        let planos = assinatura()
        let vm = entrar(api, assinatura: planos)
        vm.editar("ABCD1234")

        let id = await vm.entrar { _ in Issue.record("não devia gravar"); throw CancellationError() }

        #expect(id == nil)
        #expect(vm.erro == frase)
        #expect(!planos.planosAbertos)
        #expect(vm.codigo == "ABCD1234")
    }

    @Test func entrarSemInternetNaoChamaAAPI() async {
        let api = FakeConviteAPI()
        let vm = entrar(api, conectado: false)
        vm.editar("ABCD1234")

        let id = await vm.entrar { _ in Issue.record("não devia gravar"); throw CancellationError() }

        #expect(id == nil)
        #expect(vm.erro == "Sem conexão. Tente de novo quando voltar.")
        #expect(api.chamadas.isEmpty)
    }

    @Test func redeCaindoNoMeioViraSemConexao() async {
        let api = FakeConviteAPI()
        api.falhar(com: URLError(.notConnectedToInternet))
        let vm = entrar(api)
        vm.editar("ABCD1234")

        _ = await vm.entrar { _ in Issue.record("não devia gravar"); throw CancellationError() }

        #expect(vm.erro == ConviteDaViagem.fraseSemConexao)
    }

    @Test func entrarSemAssinaturaAbreOsPlanos() async {
        let api = FakeConviteAPI()
        api.falhar(com: erroServidor("subscription_required", 403))
        let planos = assinatura()
        let vm = entrar(api, assinatura: planos)
        vm.editar("ABCD1234")

        let id = await vm.entrar { _ in Issue.record("não devia gravar"); throw CancellationError() }

        #expect(id == nil)
        #expect(planos.planosAbertos)
        #expect(vm.erro == nil)
    }

    @Test func fraseDeLimiteEAQueOAppJaUsa() {
        #expect(ConviteDaViagem.fraseLimite == RedefinirSenhaViewModel.Texto.muitasTentativas)
    }

    /// Sem código, o aviso e o botão usam só os textos que já existiam; o
    /// rótulo do botão é também o `accessibilityLabel` na tela.
    @Test func avisoEBotaoGerarCodigoReusamOsTextosExistentes() {
        #expect(ConviteDaViagem.fraseNovoCodigoCancela == "Gerar um novo código cancela o anterior.")
        #expect(ConviteDaViagem.rotuloGerarCodigo == "Gerar código")
    }

    // MARK: Quem vê o "Convidar"

    @Test func soODonoVeOConvidar() {
        let dono = Self.viagemDoAceite(7, papel: "dono")
        let convidado = Self.viagemDoAceite(8, papel: "convidado")
        let antiga = CicloSoftex(valor_total: 1, gasto_total: 0, periodo: "", diaria: 1, titulo: "Recife")
        let apagada = Self.viagemDoAceite(9, papel: "dono")
        apagada.deletadoEm = .now

        #expect(ConviteDaViagem.podeConvidar(dono))
        #expect(!ConviteDaViagem.podeConvidar(convidado))
        #expect(ConviteDaViagem.podeConvidar(antiga)) // sem papel gravado = dono
        #expect(!ConviteDaViagem.podeConvidar(apagada))
        #expect(!ConviteDaViagem.podeConvidar(nil))
    }

    @Test func textoDoCompartilhar() {
        #expect(ConviteDaViagem.textoParaCompartilhar("ABCD1234")
                == "Entre na minha viagem no SoftSpend com o código ABCD1234. Vale por 7 dias.")
    }
}
