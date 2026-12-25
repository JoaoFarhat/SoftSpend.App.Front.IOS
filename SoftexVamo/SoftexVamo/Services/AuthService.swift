//
//  AuthService.swift
//  SoftexVamo
//
//  Created by Joao Victor on 30/04/26.
//

import Foundation
import Combine
import SwiftData
import os

@MainActor
final class AuthService: ObservableObject {

    static let shared = AuthService(limpezasPendentes: .shared)

    @Published var currentUser: UserModel?
    @Published var isAuthenticated: Bool = false
    @Published var isLoading: Bool = false
    @Published var errorMessage: String? {
        didSet { if errorMessage == nil { emailJaCadastrado = false } }
    }
    /// O último cadastro foi recusado porque o e-mail já tem conta: a `RegisterView`
    /// mostra "Entrar com este e-mail". Volta a `false` junto com o `errorMessage`.
    @Published private(set) var emailJaCadastrado: Bool = false

    static let mensagemEmailJaCadastrado = "Já existe uma conta com este e-mail."

    var errorManager: ErrorManager?

    private nonisolated static let logger = Logger(subsystem: "br.com.softspend", category: "AuthService")

    /// Costura de teste: `POST /auth/login` e `POST /auth/register`.
    var entrarNoServidor: (LoginRequest) async throws -> AuthResponse = {
        try await NetworkManager.shared.login(dados: $0)
    }
    var registrarNoServidor: (RegisterRequest) async throws -> AuthResponse = {
        try await NetworkManager.shared.register(dados: $0)
    }

    /// Costura de teste: o `DELETE /auth/conta`. Em produção é o
    /// `NetworkManager`; nos testes, uma closure que falha ou retorna.
    var deletarContaNoServidor: () async throws -> Void = {
        try await NetworkManager.shared.deleteAccount()
    }

    /// Costura de teste: a limpeza local da conta excluída (exigência das
    /// lojas, docs/publicacao.md §2 e docs/exclusao-de-conta.md). Em produção
    /// roda no `mainContext` do `BancoLocal.container`, o mesmo das telas.
    /// Com o banco só em memória (sem espaço no iPhone), "apagar" não tiraria
    /// nada do arquivo de verdade: lança e o marcador fica para a próxima
    /// abertura.
    var apagarDadosLocais: (String) throws -> Void = { userId in
        guard !BancoLocal.semEspacoNoDisco else { throw ErroApagarDadosLocais.bancoSoEmMemoria }
        try ApagarDadosLocais.apagar(userId: userId, contexto: BancoLocal.container.mainContext)
    }

    /// Os marcadores "apagar os dados de <userId> pendente"
    /// (docs/exclusao-de-conta.md). Obrigatório no `init`, sem padrão: um
    /// `AuthService` de teste que caísse no `.shared` leria (e, no logout,
    /// executaria) os marcadores de verdade do aparelho. O app passa o
    /// `.shared`; os testes, um armazém em memória.
    let limpezasPendentes: LimpezasDeContaPendentes

    /// Relógio monotônico em ms (`RelogioMonotonico.agoraMs` no app), o
    /// mesmo do `NetworkManager`: o fim do DELETE e o início do refresh são
    /// comparados nele. Com o `Date`, mudar a hora do iPhone podia fazer um
    /// refresh que começou durante o DELETE parecer posterior.
    private let relogio: () -> Int64

    static let mensagemExclusaoSemConfirmacao = "Não deu para confirmar a exclusão da conta. Confira a internet e toque em Excluir conta de novo."

    /// Costura de teste: a limpeza do resumo "quanto posso gastar hoje" no
    /// App Group. Roda em toda saída de sessão, não só na exclusão de conta.
    var apagarResumoDoWidget: () -> Void = {
        _ = PainelHojeApp.apagar()
    }

    /// Costura de teste: remove todos os lembretes de fim do dia pendentes
    /// (`lembrete-`). Roda em toda saída de sessão — sair, login ilegível,
    /// sessão recusada e exclusão de conta —, para o nome da cidade da conta
    /// que saiu não aparecer à noite.
    var apagarLembretes: () -> Void = {
        _ = LembreteFimDoDiaApp.removerTodos()
    }

    /// Costura de teste: tira da Central os avisos de diária da conta que
    /// saiu — todas as notificações entregues do app e os pendentes `80-` /
    /// `passou-`. Os `lembrete-` pendentes seguem com o `apagarLembretes`.
    var apagarAvisosDeDiaria: () -> Void = {
        _ = AvisoDiaria.removerDaCentral()
    }

    /// Costura de teste: apaga os relatórios exportados (`relatorio_*`) da
    /// pasta temporária. O arquivo tem lugares, valores e notas da conta que
    /// saiu; como o nome não leva `userId`, saem todos. Falha vai só para o
    /// log (sem nome de arquivo) e não impede o resto da saída.
    var apagarRelatoriosExportados: () -> Void = {
        do {
            try QuarentenaArquivo.apagarItens(
                em: FileManager.default.temporaryDirectory,
                comPrefixo: CiclosViewModel.prefixoArquivoExportacao)
        } catch {
            let identificacao = ErrorManager.identificacaoParaLog(de: error)
            AuthService.logger.error("Falha ao apagar relatórios exportados na saída da conta (\(identificacao, privacy: .public))")
        }
    }

    /// Costura de teste: desliga "Bloquear o app" (docs/bloqueio-do-app.md,
    /// regra 6). Toda saída de sessão desliga — inclusive o "Sair da conta"
    /// da cortina, para quem perdeu o desbloqueio não ficar preso fora.
    var desligarBloqueio: () -> Void = {
        BloqueioDoApp.shared.desligar()
    }

    /// Costura de teste: apaga a escolha da leitura automática e o aviso da
    /// fatura. O consentimento é da pessoa que saiu, não do aparelho; as demais
    /// preferências ficam como estão.
    var apagarConsentimentosDeLeitura: () -> Void

    /// Costura de teste: apaga a última cotação usada de cada moeda. A cotação
    /// lembrada é da pessoa que saiu, não do aparelho; as demais preferências
    /// ficam como estão.
    var apagarCotacoes: () -> Void

    /// Costura de teste: encerra a sessão do sync (`SyncManager.encerrarSessao`).
    /// Roda primeiro em toda saída de sessão: o sync em andamento para de
    /// chamar a API e não grava mais nada da conta que saiu.
    var encerrarSync: () -> Void = {
        SyncManager.shared.encerrarSessao()
    }

    /// Costura de teste: a gravação do par de tokens na entrada (login e
    /// cadastro, §1.2 de docs/keychain-login.md). Refresh primeiro, access
    /// depois — como na renovação; se o refresh recusa, o access nem tenta.
    var gravarParDeTokens: (String, String) -> ResultadoGravacaoToken = { refreshToken, accessToken in
        let refresh = KeychainManager.saveRefreshToken(refreshToken)
        guard refresh == .gravou else { return refresh }
        return KeychainManager.saveAccessToken(accessToken)
    }

    /// Costura de teste: a limpeza do Keychain no fail-closed da entrada
    /// (§1.2). A saída de sessão usa o `encerrarTokens`.
    var apagarTokensDoKeychain: () -> Void = { KeychainManager.deleteAllTokens() }

    /// Costura de teste: a saída dos tokens em toda saída de sessão —
    /// `NetworkManager.encerrarTokens()`, que lê o refresh atual (pendente
    /// primeiro, §1.1), descarta o par pendente e apaga access e refresh do
    /// Keychain sob a mesma trava da gravação do par renovado. Assim uma
    /// renovação em voo não grava tokens depois da saída. Devolve o refresh
    /// para a revogação no servidor (`nil` sem um legível: `.indisponivel`,
    /// `.ilegivel` e `.naoExiste` não têm o que mandar, §1.3).
    var encerrarTokens: () -> String? = {
        NetworkManager.shared.encerrarTokens()
    }

    /// Costura de teste: a revogação do refresh token no servidor, em
    /// segundo plano (`POST /auth/logout`, sem esperar resposta — §1.2 e
    /// §1.3).
    var revogarSessaoNoServidor: (String) -> Void = { refreshToken in
        Task.detached {
            try? await NetworkManager.shared.logout(refreshToken: refreshToken)
        }
    }

    /// Mensagem de erro dos formulários de entrada (login e cadastro).
    /// `APIError` devolve a frase que o servidor mandou (como sempre foi);
    /// `URLError` de falta de rede vira "sem conexão" — antes o login dizia
    /// "Email ou senha invalidos" até sem internet, e a pessoa podia trocar
    /// a senha à toa; qualquer outro erro recebe a frase genérica.
    nonisolated static func mensagemDeErroDeEntrada(_ erro: Error) -> String {
        if let apiError = erro as? APIError {
            return apiError.localizedDescription
        }
        if let urlError = erro as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dataNotAllowed:
                return "Sem conexão com o servidor. Confira a internet e tente de novo."
            default:
                break
            }
        }
        return "Não foi possível entrar agora. Tente de novo."
    }

    private let userKey = "user_data"

    init(
        limpezasPendentes: LimpezasDeContaPendentes,
        relogio: @escaping () -> Int64 = RelogioMonotonico.agoraMs,
        defaultsDeConsentimento: UserDefaults = .standard
    ) {
        self.limpezasPendentes = limpezasPendentes
        self.relogio = relogio
        self.apagarConsentimentosDeLeitura = {
            Consentimento.apagar(em: defaultsDeConsentimento)
        }
        self.apagarCotacoes = {
            GastoEmMoeda.apagarUltimasCotacoes(em: defaultsDeConsentimento)
        }
        checkAuthentication()
    }

    /// Só lê, nunca apaga: seguro repetir quando a cena fica `.active` — a
    /// ação do Apple Pay pode ter acordado o app com o iPhone trancado, quando
    /// o token do Keychain é ilegível (§1.3 de docs/cartao-sem-open-finance.md).
    func checkAuthentication() {
        if KeychainManager.getAccessToken() != nil,
           let userData = UserDefaults.standard.data(forKey: userKey),
           let dto = try? JSONDecoder().decode(UserDTO.self, from: userData) {
            self.currentUser = UserModel(from: dto)
            self.isAuthenticated = true
        }
    }

    func login(email: String, senha: String) async {
        isLoading = true
        errorMessage = nil

        do {
            let dados = LoginRequest(email: email, senha: senha)
            let authResponse = try await entrarNoServidor(dados)
            await saveUser(
                authResponse,
                mensagemSeNaoGravar: "Não foi possível guardar seu login neste iPhone. Reinicie o iPhone e tente de novo."
            )
        } catch {
            // Só no formulário (LoginView mostra `errorMessage`): sem alerta em dobro.
            errorMessage = Self.mensagemDeErroDeEntrada(error)
        }

        isLoading = false
    }

    func register(nome: String, username: String, email: String, senha: String) async {
        isLoading = true
        errorMessage = nil

        do {
            let dados = RegisterRequest(nome: nome, username: username, email: email, senha: senha)
            let authResponse = try await registrarNoServidor(dados)
            await saveUser(
                authResponse,
                mensagemSeNaoGravar: "Sua conta foi criada, mas não foi possível guardar o login neste iPhone. Reinicie o iPhone e entre com seu e-mail e senha."
            )
        } catch {
            let jaCadastrado = (error as? APIError)?.emailJaCadastrado == true
            // Só no formulário (RegisterView mostra `errorMessage`): sem alerta em dobro.
            errorMessage = jaCadastrado
                ? Self.mensagemEmailJaCadastrado
                : Self.mensagemDeErroDeEntrada(error)
            emailJaCadastrado = jaCadastrado
        }

        isLoading = false
    }

    /// Exclui a conta (docs/exclusao-de-conta.md):
    ///
    /// 1. grava "apagar os dados de <userId> pendente" (`aguardandoServidor`)
    ///    **antes** do DELETE — sem o marcador gravado, o DELETE não sai;
    /// 2. DELETE deu certo: o marcador vira `confirmada` e o logout apaga os
    ///    dados locais (`retomarLimpezasPendentes`). Se a limpeza falhar
    ///    (banco ocupado pelo envio, arquivo travado), o marcador fica e a
    ///    próxima abertura tenta de novo, até terminar;
    /// 3. DELETE sem resposta clara (rede, 5xx, resposta perdida): o marcador
    ///    fica `aguardandoServidor`. Se o servidor tinha aplicado, o próximo
    ///    pedido dá 401, o servidor recusa o refresh e o
    ///    `logoutPorSessaoRecusada` confirma e apaga. Se não tinha, um
    ///    refresh aceito (`sessaoRenovada`), o login da mesma conta ou um
    ///    logout comum tiram o marcador sem apagar nada;
    /// 4. DELETE recusado pelo servidor com 4xx: não foi aplicado, o
    ///    marcador sai.
    ///
    /// O `user_data` é o fallback para o app que ainda não repovoou
    /// `currentUser` (foi acordado pela ação do Apple Pay com o iPhone
    /// trancado). Sem nenhum `userId` não há o que marcar nem apagar: o
    /// DELETE sai como antes.
    func deleteAccount() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let userId = currentUser?.id ?? UsuarioSalvo.id()
        if let userId {
            do {
                try limpezasPendentes.marcarAguardandoServidor(userId)
            } catch {
                Self.logger.error("Não gravou o marcador da limpeza; DELETE não enviado")
                mostrarErroDeExclusao("Não foi possível excluir a conta. Tente novamente.")
                return
            }
            exclusoesEmAndamento.insert(userId)
        }

        do {
            try await deletarContaNoServidor()
        } catch {
            encerrarTentativaDeExclusao(userId)
            tratarFalhaDoDelete(error, userId: userId)
            return
        }
        encerrarTentativaDeExclusao(userId)

        if let userId {
            limpezasPendentes.marcarConfirmada(userId)
        }
        // A conta (e seus refresh tokens, via cascade) já foi removida no
        // servidor, então não há o que revogar. O logout apaga os dados.
        logout(revogandoNoServidor: false)
    }

    /// DELETEs em voo, por `userId`, e o instante (relógio monotônico, ms)
    /// em que a última tentativa de cada conta terminou. Só memória: um
    /// refresh aceito só prova que a conta existe se começou **depois** do
    /// DELETE terminar — antes, o servidor pode ter respondido ao refresh e
    /// só então apagado a conta. Depois de reabrir o app, toda renovação é
    /// posterior (nenhum DELETE desta execução).
    private var exclusoesEmAndamento: Set<String> = []
    private var fimDaUltimaExclusao: [String: Int64] = [:]

    private func encerrarTentativaDeExclusao(_ userId: String?) {
        guard let userId else { return }
        exclusoesEmAndamento.remove(userId)
        fimDaUltimaExclusao[userId] = relogio()
    }

    /// O servidor aceitou o refresh token da conta (`NetworkManager`, com o
    /// instante monotônico em que a renovação começou): ela existe. Um
    /// DELETE dela que ficou sem resposta não foi aplicado, e o marcador
    /// `aguardandoServidor` sai — sem apagar nada. Só quando:
    ///
    /// - a conta renovada é a logada agora (o `user_data` vale como no
    ///   logout, para o app acordado pelo atalho);
    /// - nenhum DELETE dela está em voo;
    /// - a renovação começou depois do fim do último DELETE (no empate, não).
    ///
    /// Marcador `confirmada` nunca sai por aqui: a conta já foi dada como
    /// excluída, e só a limpeza terminada o tira.
    ///
    /// Um 2xx comum não serve de prova: o access token é um JWT que o
    /// servidor pode aceitar sem olhar se a conta ainda existe. O refresh
    /// token, não — ele sai do banco junto com a conta.
    func sessaoRenovada(userId: String, iniciadoEmMs: Int64) {
        guard (currentUser?.id ?? UsuarioSalvo.id()) == userId,
              limpezasPendentes.estado(de: userId) == .aguardandoServidor,
              !exclusoesEmAndamento.contains(userId) else { return }
        if let fim = fimDaUltimaExclusao[userId], iniciadoEmMs <= fim { return }
        limpezasPendentes.remover(userId)
    }

    /// O DELETE falhou. `.authentication` é a sessão que acabou no meio: o
    /// `NetworkManager` já pediu o logout — o `logoutPorSessaoRecusada` se o
    /// servidor recusou o refresh (repetindo um DELETE já aplicado, é a
    /// conta que não existe mais: confirma e apaga), o logout comum se foi
    /// rede (o marcador sai sem apagar). A tela de entrada aparece; não há
    /// erro para mostrar. 4xx é recusa clara: o marcador sai. O resto (rede,
    /// 5xx, 404, cofre trancado) não diz se o servidor aplicou: o marcador
    /// fica esperando.
    private func tratarFalhaDoDelete(_ error: Error, userId: String?) {
        if case APIError.authentication = error {
            return
        }
        if let userId, Self.exclusaoRecusadaPeloServidor(error) {
            limpezasPendentes.remover(userId)
        }
        let message: String
        if let apiError = error as? APIError {
            message = apiError.localizedDescription
        } else if error is URLError {
            message = Self.mensagemExclusaoSemConfirmacao
        } else {
            message = "Não foi possível excluir a conta. Tente novamente."
        }
        mostrarErroDeExclusao(message)
    }

    /// O servidor respondeu e recusou: 4xx com certeza não apagou a conta.
    /// 404 fica de fora (pode ser a conta que já não existe) e 408 também
    /// (o pedido pode ter chegado).
    nonisolated static func exclusaoRecusadaPeloServidor(_ error: Error) -> Bool {
        guard case APIError.serverError(_, _, let statusCode) = error else { return false }
        return (400..<500).contains(statusCode) && statusCode != 404 && statusCode != 408
    }

    private func mostrarErroDeExclusao(_ message: String) {
        errorMessage = message
        errorManager?.show(title: "Erro ao excluir conta", message: message)
    }

    /// Apaga os dados das contas confirmadas como excluídas e tira o
    /// marcador de cada uma que terminou. Falhou: só loga e o marcador fica —
    /// roda de novo em todo logout e a cada vez que o app fica ativo
    /// (`SoftexVamoApp`), até concluir.
    ///
    /// Nunca apaga os dados da conta logada agora: uma conta confirmada que
    /// entrou de novo seria contraditório, e apagar o que ela está usando
    /// é pior que esperar.
    func retomarLimpezasPendentes() {
        for userId in limpezasPendentes.confirmadas() {
            if isAuthenticated, currentUser?.id == userId { continue }
            do {
                try apagarDadosLocais(userId)
                limpezasPendentes.remover(userId)
            } catch {
                // Dado de conta excluída ficou no aparelho: erro crítico no
                // log e, com a sessão fechada, a tela de entrada avisa.
                Self.logger.fault("Limpeza da conta excluída não terminou; tenta de novo depois: \(error.localizedDescription, privacy: .public)")
                if error is ApagarDadosLocais.FalhaNaLimpeza, !isAuthenticated {
                    errorMessage = ApagarDadosLocais.mensagemLimpezaIncompleta
                }
            }
        }
    }

    /// Encerra a sessão local imediatamente e, opcionalmente, revoga o refresh
    /// token no backend em segundo plano.
    ///
    /// A limpeza local é síncrona de propósito: se dependesse da resposta da
    /// rede, o usuário continuaria "logado" na UI por até 8s (ou indefinidamente
    /// se estivesse offline).
    /// Toda saída de sessão passa pelo `encerrarTokens` (descarta o par
    /// pendente e apaga o Keychain sob a trava do par, §1.1 regra 5) e apaga
    /// o resumo do widget, para o painel não mostrar os gastos da conta que
    /// saiu. Também tira os avisos de diária da Central, apaga os relatórios
    /// exportados, a escolha da leitura automática, o aviso da fatura e as
    /// últimas cotações usadas: dados e consentimento são da pessoa que saiu,
    /// não do aparelho. A revogação no servidor só sai quando o refresh token
    /// pôde ser lido —
    /// `.indisponivel` não tem o que mandar (§1.3). A leitura vem ANTES do
    /// descarte, na mesma região: o pendente vale como o cofre e o refresh que
    /// ele guarda é o atual — o do Keychain já foi trocado, e revogá-lo
    /// contaria como reuso.
    ///
    /// Exclusão de conta pendente (docs/exclusao-de-conta.md): se a conta que
    /// sai tem o marcador `aguardandoServidor` — o DELETE saiu e a resposta
    /// não chegou —, o logout comum ("Sair da conta", rede esgotando o
    /// refresh, login ilegível) **tira** o marcador sem apagar nada: nada
    /// disso prova que a conta sumiu, e apagar levaria o que ainda não subiu
    /// de uma conta viva. Só o `logoutPorSessaoRecusada` confirma. Em
    /// seguida roda a limpeza das contas já confirmadas.
    func logout(revogandoNoServidor: Bool = true) {
        encerrarSessao(revogandoNoServidor: revogandoNoServidor, sessaoRecusada: false)
    }

    /// Logout porque o servidor **recusou** o refresh token
    /// (`NetworkManager`, `refreshRecusadoPeloServidor`). Com uma exclusão
    /// da conta esperando resposta, é a prova de que o DELETE foi aplicado:
    /// o marcador vira `confirmada` e a limpeza apaga os dados. Sem
    /// exclusão pendente, é o logout comum (sem revogar: o servidor já
    /// recusou a sessão).
    func logoutPorSessaoRecusada() {
        encerrarSessao(revogandoNoServidor: false, sessaoRecusada: true)
    }

    private func encerrarSessao(revogandoNoServidor: Bool, sessaoRecusada: Bool) {
        // O sync da conta para antes de qualquer limpeza, para não regravar
        // o que está sendo apagado.
        encerrarSync()
        // Lido antes de apagar `currentUser` e o `user_data`.
        let userIdQueSai = currentUser?.id ?? UsuarioSalvo.id()
        // Lê o refresh, descarta o pendente e apaga o Keychain numa região
        // só, sob a trava do par (`NetworkManager.encerrarTokens`).
        let refreshToken = encerrarTokens()
        UserDefaults.standard.removeObject(forKey: userKey)
        UserDefaults.standard.removeObject(forKey: "ultimo_ciclo_cache")
        apagarResumoDoWidget()
        apagarLembretes()
        apagarAvisosDeDiaria()
        apagarRelatoriosExportados()
        apagarConsentimentosDeLeitura()
        apagarCotacoes()
        currentUser = nil
        isAuthenticated = false
        desligarBloqueio()

        if let userIdQueSai,
           limpezasPendentes.estado(de: userIdQueSai) == .aguardandoServidor {
            if sessaoRecusada,
               limpezasPendentes.aguardandoServidorDentroDaValidade(userIdQueSai) {
                limpezasPendentes.marcarConfirmada(userIdQueSai)
            } else {
                // Marcador velho não prova a exclusão: o DELETE pode ter
                // falhado por rede e a conta seguir viva. Tirá-lo é a mesma
                // proteção do logout comum — nada é apagado.
                limpezasPendentes.remover(userIdQueSai)
            }
        }
        retomarLimpezasPendentes()

        guard revogandoNoServidor, let refreshToken else { return }

        revogarSessaoNoServidor(refreshToken)
    }

    /// Logout local por `.ilegivel` (§2.2 de docs/keychain-login.md): a
    /// mesma limpeza do `logout(revogandoNoServidor: false)` — quem falhou
    /// foi a leitura local, não o servidor — mais a mensagem que a tela de
    /// entrada mostra para explicar a saída.
    func logoutPorLoginIlegivel() {
        logout(revogandoNoServidor: false)
        errorMessage = APIError.loginIlegivel.localizedDescription
    }

    /// Grava o par de tokens ANTES de marcar a pessoa como autenticada
    /// (§1.2 de docs/keychain-login.md): ela acabou de digitar a senha e o
    /// iPhone está destrancado — uma recusa do Keychain aqui é anormal e
    /// fecha o acesso (fail-closed). Recusou: apaga o que gravou, revoga a
    /// sessão nova no servidor em segundo plano e mostra
    /// `mensagemSeNaoGravar` — a tela de entrada continua, sem `isAuthenticated`.
    private func saveUser(_ response: AuthResponse, mensagemSeNaoGravar: String) async {
        let gravacao = gravarParDeTokens(response.refreshToken, response.accessToken)
        guard gravacao == .gravou else {
            if case .recusou(let status) = gravacao {
                Self.logger.error("Keychain recusou gravar o login: status \(status, privacy: .public)")
            }
            apagarTokensDoKeychain()
            revogarSessaoNoServidor(response.refreshToken)
            errorMessage = mensagemSeNaoGravar
            return
        }

        let user = UserModel(
            id: response.id,
            nome: response.nome,
            username: response.username,
            email: response.email
        )

        self.currentUser = user
        self.isAuthenticated = true

        // A conta entrou: ela existe no servidor. Um DELETE dela que ficou
        // sem resposta não foi aplicado, e o marcador sai — senão um logout
        // futuro apagaria os dados de uma conta viva.
        if limpezasPendentes.estado(de: response.id) == .aguardandoServidor {
            limpezasPendentes.remover(response.id)
        }

        let dto = UserDTO(id: response.id, nome: response.nome, username: response.username, email: response.email)
        if let userData = try? JSONEncoder().encode(dto) {
            UserDefaults.standard.set(userData, forKey: self.userKey)
        }
    }
}
