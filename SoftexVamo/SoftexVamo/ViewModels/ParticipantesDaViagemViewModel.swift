//
//  ParticipantesDaViagemViewModel.swift
//  SoftSpend
//
//  "Remover" (o dono tira um convidado) e "Sair da viagem" (o convidado sai):
//  os dois são o `DELETE /ciclos/{id}/participantes/{user_id}` do servidor
//  (`docs/viagem-compartilhada.md` do servidor, §8.3). Não entram na fila de
//  envio: sem internet a tela os desliga ("Precisa de conexão.") e, se
//  chegarem aqui assim mesmo, nada é chamado. As regras puras e as frases
//  ficam em `Services/MembrosNaTela.swift`. O "Remover" relê a viagem depois
//  do `DELETE`; essa releitura é só conferência e nunca vira erro na tela.
//

import Combine
import Foundation

@MainActor
final class ParticipantesDaViagemViewModel: ObservableObject {
    @Published private(set) var ocupado = false
    @Published private(set) var erro: String?
    /// O último convidado saiu pelo "Remover" desta tela (esta instância é a
    /// sessão da tela). Só ele deixa o dono com "Só você está nesta viagem.".
    @Published private(set) var ficouSozinho = false

    /// Resultado do "Sair da viagem".
    enum ResultadoSair: Equatable, Sendable {
        /// Saiu: a viagem já não está no aparelho (a tela volta).
        case saiu
        /// Ainda há `n` alterações da viagem que não subiram (depois de
        /// tentar enviar). Nada foi chamado: a tela pergunta "Sair assim
        /// mesmo?" e chama de novo com `aceitarPendencias: true`.
        case pendencias(Int)
        /// Não saiu; a frase está em `erro`.
        case naoSaiu
    }

    private let api: ViagemCompartilhadaAPI
    private let estaConectado: @MainActor () -> Bool

    init(api: ViagemCompartilhadaAPI = NetworkManager.shared,
         estaConectado: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isConnected }) {
        self.api = api
        self.estaConectado = estaConectado
    }

    func limparErro() { erro = nil }

    /// O dono remove um convidado. Devolve `true` quando a pessoa saiu da
    /// viagem (a lista guardada já não a tem).
    @discardableResult
    func remover(membroId: String, de ciclo: CicloSoftex, ciclos: CiclosViewModel) async -> Bool {
        guard !ocupado else { return false }
        erro = nil
        guard ciclo.papelNaViagem == .dono else {
            erro = AvisoDaViagem.fraseSoODono
            return false
        }
        guard estaConectado() else {
            erro = MembrosNaTela.fraseSemConexao
            return false
        }
        guard let backendId = ciclo.backendId else {
            erro = ConviteDaViagem.fraseViagemNaoEnviada
            return false
        }
        let cicloId = ciclo.id
        let convidados = ciclo.membros?.filter { $0.papelNaViagem == .convidado } ?? []
        let eraUltimoConvidado = convidados.count == 1 && convidados.first?.id == membroId
        ocupado = true
        defer { ocupado = false }
        do {
            try await api.removerMembro(cicloId: backendId, userId: membroId)
        } catch {
            // 404 da API: a pessoa já não estava na viagem (saiu antes).
            guard PoliticaDeReenvio.classificar(error) == .naoEncontrado else {
                erro = frase(de: error)
                return false
            }
        }
        ciclos.membroRemovido(cicloId: cicloId, userId: membroId)
        if eraUltimoConvidado { ficouSozinho = true }
        await relerViagemDepoisDeRemover(cicloId: cicloId, backendId: backendId, ciclos: ciclos)
        return true
    }

    /// A releitura é só conferência depois de uma remoção que o servidor já
    /// aceitou: qualquer falha nela é engolida e nunca vira erro na tela.
    private func relerViagemDepoisDeRemover(cicloId: UUID, backendId: Int, ciclos: CiclosViewModel) async {
        guard let lida = try? await api.fetchCicloById(cicloId: backendId) else { return }
        ciclos.receberViagemRelida(lida, cicloId: cicloId)
    }

    /// O convidado sai da viagem (`DELETE` com o próprio id). Com alteração
    /// da viagem ainda não enviada, tenta enviar antes; se ainda sobrar e
    /// `aceitarPendencias` for `false`, devolve `.pendencias` sem chamar o
    /// servidor.
    func sair(de ciclo: CicloSoftex, ciclos: CiclosViewModel,
              aceitarPendencias: Bool = false) async -> ResultadoSair {
        guard !ocupado else { return .naoSaiu }
        erro = nil
        guard ciclo.ehConvidado else {
            erro = MembrosNaTela.fraseDonoNaoSai
            return .naoSaiu
        }
        guard estaConectado() else {
            erro = MembrosNaTela.fraseSemConexao
            return .naoSaiu
        }
        guard let backendId = ciclo.backendId, let userId = ciclos.idDoUsuarioLogado, !userId.isEmpty else {
            erro = ConviteDaViagem.fraseInesperada
            return .naoSaiu
        }
        let cicloId = ciclo.id
        ocupado = true
        defer { ocupado = false }

        if !aceitarPendencias {
            guard let pendentes = await ciclos.alteracoesAntesDeSair(cicloId: cicloId) else {
                // A viagem saiu do aparelho durante o envio (a conta já não
                // participava): nada mais a fazer.
                return .saiu
            }
            if pendentes > 0 { return .pendencias(pendentes) }
        }

        do {
            try await api.removerMembro(cicloId: backendId, userId: userId)
        } catch {
            // 404 da API: a conta já não participa (foi removida antes) ou a
            // viagem foi apagada. O resultado é o mesmo de sair.
            guard PoliticaDeReenvio.classificar(error) == .naoEncontrado else {
                erro = frase(de: error)
                return .naoSaiu
            }
        }
        ciclos.saiuDaViagem(cicloId: cicloId)
        return .saiu
    }

    private func frase(de error: Error) -> String {
        if case .serverError(let codigo, _, 400)? = error as? APIError, codigo == "owner_cannot_leave" {
            return MembrosNaTela.fraseDonoNaoSai
        }
        switch ConviteDaViagem.classificar(error) {
        case .frase(let frase):
            return frase
        case .assinatura:
            // Sair e remover não pedem assinatura; se o servidor pedir, é
            // um erro inesperado para esta tela.
            return ConviteDaViagem.fraseInesperada
        }
    }
}
