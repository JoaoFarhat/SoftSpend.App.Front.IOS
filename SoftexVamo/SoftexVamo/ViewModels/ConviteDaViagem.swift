//
//  ConviteDaViagem.swift
//  SoftSpend
//
//  Telas do convite da viagem compartilhada: o dono gera o código
//  ("Convidar", na tela da viagem) e a outra conta entra com ele ("Entrar
//  com código", em Viagens). A rede é o `ViagemCompartilhadaAPI`; aqui ficam
//  o estado das duas telas, a normalização do texto digitado e as frases de
//  erro (as mesmas do Android).
//
//  O código só vive na memória da tela: nunca é gravado (nem `UserDefaults`,
//  nem SwiftData, nem arquivo) e nunca vai para log. Convite e aceite não
//  funcionam sem internet e não entram na fila de envio.
//

import Combine
import Foundation

/// Frases e regras puras do convite. `nonisolated` para os testes e para a
/// classificação poder rodar fora do MainActor.
nonisolated enum ConviteDaViagem {
    /// O código tem 8 caracteres (`docs/viagem-compartilhada.md` do servidor).
    static let tamanhoDoCodigo = 8

    // MARK: Frases (iguais às do Android)

    static let fraseCodigoInvalido = "Código inválido, vencido ou já usado."
    static let fraseViagemCheia = "Esta viagem já tem 5 convidados."
    static let fraseSemConexao = "Sem conexão. Tente de novo quando voltar."
    /// A frase de limite que o app já usa (`RedefinirSenhaViewModel.Texto.muitasTentativas`).
    static let fraseLimite = "Muitas tentativas. Tente de novo em instantes."
    static let fraseNovoCodigoCancela = "Gerar um novo código cancela o anterior."
    /// O botão que gera o primeiro código da tela. O texto já existia; não é frase nova.
    static let rotuloGerarCodigo = "Gerar código"
    static let fraseConviteCancelado = "Convite cancelado. O código não vale mais."
    /// A viagem ainda não subiu (sem `backendId`): não há o que convidar no servidor.
    static let fraseViagemNaoEnviada = "A viagem ainda está sendo enviada. Tente de novo em instantes."
    static let fraseInesperada = "Não foi possível concluir agora. Tente de novo."

    /// Código que o servidor manda no `400` de código errado, vencido ou usado.
    static let codigoServidorInvalido = "invalid_invite_code"
    /// Código do `409` quando a viagem já tem 5 convidados.
    static let codigoServidorViagemCheia = "trip_full"

    /// Texto do "Compartilhar".
    static func textoParaCompartilhar(_ codigo: String) -> String {
        "Entre na minha viagem no SoftSpend com o código \(codigo). Vale por 7 dias."
    }

    /// Texto digitado → código: maiúsculas, sem espaço (nem quebra de linha),
    /// no máximo 8 caracteres. Numa mensagem com "código"/"codigo" seguida
    /// de espaços ou dois-pontos e do código, usa só esse código (um hífen no
    /// meio é ignorado).
    static func normalizar(_ texto: String) -> String {
        let padrao = #"\b(?:código|codigo)\b[\s:]+([A-Za-z0-9-]{8,9})(?![A-Za-z0-9-])"#
        if let regex = try? NSRegularExpression(pattern: padrao, options: [.caseInsensitive]),
           let achado = regex.firstMatch(in: texto, range: NSRange(texto.startIndex..., in: texto)),
           let trecho = Range(achado.range(at: 1), in: texto) {
            let candidato = String(texto[trecho])
            let semHifen = candidato.filter { $0 != "-" }
            if semHifen.count == tamanhoDoCodigo,
               candidato.count - semHifen.count <= 1,
               !candidato.hasPrefix("-"), !candidato.hasSuffix("-") {
                return semHifen.uppercased()
            }
        }
        return String(texto.filter { !$0.isWhitespace }.uppercased().prefix(tamanhoDoCodigo))
    }

    /// "Convidar" só aparece para o dono, numa viagem que não foi apagada.
    static func podeConvidar(_ ciclo: CicloSoftex?) -> Bool {
        guard let ciclo, ciclo.deletadoEm == nil else { return false }
        return ciclo.papelNaViagem == .dono
    }

    /// O que a tela faz com um erro do convite.
    enum Resposta: Equatable, Sendable {
        /// `403 subscription_required`: abre a tela de planos, sem frase.
        case assinatura
        case frase(String)
    }

    static func classificar(_ erro: Error) -> Resposta {
        if ErroDeConexao.eh(erro) { return .frase(fraseSemConexao) }
        guard let apiError = erro as? APIError else { return .frase(fraseInesperada) }
        if apiError.assinaturaNecessaria { return .assinatura }
        guard case .serverError(let codigo, _, let status) = apiError else {
            // Desbloquear o iPhone, conta trocada no meio, sessão expirada:
            // essas já têm frase própria.
            return .frase(apiError.localizedDescription)
        }
        switch status {
        case 400 where codigo == codigoServidorInvalido, 422:
            return .frase(fraseCodigoInvalido)
        case 409 where codigo == codigoServidorViagemCheia:
            return .frase(fraseViagemCheia)
        case 429:
            return .frase(fraseLimite)
        case 403:
            return .frase(AvisoDaViagem.fraseSoODono)
        default:
            return .frase(fraseInesperada)
        }
    }
}

// MARK: - Convidar (dono)

/// Estado da tela "Convidar". Abrir só lê a viagem e guarda o `backendId`;
/// o código nasce no "Gerar código" da pessoa, porque gerar cancela o código
/// anterior no servidor. O código fica só aqui, em memória, enquanto a tela
/// está aberta.
@MainActor
final class ConvidarViewModel: ObservableObject {
    @Published private(set) var codigo: String?
    @Published private(set) var expiraEm: Date?
    @Published private(set) var ocupado = false
    @Published private(set) var erro: String?
    /// O convite foi cancelado nesta tela (mostra a confirmação).
    @Published private(set) var cancelado = false

    private let api: ViagemCompartilhadaAPI
    private let estaConectado: @MainActor () -> Bool
    private let assinatura: AssinaturaViewModel

    init(api: ViagemCompartilhadaAPI = NetworkManager.shared,
         estaConectado: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isConnected },
         assinatura: AssinaturaViewModel = .shared) {
        self.api = api
        self.estaConectado = estaConectado
        self.assinatura = assinatura
    }

    /// `POST /ciclos/{id}/convites`, chamado pelo "Gerar código" (ou pelo
    /// "Gerar novo código" com código na tela). O servidor cancela os códigos
    /// abertos ao gerar outro. Usa o `backendId` lido na abertura; sem ele,
    /// relê a viagem antes de desistir — o envio pode ter terminado com a
    /// tela aberta.
    func gerar() async {
        guard !ocupado, jaAbriu else { return }
        let cicloId: Int
        if let backendId {
            cicloId = backendId
        } else {
            guard let relido = lerBackendIdDaViagem() else { return }
            cicloId = relido
        }
        erro = nil
        guard estaConectado() else {
            erro = ConviteDaViagem.fraseSemConexao
            return
        }
        ocupado = true
        defer { ocupado = false }
        do {
            let resposta = try await api.gerarConvite(cicloId: cicloId)
            codigo = resposta.codigo
            expiraEm = resposta.expiraEm
            cancelado = false
        } catch {
            tratar(error)
        }
    }

    /// `DELETE /ciclos/{id}/convites`: não exige assinatura.
    func cancelar() async {
        guard !ocupado, let cicloId = backendId else { return }
        erro = nil
        guard estaConectado() else {
            erro = ConviteDaViagem.fraseSemConexao
            return
        }
        ocupado = true
        defer { ocupado = false }
        do {
            try await api.cancelarConvites(cicloId: cicloId)
            codigo = nil
            expiraEm = nil
            cancelado = true
        } catch {
            tratar(error)
        }
    }

    /// Abertura da tela: só lê a viagem e guarda o id dela no servidor. Não
    /// chama a API — gerar um código aqui cancelaria sem aviso um código já
    /// enviado. A busca é síncrona porque o `ModelContext` pertence ao
    /// MainActor; a tela a passa dentro do `.task`, nunca lê no `body`. Ela
    /// fica guardada para o `gerar` reler a viagem que ainda não tinha
    /// `backendId` na abertura.
    func abrir(buscarCiclo: @escaping @MainActor () throws -> CicloSoftex?) {
        guard !jaAbriu else { return }
        jaAbriu = true
        self.buscarCiclo = buscarCiclo
        lerBackendIdDaViagem()
    }

    /// Lê a viagem e devolve o id dela no servidor quando ela pode ser
    /// convidada. Cada motivo de não poder já deixa a frase em `erro`.
    @discardableResult
    private func lerBackendIdDaViagem() -> Int? {
        do {
            guard let viagem = try buscarCiclo() else {
                erro = ConviteDaViagem.fraseInesperada
                return nil
            }
            guard viagem.papelNaViagem == .dono else {
                erro = AvisoDaViagem.fraseSoODono
                return nil
            }
            guard viagem.deletadoEm == nil else {
                erro = ConviteDaViagem.fraseInesperada
                return nil
            }
            guard let id = viagem.backendId else {
                erro = ConviteDaViagem.fraseViagemNaoEnviada
                return nil
            }
            backendId = id
            return id
        } catch {
            erro = FrasesDeErroLocal.leitura
            return nil
        }
    }

    private var backendId: Int?
    private var jaAbriu = false
    private var buscarCiclo: @MainActor () throws -> CicloSoftex? = { nil }

    private func tratar(_ error: Error) {
        switch ConviteDaViagem.classificar(error) {
        case .assinatura:
            assinatura.tratarErroDeAcesso(error)
        case .frase(let frase):
            erro = frase
        }
    }
}

// MARK: - Entrar com código (convidado)

/// Estado da tela "Entrar com código".
@MainActor
final class EntrarComCodigoViewModel: ObservableObject {
    /// O código já normalizado (maiúsculas, sem espaço, até 8 caracteres).
    @Published private(set) var codigo = ""
    @Published private(set) var entrando = false
    @Published private(set) var erro: String?

    private let api: ViagemCompartilhadaAPI
    private let estaConectado: @MainActor () -> Bool
    private let assinatura: AssinaturaViewModel

    init(api: ViagemCompartilhadaAPI = NetworkManager.shared,
         estaConectado: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isConnected },
         assinatura: AssinaturaViewModel = .shared) {
        self.api = api
        self.estaConectado = estaConectado
        self.assinatura = assinatura
    }

    /// O campo de texto mudou.
    func editar(_ texto: String) {
        let novo = ConviteDaViagem.normalizar(texto)
        if novo != codigo { erro = nil }
        codigo = novo
    }

    var podeEntrar: Bool {
        codigo.count == ConviteDaViagem.tamanhoDoCodigo && !entrando
    }

    /// `POST /convites/aceitar` e, com a viagem devolvida, `receber` a grava
    /// no aparelho e relê os dias e gastos. Devolve o id local da viagem para
    /// a tela abrir; `nil` em erro (a frase fica em `erro`, ou os planos
    /// abrem). Quem já participa ou é dono recebe a viagem do mesmo jeito.
    func entrar(receber: @MainActor (CicloSoftex) async throws -> CicloSoftex) async -> UUID? {
        guard podeEntrar else { return nil }
        erro = nil
        guard estaConectado() else {
            erro = ConviteDaViagem.fraseSemConexao
            return nil
        }
        entrando = true
        defer { entrando = false }
        let viagem: CicloSoftex
        do {
            viagem = try await api.aceitarConvite(codigo: codigo)
        } catch {
            switch ConviteDaViagem.classificar(error) {
            case .assinatura:
                assinatura.tratarErroDeAcesso(error)
            case .frase(let frase):
                erro = frase
            }
            return nil
        }
        do {
            let local = try await receber(viagem)
            codigo = ""
            return local.id
        } catch {
            // A conta já entrou no servidor; a viagem aparece na próxima
            // leitura da lista. Só a gravação aqui falhou.
            erro = ErrorManager.texto(de: error)
            return nil
        }
    }
}
