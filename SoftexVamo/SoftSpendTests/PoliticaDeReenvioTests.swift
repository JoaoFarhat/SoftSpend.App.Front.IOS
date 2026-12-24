import Testing
import Foundation
@testable import SoftSpend

/// Item mínimo que sobe (`Syncavel`), sem SwiftData.
nonisolated final class ItemDeReenvio: Syncavel {
    var tentativas: Int
    var proximaTentativaEm: Date?
    var syncStatus: SyncStatus
    var syncError: String?

    init(tentativas: Int = 2, proximaTentativaEm: Date? = Date(timeIntervalSince1970: 1), syncStatus: SyncStatus = .failed, syncError: String? = "antigo") {
        self.tentativas = tentativas
        self.proximaTentativaEm = proximaTentativaEm
        self.syncStatus = syncStatus
        self.syncError = syncError
    }
}

/// A tabela de casos da `PoliticaDeReenvio` — a mesma do Android
/// (`PoliticaDeReenvioTest.kt`), linha a linha: ver `docs/sync-em-partes.md`.
struct PoliticaDeReenvioTests {

    // MARK: Classificar o erro

    nonisolated struct CasoErro: Sendable, CustomTestStringConvertible {
        let nome: String
        let erro: any Error & Sendable
        /// Classe esperada; em `.falha`, a mensagem costuma ser a do próprio erro.
        let classe: ClasseDoErro
        let paraOSync: Bool
        /// Mensagem esperada quando não é mais a `localizedDescription` (transporte).
        let mensagem: String?

        init(nome: String, erro: any Error & Sendable, classe: ClasseDoErro, paraOSync: Bool, mensagem: String? = nil) {
            self.nome = nome
            self.erro = erro
            self.classe = classe
            self.paraOSync = paraOSync
            self.mensagem = mensagem
        }

        var testDescription: String { nome }
    }

    nonisolated static let casosErro: [CasoErro] = [
        CasoErro(nome: "token trancado", erro: APIError.chaveIndisponivel,
                 classe: .tokenTrancado, paraOSync: true),
        CasoErro(nome: "429 por minuto", erro: APIError.serverError(message: "Too Many Requests", requestId: "r1", statusCode: 429),
                 classe: .limitePorMinuto, paraOSync: true),
        CasoErro(nome: "429 por minuto sem request_id", erro: APIError.serverError(message: "Too Many Requests", requestId: "-", statusCode: 429),
                 classe: .limitePorMinuto, paraOSync: true),
        CasoErro(nome: "429 teto diário de IA", erro: APIError.serverError(message: APIError.codigoLimiteDiarioIA, requestId: "r1", statusCode: 429),
                 classe: .falha(""), paraOSync: false),
        CasoErro(nome: "403 sem assinatura", erro: APIError.serverError(message: APIError.codigoAssinaturaNecessaria, requestId: "r1", statusCode: 403),
                 classe: .assinaturaNecessaria, paraOSync: false),
        CasoErro(nome: "403 outro", erro: APIError.serverError(message: "forbidden", requestId: "r1", statusCode: 403),
                 classe: .semPermissao, paraOSync: false),
        CasoErro(nome: "403 só o dono", erro: APIError.serverError(message: "Só quem criou a viagem pode fazer isso", requestId: "r1", statusCode: 403),
                 classe: .semPermissao, paraOSync: false),
        CasoErro(nome: "403 sem request_id (proxy)", erro: APIError.serverError(message: "forbidden", requestId: "-", statusCode: 403),
                 classe: .falha(""), paraOSync: false),
        CasoErro(nome: "404 da API", erro: APIError.serverError(message: "Não encontrado", requestId: "r1", statusCode: 404),
                 classe: .naoEncontrado, paraOSync: false),
        CasoErro(nome: "404 de rota inexistente", erro: APIError.serverError(message: "Erro no servidor", requestId: "-", statusCode: 404),
                 classe: .falha(""), paraOSync: false),
        CasoErro(nome: "500", erro: APIError.serverError(message: "Falha", requestId: "r1", statusCode: 500),
                 classe: .falha(""), paraOSync: false),
        CasoErro(nome: "sem rede", erro: URLError(.notConnectedToInternet),
                 classe: .falha(""), paraOSync: false, mensagem: PoliticaDeReenvio.mensagemSemConexao),
    ]

    @Test(arguments: casosErro)
    func classificar(_ caso: CasoErro) {
        let classe = PoliticaDeReenvio.classificar(caso.erro)
        if case .falha = caso.classe {
            #expect(classe == .falha(caso.mensagem ?? caso.erro.localizedDescription))
        } else {
            #expect(classe == caso.classe)
        }
        #expect(classe.paraOSync == caso.paraOSync)
    }

    // MARK: Texto do syncError

    @Test func frasesDeErroSaoAsDoAndroid() {
        #expect(PoliticaDeReenvio.mensagemSemConexao == "Sem conexão com o servidor. O app tenta de novo sozinho.")
        #expect(PoliticaDeReenvio.mensagemGenericaDeEnvio == "Não foi possível enviar. O app tenta de novo sozinho.")
    }

    @Test func marcadorDo404DoPutEhODoAndroid() {
        #expect(PoliticaDeReenvio.erroGastoNaoEncontrado == "O gasto não foi encontrado no servidor")
    }

    @Test func erroDeTransporteViraFraseDeConexao() {
        let timeout = URLError(.timedOut)
        #expect(PoliticaDeReenvio.textoDaFalha(timeout) == PoliticaDeReenvio.mensagemSemConexao)
        #expect(PoliticaDeReenvio.classificar(timeout) == .falha(PoliticaDeReenvio.mensagemSemConexao))
        #expect(PoliticaDeReenvio.textoDaFalha(URLError(.notConnectedToInternet)) == PoliticaDeReenvio.mensagemSemConexao)
    }

    @Test func apiErrorComFraseMantemAPropriaFrase() {
        let erro = APIError.serverError(message: "Valor inválido", requestId: "r1", statusCode: 422)
        #expect(PoliticaDeReenvio.textoDaFalha(erro) == "Valor inválido")
        #expect(PoliticaDeReenvio.classificar(erro) == .falha("Valor inválido"))
    }

    @Test func erroSemFrasePropriaViraFraseGenerica() {
        let frase = PoliticaDeReenvio.mensagemGenericaDeEnvio
        let apiVazio = APIError.serverError(message: "", requestId: "r1", statusCode: 500)
        let decodificacao = DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: [], debugDescription: "faltou o campo valor")
        )
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: 134060, userInfo: [
            NSLocalizedDescriptionKey: "The data couldn't be read because it is missing."
        ])

        #expect(PoliticaDeReenvio.textoDaFalha(apiVazio) == frase)
        #expect(PoliticaDeReenvio.textoDaFalha(decodificacao) == frase)
        #expect(PoliticaDeReenvio.textoDaFalha(cocoa) == frase)
        #expect(PoliticaDeReenvio.classificar(apiVazio) == .falha(frase))
        #expect(PoliticaDeReenvio.classificar(decodificacao) == .falha(frase))
        #expect(PoliticaDeReenvio.classificar(cocoa) == .falha(frase))
    }

    @Test func frasesDeErroNaoSaoMarcadoresFixos() {
        let frases = [PoliticaDeReenvio.mensagemSemConexao, PoliticaDeReenvio.mensagemGenericaDeEnvio]
        let marcadores = [
            PoliticaDeReenvio.erroApagadoEmOutroAparelho,
            PoliticaDeReenvio.erroGastoNaoEncontrado,
            PoliticaDeReenvio.erroAssinaturaNecessaria,
            PoliticaDeReenvio.erroNotaNaoAbre,
            PoliticaDeReenvio.erroParouDeEnviar,
        ]

        for frase in frases {
            for marcador in marcadores {
                #expect(frase != marcador)
            }
        }
    }

    // MARK: Estado do item

    nonisolated struct CasoDesfecho: Sendable, CustomTestStringConvertible {
        let desfecho: Desfecho
        let status: SyncStatus
        let tentativas: Int
        let syncError: String?
        /// Segundos depois de `agora` (ou do `relogio`, na falha); `nil` = sem prazo.
        let espera: TimeInterval?
        let contaTentativa: Bool
        var testDescription: String { "\(desfecho)" }
    }

    /// Item de partida: `tentativas` 2, `.failed`, `syncError` "antigo".
    nonisolated static let casosDesfecho: [CasoDesfecho] = [
        CasoDesfecho(desfecho: .sucesso, status: .synced, tentativas: 0, syncError: nil, espera: nil, contaTentativa: false),
        CasoDesfecho(desfecho: .mudouDuranteEnvio, status: .pending, tentativas: 0, syncError: nil, espera: nil, contaTentativa: false),
        CasoDesfecho(desfecho: .falha("Falha simulada"), status: .failed, tentativas: 3, syncError: "Falha simulada", espera: 480, contaTentativa: true),
        CasoDesfecho(desfecho: .aguardandoLimite, status: .pending, tentativas: 2, syncError: nil, espera: 60, contaTentativa: false),
        CasoDesfecho(desfecho: .aguardandoDesbloqueio, status: .pending, tentativas: 2, syncError: nil, espera: 60, contaTentativa: false),
        CasoDesfecho(desfecho: .aguardandoAssinatura, status: .pending, tentativas: 2,
                     syncError: PoliticaDeReenvio.erroAssinaturaNecessaria, espera: nil, contaTentativa: false),
        // Viagem compartilhada: a alteração que só o dono pode fazer é
        // desfeita — volta a `.synced`, sem mensagem, sem prazo e sem
        // contar tentativa.
        CasoDesfecho(desfecho: .desfeito, status: .synced, tentativas: 2, syncError: nil, espera: nil, contaTentativa: false),
        CasoDesfecho(desfecho: .parouDeEnviar, status: .failed, tentativas: 3,
                     syncError: PoliticaDeReenvio.erroParouDeEnviar, espera: nil, contaTentativa: true),
    ]

    @Test(arguments: casosDesfecho)
    func aplicar(_ caso: CasoDesfecho) {
        let agora = Date(timeIntervalSince1970: 1_000_000)
        let relogio = Date(timeIntervalSince1970: 2_000_000)
        let item = ItemDeReenvio()

        PoliticaDeReenvio.aplicar(caso.desfecho, em: item, agora: agora, relogio: relogio)

        #expect(item.syncStatus == caso.status)
        #expect(item.tentativas == caso.tentativas)
        #expect(item.syncError == caso.syncError)
        #expect(caso.desfecho.contaTentativa == caso.contaTentativa)
        let base = caso.contaTentativa ? relogio : agora
        #expect(item.proximaTentativaEm == caso.espera.map { base.addingTimeInterval($0) })
    }

    // MARK: Espera crescente

    @Test(arguments: [(0, 60.0), (1, 120.0), (2, 240.0), (3, 480.0), (5, 1920.0), (6, 3600.0), (10, 3600.0)])
    func esperaCresceAteUmaHora(tentativas: Int, segundos: TimeInterval) {
        #expect(PoliticaDeReenvio.espera(tentativas: tentativas) == segundos)
    }

    @Test func deveTentarRespeitaAEsperaMenosComForcar() {
        let agora = Date(timeIntervalSince1970: 1_000_000)
        let semPrazo = ItemDeReenvio(proximaTentativaEm: nil)
        let vencido = ItemDeReenvio(proximaTentativaEm: agora)
        let futuro = ItemDeReenvio(proximaTentativaEm: agora.addingTimeInterval(1))

        #expect(PoliticaDeReenvio.deveTentar(semPrazo, agora: agora, forcar: false))
        #expect(PoliticaDeReenvio.deveTentar(vencido, agora: agora, forcar: false))
        #expect(!PoliticaDeReenvio.deveTentar(futuro, agora: agora, forcar: false))
        #expect(PoliticaDeReenvio.deveTentar(futuro, agora: agora, forcar: true))
    }

    // MARK: Freio "servidor fora" (P3)

    @Test func classificaTransporteE5xxComoFalhaDeServidorFora() {
        #expect(PoliticaDeReenvio.ehFalhaDeServidorOuTransporte(URLError(.timedOut)))
        #expect(PoliticaDeReenvio.ehFalhaDeServidorOuTransporte(URLError(.notConnectedToInternet)))
        #expect(PoliticaDeReenvio.ehFalhaDeServidorOuTransporte(
            APIError.serverError(message: "Indisponível", requestId: "r1", statusCode: 503)))
        #expect(!PoliticaDeReenvio.ehFalhaDeServidorOuTransporte(
            APIError.serverError(message: "Conteúdo recusado", requestId: "r1", statusCode: 422)))
        #expect(!PoliticaDeReenvio.ehFalhaDeServidorOuTransporte(
            APIError.serverError(message: "Não encontrado", requestId: "r1", statusCode: 404)))
        #expect(!PoliticaDeReenvio.ehFalhaDeServidorOuTransporte(APIError.unknown))
    }

    /// Transporte/5xx contam só uma vez por item; sucesso zera; 4xx não conta
    /// nem zera. Na terceira falha seguida de itens diferentes, o contador acusa.
    @Test func contadorDeServidorForaContaItensDiferentes() {
        let transporte = URLError(.timedOut)
        let indisponivel = APIError.serverError(message: "Indisponível", requestId: "r1", statusCode: 503)
        let conteudo = APIError.serverError(message: "Conteúdo recusado", requestId: "r1", statusCode: 422)
        let a = UUID()
        let b = UUID()
        let c = UUID()
        var contador = PoliticaDeReenvio.ContadorDeServidorFora()

        // O retorno de `registrarFalha` (mutating) vai para um `let` antes do
        // `#expect`: o macro não aceita chamada mutating direto na expressão.
        let primeira = contador.registrarFalha(transporte, no: .item(a))
        #expect(!primeira)
        #expect(contador.seguidas == 1)
        let recusa = contador.registrarFalha(conteudo, no: .item(b))
        #expect(!recusa)
        #expect(contador.seguidas == 1)
        // Repetir o mesmo item não aumenta a sequência.
        let repetida = contador.registrarFalha(transporte, no: .item(a))
        #expect(!repetida)
        #expect(contador.seguidas == 1)
        let segunda = contador.registrarFalha(transporte, no: .item(b))
        #expect(!segunda)
        #expect(contador.seguidas == 2)
        let terceira = contador.registrarFalha(indisponivel, no: .item(c))
        #expect(terceira)
        #expect(contador.seguidas == 3)
        #expect(contador.servidorFora)

        contador.registrarSucesso()
        #expect(contador.seguidas == 0)
        #expect(!contador.servidorFora)
        // Depois do sucesso, o mesmo item volta a contar em uma sequência nova.
        let nova = contador.registrarFalha(transporte, no: .item(a))
        #expect(!nova)
        #expect(contador.seguidas == 1)
    }

    /// O lote de dias é um alvo só: falhar inteiro conta 1, e repetir o mesmo
    /// lote não soma de novo.
    @Test func contadorDeServidorForaTrataLoteDeDiasComoUmaFalha() {
        var contador = PoliticaDeReenvio.ContadorDeServidorFora()
        let lote = PoliticaDeReenvio.AlvoDoEnvio.loteDias(cicloId: 10, ids: [UUID(), UUID(), UUID()])

        let primeira = contador.registrarFalha(URLError(.timedOut), no: lote)
        #expect(!primeira)
        #expect(contador.seguidas == 1)
        let repetida = contador.registrarFalha(URLError(.timedOut), no: lote)
        #expect(!repetida)
        #expect(contador.seguidas == 1)
    }

    // MARK: Erro de conteúdo para o gasto (P4)

    @Test func marcadorDoGastoParadoEhODoAndroid() {
        #expect(PoliticaDeReenvio.erroParouDeEnviar == "Não foi possível enviar este gasto")
        #expect(PoliticaDeReenvio.falhasParaPararGasto == 3)
    }

    /// Só `serverError` 400, 409, 413 e 422 é erro de conteúdo.
    @Test(arguments: [
        (400, true), (409, true), (413, true), (422, true),
        (401, false), (403, false), (404, false), (415, false), (429, false),
        (500, false), (503, false),
    ])
    func erroDeConteudoSoComOsQuatroStatus(status: Int, conteudo: Bool) {
        let erro = APIError.serverError(message: "x", requestId: "r1", statusCode: status)
        #expect(PoliticaDeReenvio.ehErroDeConteudo(erro) == conteudo)
    }

    @Test func outrosErrosNaoSaoDeConteudo() {
        #expect(!PoliticaDeReenvio.ehErroDeConteudo(URLError(.timedOut)))
        #expect(!PoliticaDeReenvio.ehErroDeConteudo(APIError.unknown))
        #expect(!PoliticaDeReenvio.ehErroDeConteudo(APIError.chaveIndisponivel))
        #expect(!PoliticaDeReenvio.ehErroDeConteudo(
            APIError.serverError(message: APIError.codigoLimiteDiarioIA, requestId: "r1", statusCode: 429)))
    }

    /// Falhas 1 e 2 de conteúdo são falha comum; a que leva a 3 para.
    /// Erro que não é de conteúdo nunca para; mudança no meio também não.
    @Test func desfechoDaFalhaDoGasto() {
        typealias P = PoliticaDeReenvio
        #expect(P.desfechoDaFalhaDoGasto(erroDeConteudo: true, tentativasAntes: 0, mensagem: "m") == .falha("m"))
        #expect(P.desfechoDaFalhaDoGasto(erroDeConteudo: true, tentativasAntes: 1, mensagem: "m") == .falha("m"))
        #expect(P.desfechoDaFalhaDoGasto(erroDeConteudo: true, tentativasAntes: 2, mensagem: "m") == .parouDeEnviar)
        // Já tinha 3 ou mais falhas de antes da versão: para no próximo erro de conteúdo.
        #expect(P.desfechoDaFalhaDoGasto(erroDeConteudo: true, tentativasAntes: 7, mensagem: "m") == .parouDeEnviar)
        #expect(P.desfechoDaFalhaDoGasto(erroDeConteudo: false, tentativasAntes: 9, mensagem: "m") == .falha("m"))
        #expect(P.desfechoDaFalhaDoGasto(erroDeConteudo: true, mudou: true, tentativasAntes: 2, mensagem: "m") == .mudouDuranteEnvio)
        #expect(P.desfechoDaFalhaDoGasto(erroDeConteudo: false, mudou: true, tentativasAntes: 2, mensagem: "m") == .falha("m"))
    }

    /// O parado não é tentado nem com `forcar`; nada mais muda no `deveTentar`.
    @Test func gastoParadoNaoEhTentadoNemComForcar() {
        let agora = Date(timeIntervalSince1970: 1_000_000)
        let parado = ItemDeReenvio(tentativas: 3, proximaTentativaEm: nil, syncStatus: .failed,
                                   syncError: PoliticaDeReenvio.erroParouDeEnviar)
        #expect(parado.parouDeEnviar)
        #expect(!PoliticaDeReenvio.deveTentar(parado, agora: agora, forcar: false))
        #expect(!PoliticaDeReenvio.deveTentar(parado, agora: agora, forcar: true))

        // Mesmo texto fora de `.failed` não é parado.
        let pendente = ItemDeReenvio(tentativas: 3, proximaTentativaEm: nil, syncStatus: .pending,
                                     syncError: PoliticaDeReenvio.erroParouDeEnviar)
        #expect(!pendente.parouDeEnviar)
        #expect(PoliticaDeReenvio.deveTentar(pendente, agora: agora, forcar: false))
    }

    @Test func recomecarVoltaParaAFilaDoZero() {
        let item = ItemDeReenvio(tentativas: 3, proximaTentativaEm: Date(timeIntervalSince1970: 5), syncStatus: .failed,
                                 syncError: PoliticaDeReenvio.erroParouDeEnviar)
        PoliticaDeReenvio.recomecar(item)
        #expect(item.syncStatus == .pending)
        #expect(item.tentativas == 0)
        #expect(item.syncError == nil)
        #expect(item.proximaTentativaEm == nil)
    }

    // MARK: Pode estar no servidor (T7)

    @Test func podeTerSidoCriadoNoServidor() {
        #expect(!ItemDeReenvio(tentativas: 0, syncStatus: .pending, syncError: nil).podeTerSidoCriadoNoServidor)
        #expect(ItemDeReenvio(tentativas: 1, syncStatus: .pending, syncError: nil).podeTerSidoCriadoNoServidor)
        #expect(ItemDeReenvio(tentativas: 0, syncStatus: .failed, syncError: nil).podeTerSidoCriadoNoServidor)
        #expect(ItemDeReenvio(tentativas: 0, syncStatus: .pending, syncError: "x").podeTerSidoCriadoNoServidor)
        #expect(!ItemDeReenvio(tentativas: 3, syncStatus: .pending,
                               syncError: PoliticaDeReenvio.erroAssinaturaNecessaria).podeTerSidoCriadoNoServidor)
        #expect(!ItemDeReenvio(tentativas: 3, syncStatus: .failed,
                               syncError: PoliticaDeReenvio.erroApagadoEmOutroAparelho).podeTerSidoCriadoNoServidor)
    }
}
