//
//  SyncManager.swift
//  SoftexVamo
//
//  A fila de pedidos de sync e a sessão (no Android, `SyncManager.kt`). O
//  trabalho fica no motor (`Services/Sync/SyncActor.swift`), a regra de
//  reenvio na `PoliticaDeReenvio` e a da nota no `EnvioDeComprovante`.
//

import Foundation
import SwiftData
import Combine
import os

/// Um sync por sessão, um de cada vez.
///
/// - Cada pedido (`sync(forcar:)`) abre a `SessaoDeSync` do usuário logado
///   (`userId` + época). Com a tarefa da mesma sessão rodando, o pedido é
///   guardado (`pedidoPendente`, com o `forcar` juntado por OU) e roda mais uma
///   vez ao fim, dentro da mesma tarefa (T9).
/// - Sessão diferente (logout, outra conta): a tarefa antiga é cancelada e a
///   nova só começa depois que ela termina — nunca dois syncs ao mesmo tempo.
/// - O logout (`encerrarSessao`, chamado pelo `AuthService.logout`) muda a
///   época na hora e cancela a tarefa: o motor confere a sessão antes de cada
///   chamada à API e em toda gravação, então nada do sync antigo é gravado.
@MainActor
final class SyncManager: ObservableObject {
    static let shared = SyncManager()

    @Published var isSyncing = false
    @Published var pendentesRestantes: Int = 0
    private var syncActor: SyncActor?

    /// Época das sessões; o `SyncActor` confere por ela sem passar pelo MainActor.
    let controle = ControleDeSessao()

    /// A tarefa do sync em andamento e a sessão dela.
    private var tarefa: Task<Void, Never>?
    private var sessaoDaTarefa: SessaoDeSync?

    /// T9: pedidos que chegam com a tarefa da mesma sessão rodando não são
    /// descartados — `pedidoPendente` manda rodar mais uma vez ao fim e
    /// `forcarPendente` junta o `forcar` dos pedidos com OU.
    private var pedidoPendente = false
    private var forcarPendente = false

    private var networkObservationTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "br.com.softspend", category: "SyncManager")
    /// Conectividade consultada antes de chamar a rede; injetável para os
    /// testes — produção usa `NetworkMonitor.shared.isConnected` (padrão do
    /// `init`), como no `CiclosViewModel`. Sem ela, um teste com a `SyncAPI`
    /// falsa cairia no ramo offline quando o CI rodasse sem rede.
    private let estaConectado: @MainActor () -> Bool
    /// O usuário logado agora (padrão: `AuthService.shared.currentUser?.id`).
    private let usuarioLogado: @MainActor () -> String?

    init(
        estaConectado: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isConnected },
        usuarioLogado: @escaping @MainActor () -> String? = { AuthService.shared.currentUser?.id }
    ) {
        self.estaConectado = estaConectado
        self.usuarioLogado = usuarioLogado
        observeNetwork()
    }

    deinit {
        networkObservationTask?.cancel()
    }

    private func observeNetwork() {
        networkObservationTask = Task {
            // Não basta olhar "conectado": do 4G para o Wi-Fi o iPhone segue
            // conectado o tempo todo, e as alterações feitas no 4G ficavam
            // esperando até reabrir o app (`EstadoRede.deveSincronizar`).
            var anterior = NetworkMonitor.shared.estado
            for await atual in NetworkMonitor.shared.$estado.values {
                if EstadoRede.deveSincronizar(de: anterior, para: atual) {
                    logger.info("SyncManager: conexão voltou ou trocou de rede, sync forçado")
                    await sync(forcar: true)
                }
                anterior = atual
            }
        }
    }

    func configure(container: ModelContainer) {
        // `usuarioLogado`: o actor confere o dono do sync antes e depois de
        // cada chamada à API (troca de conta no meio do envio), além da época.
        syncActor = SyncActor(modelContainer: container, usuarioAtual: SyncActor.usuarioLogado)
        if estaConectado() {
            Task {
                await sync(forcar: true)
            }
        }
    }

    /// Liga um `SyncActor` pronto sem disparar sync. Usado pelos testes para
    /// injetar a `FakeSyncAPI`; em produção o caminho é o `configure`.
    func injetarSyncActor(_ syncActor: SyncActor) {
        self.syncActor = syncActor
    }

    /// Remove do banco local ciclos, dias e gastos que já foram sincronizados
    /// como deletados há mais de 7 dias. Evita acúmulo de registros mortos.
    func limparDadosMortos(context: ModelContext, agora: Date = Date()) {
        LimpezaDeDadosMortos.limpar(context: context, agora: agora)
    }

    /// Logout: a sessão atual deixa de valer na hora (o motor para de chamar a
    /// API e não grava mais nada), a tarefa é cancelada, os pedidos guardados
    /// somem e a faixa de pendentes zera. O próximo sync (outra conta, ou a
    /// mesma de novo) abre uma sessão nova e só começa depois que a tarefa
    /// cancelada terminar.
    func encerrarSessao() {
        controle.encerrar()
        tarefa?.cancel()
        pedidoPendente = false
        forcarPendente = false
        pendentesRestantes = 0
        logger.info("SyncManager: sessão encerrada")
    }

    /// - Parameter forcar: ignora o backoff pendente dos itens que falharam.
    ///   Use em ações explícitas do usuário (pull to refresh) e quando a
    ///   conexão volta — senão um item que falhou algumas vezes fica até 1h
    ///   sem ser reenviado, mesmo com internet disponível.
    func sync(forcar: Bool = false) async {
        guard let syncActor else {
            logger.error("SyncManager: syncActor ainda não configurado")
            return
        }
        let userId = usuarioLogado() ?? ""
        guard estaConectado() else {
            await publicarPendentesSemConexao(userId: userId, syncActor: syncActor)
            return
        }
        guard !userId.isEmpty else {
            logger.error("SyncManager: userId vazio, sync ignorado")
            return
        }

        let sessao = controle.abrir(userId: userId)
        if tarefa != nil, let atual = sessaoDaTarefa, atual.mesmaSessao(que: sessao) {
            // T9: lembra o pedido e roda mais uma vez ao fim — uma edição
            // feita durante o envio não espera o próximo gatilho (abrir o
            // app, a rede voltar) para subir.
            pedidoPendente = true
            forcarPendente = forcarPendente || forcar
            logger.info("SyncManager: sync já em andamento, pedido guardado para o fim")
            return
        }

        // Sessão nova. A tarefa anterior (de outra sessão, já sem valor) é
        // cancelada e a nova só começa depois que ela terminar.
        let anterior = tarefa
        anterior?.cancel()
        pedidoPendente = false
        forcarPendente = false
        let nova = Task { [weak self] in
            await anterior?.value
            await self?.rodar(sessao: sessao, forcar: forcar, syncActor: syncActor)
        }
        tarefa = nova
        sessaoDaTarefa = sessao
        isSyncing = true
        await nova.value
        if tarefa == nova {
            tarefa = nil
            sessaoDaTarefa = nil
            isSyncing = false
        }
    }

    /// As voltas de uma sessão: a primeira e as dos pedidos guardados no meio.
    /// Para assim que a sessão deixa de valer (logout, outra conta logada) —
    /// sem rodar os pedidos guardados nem publicar a contagem da conta que saiu.
    private func rodar(sessao: SessaoDeSync, forcar: Bool, syncActor: SyncActor) async {
        var forcarAtual = forcar
        repeat {
            guard sessaoValida(sessao) else {
                logger.info("SyncManager: sessão encerrada, voltas restantes canceladas")
                break
            }
            pedidoPendente = false
            logger.info("SyncManager: iniciando sync para userId \(sessao.userId, privacy: .private), forcar=\(forcarAtual, privacy: .public)")
            let restantes = await syncActor.sync(agora: Date(), sessao: sessao, forcar: forcarAtual)
            guard sessaoValida(sessao) else {
                logger.info("SyncManager: sessão encerrada durante o envio, contagem descartada")
                break
            }
            pendentesRestantes = restantes
            logger.info("SyncManager: sync finalizado, pendentes restantes=\(restantes, privacy: .public)")
            // O forcar da próxima rodada vem dos pedidos guardados durante
            // ESTA rodada (OU) — não pode ser lido no início da volta, senão
            // um pedido forçado chegado no meio se perde.
            forcarAtual = forcarPendente
            forcarPendente = false
        } while pedidoPendente
    }

    /// Sem conexão nenhuma etapa roda e nenhuma requisição sai, mas a faixa
    /// "N alterações aguardando envio" do MainView precisa refletir o que já
    /// está na fila — sem isso ela some justamente quando há gastos novos
    /// esperando para subir. Um logout durante a contagem a descarta: a faixa
    /// não mostra as pendências da conta que saiu.
    private func publicarPendentesSemConexao(userId: String, syncActor: SyncActor) async {
        guard !userId.isEmpty else {
            pendentesRestantes = 0
            logger.warning("SyncManager: sem conexão e sem usuário, sync ignorado")
            return
        }
        let sessao = controle.abrir(userId: userId)
        let pendentes = await syncActor.pendentes(userId: userId)
        guard sessaoValida(sessao) else { return }
        pendentesRestantes = pendentes
        logger.warning("SyncManager: sem conexão, sync ignorado (pendentes=\(pendentes, privacy: .public))")
    }

    /// A sessão ainda vale: mesma época, a tarefa não foi cancelada e o dono
    /// ainda é quem está logado.
    private func sessaoValida(_ sessao: SessaoDeSync) -> Bool {
        !Task.isCancelled && sessao.valida && usuarioLogado() == sessao.userId
    }
}

enum SyncError: Error, LocalizedError {
    case cicloNaoSincronizado
    case modelContextNaoConfigurado
    case sincronizacaoEmProgresso

    var errorDescription: String? {
        switch self {
        case .cicloNaoSincronizado:
            return "O ciclo ainda não foi sincronizado com o servidor"
        case .modelContextNaoConfigurado:
            return "Contexto do banco de dados não configurado"
        case .sincronizacaoEmProgresso:
            return "Uma sincronização já está em andamento"
        }
    }
}
