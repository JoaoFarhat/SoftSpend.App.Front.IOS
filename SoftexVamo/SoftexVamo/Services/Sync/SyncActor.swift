//
//  SyncActor.swift
//  SoftexVamo
//
//  O motor do sync (no Android, `SyncEngine.kt`): as etapas, as chamadas à
//  API e as gravações no banco. A regra de reenvio mora na
//  `PoliticaDeReenvio`, a ordem dos ramos da nota no `EnvioDeComprovante`, e
//  a fila de pedidos e a sessão no `SyncManager`.
//

import Foundation
import SwiftData
import os

/// Sincronização em background.
///
/// Conformidade com `ModelActor` escrita à mão (é o mesmo que o macro
/// `@ModelActor` gera) para o `init` poder receber a API: em produção o
/// `NetworkManager.shared`, nos testes uma API falsa.
///
/// **Mudança durante o envio (T2 de `docs/revisao-sync-offline-ios.md`).** O
/// usuário pode editar, apagar ou trocar o comprovante de um item enquanto a
/// requisição dele está em voo. Por isso cada envio segue três passos:
/// 1. lista os itens e monta o pedido num contexto novo (vê o que a tela já salvou)
///    e tira uma foto (`Foto*`) dos campos que o servidor vai receber;
/// 2. faz o `await`;
/// 3. relê o item em **outro** contexto novo (`gravar`), grava sempre o que o
///    servidor devolveu (`backendId`, URL do comprovante), e só marca `.synced` se a
///    releitura bate com a foto. Se não bate, o item fica `.pending` sem backoff e
///    `sync` roda mais uma passada para enviar o valor novo.
///
/// O `modelContext` do próprio actor não é usado: um contexto que já carregou o
/// objeto pode não enxergar o que outro contexto salvou durante o `await`.
///
/// **Sessão.** Cada `sync` roda para uma `SessaoDeSync` (dono + época),
/// conferida antes de cada chamada à API, depois de cada `await` dela e em toda
/// gravação no banco (`salvar`). Depois de um logout, nada do sync antigo é
/// gravado. E um `sync` só roda depois que o anterior terminou (`entrarNaFila`):
/// o estado "deste sync" (as travas abaixo) nunca é de dois ao mesmo tempo.
actor SyncActor: ModelActor {
    nonisolated let modelExecutor: any ModelExecutor
    nonisolated let modelContainer: ModelContainer
    private let api: any SyncAPI
    /// Abre as notas guardadas no aparelho. Nos testes, com um armazém de
    /// chave falso (`ArmazemDeChaveFalso`) que simula o iPhone trancado.
    private let crypto: ComprovanteCrypto

    /// Algum item mudou durante o envio nesta passada: vale rodar outra.
    private var mudouDuranteEnvio = false

    /// Viagens recusadas com `403 subscription_required` neste `sync`: não são
    /// reenviadas nas passadas seguintes (um POST por viagem bloqueada por `sync`).
    private var aguardandoAssinaturaNesteSync: Set<UUID> = []

    /// Uma resposta 429 (limite por minuto) chegou neste `sync`: as etapas
    /// param de chamar a API e as passadas seguintes não rodam — insistir só
    /// toma mais 429. Vale mesmo com `forcar: true`.
    private var limiteAtingidoNesteSync = false

    /// O token não pôde ser lido neste `sync` (iPhone trancado: o
    /// `NetworkManager` lançou `.chaveIndisponivel` sem mandar o pedido). Como
    /// o `limiteAtingidoNesteSync`: o item espera 60 s sem contar tentativa e
    /// as etapas param — todo pedido seguinte daria o mesmo erro.
    private var tokenIndisponivelNesteSync = false

    /// Três falhas seguidas de transporte/`5xx`, em itens diferentes, chegaram
    /// neste `sync`: o servidor ou a rede está fora. Como o 429, as etapas
    /// param de chamar a API e as passadas restantes não rodam; os itens que
    /// falharam ficam com o backoff normal e os não tentados ficam como estavam.
    private var servidorForaNesteSync = false

    /// A conta da sequência mora na `PoliticaDeReenvio` (a mesma fronteira do
    /// Android); o motor só guarda a instância desta rodada.
    private var contadorServidorFora = PoliticaDeReenvio.ContadorDeServidorFora()

    /// A sessão deste `sync` deixou de valer (logout, ou logout + login de
    /// outra conta no meio do envio). O `NetworkManager` lê o token a cada
    /// pedido: seguir mandaria os dados de uma conta com o login da outra.
    /// Como o `limiteAtingidoNesteSync`, as etapas param de chamar a API e as
    /// passadas restantes não rodam; nada é marcado nem gravado.
    private var usuarioTrocouNesteSync = false

    /// Sessão do `sync` em andamento (`nil` fora de um `sync`).
    private var sessao: SessaoDeSync?

    /// Um `sync` de cada vez: os que chegam com outro rodando esperam aqui.
    private var ocupado = false
    private var naFila: [CheckedContinuation<Void, Never>] = []

    /// Consulta o usuário logado agora. `nil` (padrão do `init`, usado pelos
    /// testes que não tratam de troca de conta) não confere nada além da
    /// época da sessão; o `SyncManager.configure` passa `SyncActor.usuarioLogado`.
    private let usuarioAtual: (@Sendable () async -> String?)?

    /// Relógio do backoff da falha. Injetável para o teste comparar a espera
    /// exata; em produção é a hora em que a falha é marcada (não o início do
    /// sync, que pode ter demorado em uploads antes dela).
    private let relogio: @Sendable () -> Date

    /// Sorteio do acréscimo do backoff, entre 0 e 0,2. Cada falha sorteia de
    /// novo: os itens que falharam juntos não voltam todos no mesmo instante.
    private let sorteio: @Sendable () -> Double

    /// Onde ficam as frases da viagem compartilhada para a tela mostrar uma
    /// vez ("Só quem criou a viagem pode fazer isso.", "Você não participa
    /// mais desta viagem."). Nos testes, uma caixa em memória.
    private let avisos: any CaixaDeAvisosDaViagem

    /// Viagens compartilhadas descartadas neste `sync` porque a pessoa saiu
    /// ou foi removida: os itens delas que já estavam listados na etapa não
    /// são tocados nem enviados.
    private var viagensDescartadasNesteSync: Set<UUID> = []

    /// Resposta do `GET /ciclos/{id}` que confirmou (ou não) a saída da
    /// viagem neste `sync`: um 404 por viagem basta, os outros itens dela
    /// não perguntam de novo.
    private var saidaConfirmadaNesteSync: [Int: Bool] = [:]

    /// Viagens que já deixaram o aviso "Só quem criou…" neste `sync`.
    private var avisadasSoODonoNesteSync: Set<UUID> = []

    /// O usuário logado no `AuthService`, lido no MainActor.
    nonisolated static let usuarioLogado: @Sendable () async -> String? = {
        await MainActor.run { AuthService.shared.currentUser?.id }
    }

    /// Teto do `POST /dias/lote` por pedido: uma viagem de 30 dias criada sem
    /// internet subia em 30 pedidos seguidos — lento no 4G e perto do limite
    /// por minuto do servidor. Acima de 60 dias, em partes de 60.
    nonisolated static let maxDiasPorLote = 60

    init(
        modelContainer: ModelContainer,
        api: any SyncAPI = NetworkManager.shared,
        crypto: ComprovanteCrypto = .shared,
        usuarioAtual: (@Sendable () async -> String?)? = nil,
        relogio: @escaping @Sendable () -> Date = { Date() },
        sorteio: @escaping @Sendable () -> Double = { Double.random(in: 0...0.2) },
        avisos: any CaixaDeAvisosDaViagem = AvisosDaViagem.shared
    ) {
        let modelContext = ModelContext(modelContainer)
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: modelContext)
        self.modelContainer = modelContainer
        self.api = api
        self.crypto = crypto
        self.usuarioAtual = usuarioAtual
        self.relogio = relogio
        self.sorteio = sorteio
        self.avisos = avisos
    }

    private let logger = Logger(subsystem: "br.com.softspend", category: "SyncActor")

    // MARK: - Sessão

    /// A sessão ainda vale: sem logout nem troca de conta (época) e a tarefa
    /// não foi cancelada (o logout cancela a do `SyncManager`).
    private func sessaoAindaVale() -> Bool {
        if usuarioTrocouNesteSync { return false }
        if Task.isCancelled || !(sessao?.valida ?? true) {
            pararPorTroca()
            return false
        }
        return true
    }

    private func pararPorTroca() {
        guard !usuarioTrocouNesteSync else { return }
        usuarioTrocouNesteSync = true
        logger.warning("SyncActor: a sessão mudou durante o envio (logout ou troca de conta), sync interrompido sem marcar nada")
    }

    /// Alguma trava deste `sync` (429 por minuto, token trancado, servidor
    /// fora ou troca de conta) mandou parar de chamar a API.
    private var deveParar: Bool {
        limiteAtingidoNesteSync || tokenIndisponivelNesteSync || servidorForaNesteSync || !sessaoAindaVale()
    }

    /// O dono deste `sync` ainda é quem está logado? Chamado **antes** de cada
    /// chamada à API e **depois** de cada `await` dela (com sucesso ou erro):
    /// `false` liga `usuarioTrocouNesteSync` e quem chamou sai sem marcar nada —
    /// nem falha, nem sucesso, nem descarte. O item fica como estava e sobe
    /// quando o dono entrar de novo. O pedido que já estava em voo na troca
    /// não tem volta: ele saiu com o token que o `NetworkManager` leu.
    private func mesmoUsuario() async -> Bool {
        guard sessaoAindaVale() else { return false }
        guard let usuarioAtual else { return true }
        let atual = await usuarioAtual()
        // Outra checagem pode ter ligado a trava durante o `await` acima.
        guard sessaoAindaVale() else { return false }
        if atual == sessao?.userId { return true }
        pararPorTroca()
        return false
    }

    private func entrarNaFila() async {
        guard ocupado else {
            ocupado = true
            return
        }
        await withCheckedContinuation { naFila.append($0) }
    }

    /// Passa a vez ao próximo da fila (que já entra com `ocupado` ligado).
    private func sairDaFila() {
        if naFila.isEmpty {
            ocupado = false
        } else {
            naFila.removeFirst().resume()
        }
    }

    // MARK: - Banco

    private func contextoNovo() -> ModelContext {
        ModelContext(modelContainer)
    }

    /// Salva só se a sessão ainda vale, com a trava da sessão presa: um logout
    /// no meio espera a gravação, e um que chegou antes a impede.
    private func salvar(_ contexto: ModelContext, etapa: String) {
        guard let sessao else {
            gravarNoBanco(contexto, etapa: etapa)
            return
        }
        let gravou: Void? = sessao.controle.seValida(sessao) {
            gravarNoBanco(contexto, etapa: etapa)
        }
        if gravou == nil {
            pararPorTroca()
            logger.warning("\(etapa, privacy: .public): sessão encerrada, nada gravado")
        }
    }

    private func gravarNoBanco(_ contexto: ModelContext, etapa: String) {
        do {
            try contexto.save()
        } catch {
            logger.error("Falha ao salvar após \(etapa, privacy: .public): \(ErrorManager.identificacaoParaLog(de: error), privacy: .public)")
        }
    }

    /// Relê o item num contexto novo (depois do `await`), aplica `alterar` e salva.
    private func gravar<T: PersistentModel>(
        _ descritor: FetchDescriptor<T>,
        etapa: String,
        _ alterar: (T, ModelContext) -> Void
    ) {
        guard sessaoAindaVale() else { return }
        let contexto = contextoNovo()
        var descritor = descritor
        descritor.fetchLimit = 1
        guard let item = (try? contexto.fetch(descritor))?.first else {
            logger.warning("\(etapa, privacy: .public): item não existe mais no banco local, resposta descartada")
            return
        }
        alterar(item, contexto)
        salvar(contexto, etapa: etapa)
    }

    private func gravarCiclo(_ uuid: UUID, etapa: String, _ alterar: (CicloSoftex, ModelContext) -> Void) {
        gravar(FetchDescriptor<CicloSoftex>(predicate: #Predicate { $0.id == uuid }), etapa: etapa, alterar)
    }

    private func gravarDia(_ uuid: UUID, etapa: String, _ alterar: (DiaSoftex) -> Void) {
        gravar(FetchDescriptor<DiaSoftex>(predicate: #Predicate { $0.id == uuid }), etapa: etapa) { dia, _ in alterar(dia) }
    }

    private func gravarGasto(_ uuid: UUID, etapa: String, _ alterar: (GastosDia) -> Void) {
        gravar(FetchDescriptor<GastosDia>(predicate: #Predicate { $0.id == uuid }), etapa: etapa) { gasto, _ in alterar(gasto) }
    }

    // MARK: - Política de reenvio

    /// Grava o desfecho no item (`PoliticaDeReenvio.aplicar`). `nil` não mexe.
    private func aplicar(_ desfecho: Desfecho?, em item: any Syncavel, agora: Date) {
        guard let desfecho else { return }
        if desfecho == .mudouDuranteEnvio { mudouDuranteEnvio = true }
        PoliticaDeReenvio.aplicar(desfecho, em: item, agora: agora, relogio: relogio(), sorteio: sorteio())
    }

    private func deveTentar(_ item: any Syncavel, agora: Date, forcar: Bool) -> Bool {
        PoliticaDeReenvio.deveTentar(item, agora: agora, forcar: forcar)
    }

    /// O erro freia este `sync` (429 por minuto ou token trancado)? Liga a
    /// trava certa e devolve `true`: o chamador deixa o item em
    /// `.aguardandoLimite` e interrompe o laço.
    private func freia(_ classe: ClasseDoErro) -> Bool {
        switch classe {
        case .limitePorMinuto:
            limiteAtingidoNesteSync = true
            return true
        case .tokenTrancado:
            tokenIndisponivelNesteSync = true
            return true
        case .assinaturaNecessaria, .semPermissao, .naoEncontrado, .falha:
            return false
        }
    }

    /// Loga só a identificação técnica do erro (tipo, domínio e código). O
    /// texto cru — que costuma ser técnico e pode trazer conteúdo do sistema —
    /// nunca vai ao `syncError`; a tela recebe `PoliticaDeReenvio.textoDaFalha`.
    private func registrarFalha(_ rotulo: String, _ error: Error) {
        logger.error("\(rotulo, privacy: .public): \(ErrorManager.identificacaoParaLog(de: error), privacy: .public)")
    }

    /// Faz uma chamada à API contando o resultado para o freio "servidor
    /// fora". O sucesso de qualquer pedido zera a sequência; falha de
    /// transporte/`5xx` conta uma vez por alvo; `4xx` não conta nem zera.
    /// Quando a 3ª seguida fecha, `servidorForaNesteSync` entra no `deveParar`
    /// — os itens ainda não tentados ficam como estavam.
    private func chamarAPI<T>(
        para alvo: PoliticaDeReenvio.AlvoDoEnvio,
        _ operacao: () async throws -> T
    ) async throws -> T {
        do {
            let resposta = try await operacao()
            contadorServidorFora.registrarSucesso()
            return resposta
        } catch {
            if contadorServidorFora.registrarFalha(error, no: alvo) {
                servidorForaNesteSync = true
            }
            throw error
        }
    }

    // MARK: - Descarte do que foi apagado em outro aparelho (decisão de 12/11)

    /// Apaga o gasto no aparelho e tira o valor dele do `gasto_total` da viagem.
    /// Gasto já marcado como apagado (`deletadoEm`) já saiu do total na hora em
    /// que o usuário o apagou: só some do banco.
    private func descartar(_ gasto: GastosDia, em contexto: ModelContext) {
        if gasto.deletadoEm == nil, let ciclo = gasto.dia?.ciclo {
            ciclo.gasto_total -= gasto.valor
        }
        contexto.delete(gasto)
    }

    /// Apaga o dia no aparelho (a cascata leva os gastos) e tira do
    /// `gasto_total` da viagem os gastos vivos dele. Os já apagados saíram do
    /// total quando foram apagados.
    private func descartar(_ dia: DiaSoftex, em contexto: ModelContext) {
        if let ciclo = dia.ciclo {
            let vivos = dia.gastos.filter { $0.deletadoEm == nil }
            ciclo.gasto_total -= vivos.reduce(Decimal(0)) { $0 + $1.valor }
        }
        contexto.delete(dia)
    }

    /// Apaga a viagem no aparelho. A cascata leva os dias, e os dias levam os
    /// gastos — inclusive os que ainda não tinham subido.
    private func descartar(_ ciclo: CicloSoftex, em contexto: ModelContext) {
        contexto.delete(ciclo)
    }

    /// 404 no PUT da viagem: ela foi apagada em outro aparelho.
    private func descartarCiclo(_ uuid: UUID, etapa: String) {
        gravar(FetchDescriptor<CicloSoftex>(predicate: #Predicate { $0.id == uuid }), etapa: etapa) { ciclo, contexto in
            descartar(ciclo, em: contexto)
        }
    }

    /// 404 no POST do dia: a viagem foi apagada em outro aparelho.
    private func descartarDia(_ uuid: UUID, etapa: String) {
        gravar(FetchDescriptor<DiaSoftex>(predicate: #Predicate { $0.id == uuid }), etapa: etapa) { dia, contexto in
            descartar(dia, em: contexto)
        }
    }

    /// 404 no POST do gasto: o dia foi apagado em outro aparelho.
    private func descartarGasto(_ uuid: UUID, etapa: String) {
        gravar(FetchDescriptor<GastosDia>(predicate: #Predicate { $0.id == uuid }), etapa: etapa) { gasto, contexto in
            descartar(gasto, em: contexto)
        }
    }

    /// Versões anteriores guardavam o dia ou gasto com falha final por 404
    /// (`syncError == erroApagadoEmOutroAparelho`). Agora eles são descartados
    /// do mesmo jeito, sem nenhuma requisição. Os gastos saem (e são salvos)
    /// antes de os dias serem lidos, num contexto novo: assim um gasto antigo
    /// dentro de um dia antigo não é descontado duas vezes do total.
    private func descartarAntigosApagadosEmOutroAparelho(userId: String) {
        let erro: String? = PoliticaDeReenvio.erroApagadoEmOutroAparelho

        let contextoGastos = contextoNovo()
        let gastos = ((try? contextoGastos.fetch(FetchDescriptor<GastosDia>(
            predicate: #Predicate { $0.syncError == erro }
        ))) ?? []).filter { $0.dia?.ciclo?.userId == userId }
        if !gastos.isEmpty {
            for gasto in gastos { descartar(gasto, em: contextoGastos) }
            salvar(contextoGastos, etapa: "descartarAntigos-gastos")
        }

        let contextoDias = contextoNovo()
        let dias = ((try? contextoDias.fetch(FetchDescriptor<DiaSoftex>(
            predicate: #Predicate { $0.syncError == erro }
        ))) ?? []).filter { $0.ciclo?.userId == userId }
        if !dias.isEmpty {
            for dia in dias { descartar(dia, em: contextoDias) }
            salvar(contextoDias, etapa: "descartarAntigos-dias")
        }

        if !gastos.isEmpty || !dias.isEmpty {
            logger.info("Descartados \(gastos.count, privacy: .public) gasto(s) e \(dias.count, privacy: .public) dia(s) apagados em outro aparelho")
        }
    }

    // MARK: - Viagem compartilhada

    /// Guarda a frase para a tela (uma vez). Nada com a sessão encerrada.
    private func avisar(_ aviso: AvisoDaViagem) {
        guard sessaoAindaVale(), let userId = sessao?.userId else { return }
        avisos.guardar(aviso, userId: userId)
    }

    /// "Só quem criou a viagem pode fazer isso.", uma vez por viagem e `sync`.
    private func avisarSoODono(cicloUUID: UUID, titulo: String) {
        guard avisadasSoODonoNesteSync.insert(cicloUUID).inserted else { return }
        avisar(.soODono(titulo: titulo))
    }

    /// A pessoa saiu ou foi removida da viagem compartilhada: a viagem sai do
    /// aparelho inteira (a cascata leva dias e gastos, inclusive os que não
    /// tinham subido) e fica a frase "Você não participa mais desta viagem.",
    /// com a contagem dos gastos lançados aqui que ainda não tinham subido.
    private func descartarViagemDeQuemSaiu(_ cicloUUID: UUID, etapa: String) {
        guard viagensDescartadasNesteSync.insert(cicloUUID).inserted else { return }
        var aviso: AvisoDaViagem?
        gravarCiclo(cicloUUID, etapa: etapa) { ciclo, contexto in
            let naoEnviados = (ciclo.dias ?? [])
                .filter { $0.deletadoEm == nil }
                .flatMap(\.gastos)
                .filter { $0.deletadoEm == nil && ($0.backendId == nil || $0.syncStatus != .synced) }
                .count
            aviso = .naoParticipaMais(titulo: ciclo.titulo, gastosNaoEnviados: naoEnviados)
            descartar(ciclo, em: contexto)
        }
        if let aviso { avisar(aviso) }
        logger.info("\(etapa, privacy: .public): viagem compartilhada descartada (a conta não participa mais)")
    }

    /// O que o `GET /ciclos/{id}` disse depois de um 404 num item de viagem
    /// compartilhada.
    nonisolated private enum SaidaDaViagem {
        /// 404 da API: a conta saiu ou foi removida. A viagem já saiu do aparelho.
        case saiu
        /// A viagem foi lida: o 404 era de outra coisa (o dia apagado pelo
        /// dono). O item segue a regra de sempre.
        case continua
        /// Não deu para perguntar agora (rede, limite, iPhone trancado,
        /// troca de conta): o item espera, sem contar tentativa.
        case naoSei
    }

    /// Um 404 num item de viagem compartilhada pode ser só o dia apagado pelo
    /// dono, ou a pessoa ter saído/sido removida. O `GET /ciclos/{id}`
    /// decide: 404 da API confirma a saída e descarta a viagem
    /// (`descartarViagemDeQuemSaiu`). Uma pergunta por viagem e `sync`.
    private func saidaDaViagem(cicloUUID: UUID, cicloBackendId: Int, etapa: String) async -> SaidaDaViagem {
        if let saiu = saidaConfirmadaNesteSync[cicloBackendId] {
            if saiu { descartarViagemDeQuemSaiu(cicloUUID, etapa: etapa) }
            return saiu ? .saiu : .continua
        }
        guard await mesmoUsuario() else { return .naoSei }
        do {
            _ = try await chamarAPI(para: .item(cicloUUID)) {
                try await api.fetchCicloById(cicloId: cicloBackendId)
            }
            guard await mesmoUsuario() else { return .naoSei }
            saidaConfirmadaNesteSync[cicloBackendId] = false
            return .continua
        } catch {
            guard await mesmoUsuario() else { return .naoSei }
            let classe = PoliticaDeReenvio.classificar(error)
            if freia(classe) { return .naoSei }
            guard classe == .naoEncontrado else {
                registrarFalha("saidaDaViagem: releitura da viagem falhou", error)
                return .naoSei
            }
            saidaConfirmadaNesteSync[cicloBackendId] = true
            descartarViagemDeQuemSaiu(cicloUUID, etapa: etapa)
            return .saiu
        }
    }

    /// Desfaz a edição da viagem que o convidado não pode fazer: relê a
    /// viagem no servidor e volta os campos para os de lá (`.desfeito`, sem
    /// contar tentativa nem virar falha), com o aviso "Só quem criou…". Se
    /// a releitura der 404, a pessoa não participa mais e a viagem sai do
    /// aparelho. Se falhar por outro motivo, a viagem fica `.synced` e a
    /// próxima leitura da lista traz os campos do servidor.
    private func desfazerEdicaoDaViagem(_ cicloUUID: UUID, backendId: Int, titulo: String, agora: Date) async {
        guard await mesmoUsuario() else { return }
        var lida: CicloSoftex?
        do {
            lida = try await chamarAPI(para: .item(cicloUUID)) {
                try await api.fetchCicloById(cicloId: backendId)
            }
            guard await mesmoUsuario() else { return }
        } catch {
            guard await mesmoUsuario() else { return }
            let classe = PoliticaDeReenvio.classificar(error)
            if classe == .naoEncontrado {
                saidaConfirmadaNesteSync[backendId] = true
                descartarViagemDeQuemSaiu(cicloUUID, etapa: "desfazerEdicaoDaViagem-404")
                return
            }
            if freia(classe) {
                // Sem a releitura agora: tenta de novo daqui a pouco.
                gravarCiclo(cicloUUID, etapa: "desfazerEdicaoDaViagem-limite") { atual, _ in
                    aplicar(.aguardandoLimite, em: atual, agora: agora)
                }
                return
            }
            registrarFalha("desfazerEdicaoDaViagem: releitura falhou", error)
        }
        gravarCiclo(cicloUUID, etapa: "desfazerEdicaoDaViagem") { atual, _ in
            if let lida {
                atual.titulo = lida.titulo
                atual.valor_total = lida.valor_total
                atual.periodo = lida.periodo
                atual.diaria = lida.diaria
                atual.moeda = lida.moeda
                atual.receberParticipantesDoServidor(de: lida)
                atual.receberCompartilhamentoDoServidor(de: lida)
            }
            aplicar(.desfeito, em: atual, agora: agora)
            if let lida { atual.receberGastoTotalDoServidor(lida.gasto_total) }
        }
        avisarSoODono(cicloUUID: cicloUUID, titulo: lida?.titulo ?? titulo)
    }

    /// Desfaz a exclusão (do dia ou da viagem) que o convidado não pode
    /// fazer: o item volta a valer (o `DELETE` nunca saiu, ou o servidor o
    /// recusou com 403). Os gastos do dia que saíram junto com ele voltam e
    /// o valor deles volta ao total da viagem. Sem contar tentativa.
    private func desfazerExclusao(_ apagado: Apagado, agora: Date) {
        switch apagado {
        case .dia(let dia):
            dia.deletadoEm = nil
            aplicar(.desfeito, em: dia, agora: agora)
            for gasto in dia.gastos where gasto.deletadoEm != nil && gasto.syncStatus != .synced {
                gasto.deletadoEm = nil
                aplicar(.desfeito, em: gasto, agora: agora)
                dia.ciclo?.gasto_total += gasto.valor
            }
            if let ciclo = dia.ciclo { avisarSoODono(cicloUUID: ciclo.id, titulo: ciclo.titulo) }
        case .ciclo(let ciclo):
            ciclo.deletadoEm = nil
            aplicar(.desfeito, em: ciclo, agora: agora)
            avisarSoODono(cicloUUID: ciclo.id, titulo: ciclo.titulo)
        case .gasto(let gasto):
            // O convidado pode apagar gasto; um 403 aqui não deveria vir.
            // Mesmo assim: o gasto volta e a próxima leitura confirma.
            gasto.deletadoEm = nil
            aplicar(.desfeito, em: gasto, agora: agora)
            gasto.dia?.ciclo?.gasto_total += gasto.valor
            if let ciclo = gasto.dia?.ciclo { avisarSoODono(cicloUUID: ciclo.id, titulo: ciclo.titulo) }
        }
    }

    // MARK: - Sync

    func sync(agora: Date, sessao: SessaoDeSync, forcar: Bool = false) async -> Int {
        await entrarNaFila()
        defer { sairDaFila() }

        let userId = sessao.userId
        let maxPassadas = 5

        self.sessao = sessao
        aguardandoAssinaturaNesteSync = []
        limiteAtingidoNesteSync = false
        tokenIndisponivelNesteSync = false
        servidorForaNesteSync = false
        contadorServidorFora = PoliticaDeReenvio.ContadorDeServidorFora()
        usuarioTrocouNesteSync = false
        viagensDescartadasNesteSync = []
        saidaConfirmadaNesteSync = [:]
        avisadasSoODonoNesteSync = []
        defer { self.sessao = nil }

        // Já trocou antes de começar (pedido que esperou na fila): nada roda.
        guard sessaoAindaVale() else { return contarPendentes(agora: agora, userId: userId) }
        descartarAntigosApagadosEmOutroAparelho(userId: userId)

        var pendentesDepois = 0
        for passada in 0..<maxPassadas {
            mudouDuranteEnvio = false
            let pendentesAntes = contarPendentes(agora: agora, userId: userId)
            logger.info("SyncActor: passada \(passada, privacy: .public), pendentesAntes=\(pendentesAntes, privacy: .public)")
            await syncCiclos(agora: agora, userId: userId, forcar: forcar)
            await syncDias(agora: agora, userId: userId, forcar: forcar)
            await syncGastos(agora: agora, userId: userId, forcar: forcar)
            await syncComprovantes(agora: agora, userId: userId, forcar: forcar)
            await syncDeletions(agora: agora, userId: userId, forcar: forcar)
            pendentesDepois = contarPendentes(agora: agora, userId: userId)
            logger.info("SyncActor: passada \(passada, privacy: .public), pendentesDepois=\(pendentesDepois, privacy: .public), mudouDuranteEnvio=\(self.mudouDuranteEnvio, privacy: .public)")
            if limiteAtingidoNesteSync {
                logger.info("SyncActor: limite por minuto (429) atingido, passadas restantes canceladas")
                break
            }
            if tokenIndisponivelNesteSync {
                logger.info("SyncActor: token ilegível (iPhone trancado), passadas restantes canceladas")
                break
            }
            if servidorForaNesteSync {
                // Sem texto do gasto/erro aqui: o log não carrega conteúdo do usuário.
                logger.info("SyncActor: servidor fora (3 falhas seguidas), passadas restantes canceladas")
                break
            }
            if !sessaoAindaVale() {
                logger.info("SyncActor: sessão encerrada, passadas restantes canceladas")
                break
            }
            if mudouDuranteEnvio { continue }
            if pendentesDepois == 0 || pendentesDepois >= pendentesAntes { break }
        }
        return pendentesDepois
    }

    /// Só a contagem dos pendentes, sem rodar nenhuma etapa nem chamar a API.
    /// O `SyncManager` usa para atualizar `pendentesRestantes` quando o sync
    /// não pode rodar (sem conexão) — a regra de contagem é a mesma do `sync`.
    func pendentes(userId: String) -> Int {
        contarPendentes(agora: .now, userId: userId)
    }

    private func contarPendentes(agora: Date, userId: String) -> Int {
        let contexto = contextoNovo()
        let synced = SyncStatus.synced.rawValue
        let cicloDesc = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.syncStatusRaw != synced && $0.deletadoEm == nil && $0.userId == userId }
        )
        var diaDesc = FetchDescriptor<DiaSoftex>(
            predicate: #Predicate { $0.syncStatusRaw != synced && $0.deletadoEm == nil }
        )
        diaDesc.relationshipKeyPathsForPrefetching = [\.ciclo]
        var gastoDesc = FetchDescriptor<GastosDia>(
            predicate: #Predicate { $0.syncStatusRaw != synced && $0.deletadoEm == nil }
        )
        gastoDesc.relationshipKeyPathsForPrefetching = [\.dia]
        let ciclos = (try? contexto.fetchCount(cicloDesc)) ?? 0
        let todosDias = (try? contexto.fetch(diaDesc)) ?? []
        let todosGastos = (try? contexto.fetch(gastoDesc)) ?? []
        // T8: filho de um pai já marcado como apagado não conta como pendente
        // nem é enviado — o DELETE do pai (syncDeletions) apaga tudo em
        // cascata no servidor. Filtro em memória: #Predicate não atravessa
        // relacionamentos opcionais.
        let dias = todosDias.filter {
            $0.ciclo?.userId == userId && $0.ciclo?.deletadoEm == nil
        }.count
        let gastos = todosGastos.filter {
            $0.dia?.ciclo?.userId == userId
                && $0.dia?.deletadoEm == nil
                && $0.dia?.ciclo?.deletadoEm == nil
        }.count
        return ciclos + dias + gastos
    }

    // MARK: - Ciclos

    private func sincronizarEdicaoCiclo(
        _ ciclo: CicloSoftex,
        contexto: ModelContext,
        agora: Date,
        forcar: Bool = false
    ) async {
        guard let backendId = ciclo.backendId, deveTentar(ciclo, agora: agora, forcar: forcar) else {
            logger.info("sincronizarEdicaoCiclo: pulado backendId=\(String(describing: ciclo.backendId), privacy: .public)")
            return
        }

        logger.info("sincronizarEdicaoCiclo: iniciando backendId=\(backendId, privacy: .public) titulo=\(ciclo.titulo, privacy: .private)")

        let cicloUUID = ciclo.id
        let tituloLocal = ciclo.titulo
        let eraConvidado = ciclo.ehConvidado

        // Viagem compartilhada: só o dono edita a viagem. O `PUT` nem sai —
        // o servidor recusaria com 403 — e a edição local é desfeita.
        if eraConvidado {
            await desfazerEdicaoDaViagem(cicloUUID, backendId: backendId, titulo: tituloLocal, agora: agora)
            return
        }

        let foto = FotoCiclo(ciclo)
        // Título cortado só no corpo (itens já gravados com mais de 100 no
        // aparelho): o model e a FotoCiclo ficam com o título original.
        let updateRequest = CicloUpdateRequest(
            titulo: LimiteTexto.titulo(ciclo.titulo),
            valor_total: ciclo.valor_total,
            diaria: ciclo.diaria,
            periodo: ciclo.periodo,
            moeda: ciclo.moeda,
            participantes: ciclo.participantesParaEnvio
        )

        guard await mesmoUsuario() else { return }
        do {
            // A edição do ciclo não envia mais a lista de dias: o PUT /dias/lote
            // apagava no servidor (com os gastos) os dias que este aparelho não
            // conhecia. Dia novo sobe pelo syncDias e dia removido pelo
            // syncDeletions. Ver T3 em docs/revisao-sync-offline-ios.md.
            let cicloEditado = try await chamarAPI(para: .item(cicloUUID)) {
                try await api.putCiclo(cicloId: backendId, request: updateRequest)
            }
            guard await mesmoUsuario() else { return }
            logger.info("sincronizarEdicaoCiclo: PUT ok backendId=\(backendId, privacy: .public)")

            gravarCiclo(cicloUUID, etapa: "sincronizarEdicaoCiclo") { atual, _ in
                if FotoCiclo(atual) == foto {
                    atual.titulo = cicloEditado.titulo
                    atual.valor_total = cicloEditado.valor_total
                    atual.periodo = cicloEditado.periodo
                    atual.diaria = cicloEditado.diaria
                    // Sem grupo no aparelho o PUT não manda a chave e o
                    // servidor devolve o grupo que tem: ele entra aqui
                    // (`null` tira). Resposta sem a chave (servidor que não
                    // conhece o campo) mantém o grupo do aparelho.
                    atual.receberParticipantesDoServidor(de: cicloEditado)
                    aplicar(.sucesso, em: atual, agora: agora)
                } else {
                    // Editado durante o envio: os campos locais são os novos.
                    aplicar(.mudouDuranteEnvio, em: atual, agora: agora)
                }
                // Gasto/dia ainda não enviado (sobe nas etapas seguintes): o
                // total do servidor não o conta e o local fica.
                atual.receberGastoTotalDoServidor(cicloEditado.gasto_total)
                // Papel e membros vêm só do servidor.
                atual.receberCompartilhamentoDoServidor(de: cicloEditado)
            }
        } catch {
            guard await mesmoUsuario() else { return }
            let classe = PoliticaDeReenvio.classificar(error)
            if freia(classe) {
                gravarCiclo(cicloUUID, etapa: "sincronizarEdicaoCiclo-limite") { atual, _ in
                    aplicar(.aguardandoLimite, em: atual, agora: agora)
                }
                logger.info("sincronizarEdicaoCiclo: PUT recusado, limite por minuto")
                return
            }
            if classe == .semPermissao {
                // Só o dono edita a viagem (o aparelho achava que era o dono):
                // a edição é desfeita, sem backoff e sem virar falha.
                await desfazerEdicaoDaViagem(cicloUUID, backendId: backendId, titulo: tituloLocal, agora: agora)
                return
            }
            if classe == .naoEncontrado {
                // T4: a viagem foi apagada em outro aparelho — ela é
                // descartada no aparelho com os dias e gastos, sem requisição.
                descartarCiclo(cicloUUID, etapa: "sincronizarEdicaoCiclo-404")
                return
            }
            registrarFalha("sincronizarEdicaoCiclo: PUT falhou", error)
            let erro = PoliticaDeReenvio.textoDaFalha(error)
            gravarCiclo(cicloUUID, etapa: "sincronizarEdicaoCiclo-catch") { atual, _ in
                aplicar(.falha(erro), em: atual, agora: agora)
            }
        }
    }

    /// A viagem devolvida pelo `POST` não é a que foi enviada (título, total,
    /// diária, período ou moeda)? Acontece quando o servidor já tinha o
    /// `client_id` de um envio anterior, cuja resposta se perdeu, e a viagem
    /// foi editada no aparelho antes do reenvio. Sem log dos campos.
    nonisolated static func respostaDiferenteDoEnviado(_ resposta: CicloSoftex, _ enviado: CicloCreateRequest) -> Bool {
        resposta.titulo != enviado.titulo
            || resposta.valor_total != enviado.valor_total
            || resposta.diaria != enviado.diaria
            || resposta.periodo != enviado.periodo
            || resposta.moeda != enviado.moeda
    }

    private func syncCiclos(agora: Date, userId: String, forcar: Bool = false) async {
        guard !deveParar else { return }
        let contexto = contextoNovo()
        let synced = SyncStatus.synced.rawValue
        let descriptor = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { item in item.syncStatusRaw != synced && item.deletadoEm == nil && item.userId == userId },
            sortBy: [SortDescriptor(\.criadoEm)]
        )
        let todos = (try? contexto.fetch(descriptor)) ?? []
        let ciclos = todos.filter { deveTentar($0, agora: agora, forcar: forcar) }
        logger.info("syncCiclos: \(ciclos.count, privacy: .public) ciclo(s) pendente(s) para userId \(userId, privacy: .private)")

        for ciclo in ciclos {
            if deveParar { break }
            if ciclo.backendId != nil {
                await sincronizarEdicaoCiclo(ciclo, contexto: contexto, agora: agora, forcar: forcar)
                continue
            }
            if aguardandoAssinaturaNesteSync.contains(ciclo.id) { continue }

            logger.info("syncCiclos: POST ciclo clientId=\(ciclo.clientId, privacy: .private) titulo=\(ciclo.titulo, privacy: .private)")
            let cicloUUID = ciclo.id
            let foto = FotoCiclo(ciclo)
            let createRequest = CicloCreateRequest(
                client_id: ciclo.clientId,
                titulo: LimiteTexto.titulo(ciclo.titulo),
                valor_total: ciclo.valor_total,
                diaria: ciclo.diaria,
                periodo: ciclo.periodo,
                moeda: ciclo.moeda,
                participantes: ciclo.participantesParaEnvio,
                criado_em: ciclo.criadoEm
            )
            guard await mesmoUsuario() else { break }
            do {
                let response = try await chamarAPI(para: .item(cicloUUID)) {
                    try await api.postCiclo(request: createRequest)
                }
                guard await mesmoUsuario() else { break }
                // Deduplicado pelo `client_id`: um POST anterior chegou ao
                // servidor (resposta perdida) e a viagem foi editada depois. A
                // resposta traz a versão antiga; o `PUT` da passada seguinte
                // manda a nova.
                let servidorTemOutraVersao = Self.respostaDiferenteDoEnviado(response, createRequest)
                gravarCiclo(cicloUUID, etapa: "syncCiclos") { atual, _ in
                    atual.backendId = response.backendId
                    // O `gasto_total` local fica: a viagem acabou de nascer no
                    // servidor, que ainda não tem nenhum gasto dela (os gastos
                    // só sobem com este `backendId`). Copiar o 0 da resposta
                    // apagava do total os gastos feitos sem internet, e o
                    // descarte de um 404 nos dias depois o deixava negativo.
                    let desfecho: Desfecho = FotoCiclo(atual) == foto && !servidorTemOutraVersao
                        ? .sucesso : .mudouDuranteEnvio
                    aplicar(desfecho, em: atual, agora: agora)
                }
                logger.info("syncCiclos: POST ok, backendId=\(response.backendId.map(String.init) ?? "nil", privacy: .public)")
            } catch {
                guard await mesmoUsuario() else { break }
                let classe = PoliticaDeReenvio.classificar(error)
                if classe == .assinaturaNecessaria {
                    // §3.4 de docs/assinatura.md: sem assinatura, a viagem nova
                    // espera na fila (sem backoff, sem descarte, sem logout).
                    // Os dias e gastos dela também esperam: só sobem com o
                    // backendId do ciclo. Sem `mudouDuranteEnvio`: outra
                    // passada só repetiria o 403.
                    aguardandoAssinaturaNesteSync.insert(cicloUUID)
                    gravarCiclo(cicloUUID, etapa: "syncCiclos-assinatura") { atual, _ in
                        aplicar(.aguardandoAssinatura, em: atual, agora: agora)
                    }
                    logger.info("syncCiclos: POST recusado, assinatura necessária")
                    continue
                }
                if freia(classe) {
                    gravarCiclo(cicloUUID, etapa: "syncCiclos-limite") { atual, _ in
                        aplicar(.aguardandoLimite, em: atual, agora: agora)
                    }
                    logger.info("syncCiclos: POST recusado, limite por minuto")
                    break
                }
                let erro = PoliticaDeReenvio.textoDaFalha(error)
                gravarCiclo(cicloUUID, etapa: "syncCiclos-catch") { atual, _ in
                    aplicar(.falha(erro), em: atual, agora: agora)
                }
                registrarFalha("syncCiclos: POST falhou", error)
            }
        }
    }

    // MARK: - Dias

    private func syncDias(agora: Date, userId: String, forcar: Bool = false) async {
        guard !deveParar else { return }
        let contexto = contextoNovo()
        let synced = SyncStatus.synced.rawValue
        let descriptor = FetchDescriptor<DiaSoftex>(
            predicate: #Predicate { item in item.syncStatusRaw != synced && item.deletadoEm == nil },
            sortBy: [SortDescriptor(\.criadoEm)]
        )
        let todos = (try? contexto.fetch(descriptor)) ?? []
        // T8: dia de ciclo apagado não sobe — o DELETE do ciclo o remove em cascata.
        let candidatos = todos.filter {
            $0.ciclo?.userId == userId && $0.ciclo?.deletadoEm == nil
                && deveTentar($0, agora: agora, forcar: forcar)
        }
        // Viagem compartilhada: só o dono cria dia. O `POST` nem sai (o
        // servidor recusaria com 403) e o dia criado aqui é desfeito.
        let deConvidado = candidatos.filter { $0.ciclo?.ehConvidado == true }
        if !deConvidado.isEmpty {
            desfazerDiasDeConvidado(deConvidado.map(\.id), agora: agora)
        }
        let dias = candidatos.filter { $0.ciclo?.ehConvidado != true }

        // Um pedido por viagem (em partes de `maxDiasPorLote`). Dia cujo ciclo
        // ainda não tem backendId espera a próxima passada.
        var porCiclo: [Int: [DiaSoftex]] = [:]
        var ordemCiclos: [Int] = []
        for dia in dias {
            guard let cicloId = dia.ciclo?.backendId else { continue }
            if porCiclo[cicloId] == nil { ordemCiclos.append(cicloId) }
            porCiclo[cicloId, default: []].append(dia)
        }
        logger.info("syncDias: \(dias.count, privacy: .public) dia(s) pendente(s) em \(ordemCiclos.count, privacy: .public) viagem(ns)")

        for cicloId in ordemCiclos {
            if deveParar { break }
            let lote = porCiclo[cicloId] ?? []
            for inicio in stride(from: 0, to: lote.count, by: Self.maxDiasPorLote) {
                if deveParar { break }
                let parte = Array(lote[inicio..<min(inicio + Self.maxDiasPorLote, lote.count)])
                await enviarDiasEmLote(parte, cicloId: cicloId, agora: agora)
            }
        }
    }

    /// Desfaz os dias pendentes que o convidado não pode criar: o dia que
    /// nunca subiu sai do aparelho (com o que estiver nele, como o descarte
    /// do 404); o que já tem `backendId` volta a valer o do servidor
    /// (`.desfeito`). Sem requisição, sem tentativa, com o aviso "Só quem
    /// criou…".
    private func desfazerDiasDeConvidado(_ ids: [UUID], agora: Date) {
        for uuid in ids {
            var viagem: (id: UUID, titulo: String)?
            gravar(FetchDescriptor<DiaSoftex>(predicate: #Predicate { $0.id == uuid }), etapa: "syncDias-convidado") { dia, contexto in
                if let ciclo = dia.ciclo { viagem = (id: ciclo.id, titulo: ciclo.titulo) }
                if dia.backendId == nil {
                    descartar(dia, em: contexto)
                } else {
                    aplicar(.desfeito, em: dia, agora: agora)
                }
            }
            if let viagem { avisarSoODono(cicloUUID: viagem.id, titulo: viagem.titulo) }
        }
    }

    /// Envia um pedaço de dias da mesma viagem (até `maxDiasPorLote`) num POST
    /// só. Cada dia da resposta casa pelo `client_id`, não pela posição: o que
    /// não voltou falha sozinho, sem derrubar os outros.
    private func enviarDiasEmLote(_ dias: [DiaSoftex], cicloId: Int, agora: Date) async {
        /// Foto do que foi enviado de cada dia, tirada antes do `await`.
        struct Envio {
            let uuid: UUID
            let clientId: String
            let foto: FotoDia
            let saldoEnviado: Decimal
            /// O dia já tinha `backendId` antes do envio (reenvio depois de
            /// mudança no meio do caminho): o saldo devolvido não é ajuste
            /// inicial — é o saldo sem os gastos locais que ainda não
            /// subiram, então a reconciliação não roda e o local fica.
            let tinhaBackendId: Bool
        }
        let envios = dias.map {
            Envio(uuid: $0.id, clientId: $0.clientId, foto: FotoDia($0), saldoEnviado: $0.saldo, tinhaBackendId: $0.backendId != nil)
        }
        let pedidos = dias.map { DiaLoteRequest(clientId: $0.clientId, dia: $0.diaCivil) }
        guard await mesmoUsuario() else { return }
        do {
            let alvo = PoliticaDeReenvio.AlvoDoEnvio.loteDias(cicloId: cicloId, ids: dias.map(\.id))
            let resposta = try await chamarAPI(para: alvo) {
                try await api.postDiasLote(cicloId: cicloId, dias: pedidos)
            }
            guard await mesmoUsuario() else { return }
            var porClientId: [String: DiaSoftex] = [:]
            for remoto in resposta { porClientId[remoto.clientId] = remoto }
            for envio in envios {
                guard let remoto = porClientId[envio.clientId] else {
                    gravarDia(envio.uuid, etapa: "syncDias-ausente") { atual in
                        aplicar(.falha("Falha ao sincronizar dia"), em: atual, agora: agora)
                    }
                    continue
                }
                gravarDia(envio.uuid, etapa: "syncDias") { atual in
                    atual.backendId = remoto.backendId
                    // A foto compara o que o usuário tem agora com o que foi
                    // enviado — ANTES de aplicar a resposta. O dia é comparado
                    // como data de calendário (`docs/fuso-horario.md` §3,
                    // item 6): servidor antigo que devolve outra meia-noite do
                    // mesmo dia não marca "mudou durante o envio".
                    let mesmaFoto = FotoDia(atual) == envio.foto
                    let usuarioMexeuNoSaldo = atual.saldo != envio.saldoEnviado
                    // Reconcilia saldo com servidor só na criação (o backend
                    // pode ajustar o inicial) e se o usuário não mexeu no
                    // saldo durante o envio. Dia que já tinha `backendId`
                    // devolve o saldo de antes de gastos locais ainda não
                    // enviados — reconciliar aqui apagava o gasto da tela até
                    // a próxima leitura da lista.
                    if !usuarioMexeuNoSaldo && !envio.tinhaBackendId {
                        atual.saldo = remoto.saldo
                    }
                    // `data_local` da resposta manda: só substitui se o usuário
                    // não mexeu na data no meio do envio. Mexendo, a passada
                    // seguinte converge (o `data_local` reenviado é o mesmo).
                    if atual.diaCivil == envio.foto.dia {
                        atual.diaCivil = remoto.diaCivil
                    }
                    // diaId dos gastos é derivado de dia?.backendId — não precisa atualizar manualmente
                    let desfecho: Desfecho = mesmaFoto && !usuarioMexeuNoSaldo ? .sucesso : .mudouDuranteEnvio
                    aplicar(desfecho, em: atual, agora: agora)
                }
            }
        } catch {
            guard await mesmoUsuario() else { return }
            let classe = PoliticaDeReenvio.classificar(error)
            if freia(classe) {
                for envio in envios {
                    gravarDia(envio.uuid, etapa: "syncDias-limite") { atual in
                        aplicar(.aguardandoLimite, em: atual, agora: agora)
                    }
                }
                return
            }
            if classe == .semPermissao {
                // Só o dono cria dia: o lote é desfeito, sem backoff.
                desfazerDiasDeConvidado(envios.map(\.uuid), agora: agora)
                return
            }
            if classe == .naoEncontrado {
                // T4: a viagem foi apagada em outro aparelho — os dias do lote
                // (com os gastos) são descartados no aparelho, sem requisição.
                for envio in envios {
                    descartarDia(envio.uuid, etapa: "syncDias-404")
                }
                return
            }
            registrarFalha("syncDias: POST em lote falhou", error)
            let erro = PoliticaDeReenvio.textoDaFalha(error)
            for envio in envios {
                gravarDia(envio.uuid, etapa: "syncDias-catch") { atual in
                    aplicar(.falha(erro), em: atual, agora: agora)
                }
            }
        }
    }

    // MARK: - Gastos

    /// A viagem de um gasto, lida antes do envio (o objeto da viagem pode
    /// sair do banco no meio da etapa).
    nonisolated private struct ViagemDoGasto {
        let uuid: UUID?
        let backendId: Int?
        let convidado: Bool
        let titulo: String
    }

    private func syncGastos(agora: Date, userId: String, forcar: Bool = false) async {
        guard !deveParar else { return }
        let contexto = contextoNovo()
        let synced = SyncStatus.synced.rawValue
        let descriptor = FetchDescriptor<GastosDia>(
            predicate: #Predicate { item in item.syncStatusRaw != synced && item.deletadoEm == nil },
            sortBy: [SortDescriptor(\.criadoEm)]
        )
        let todos = (try? contexto.fetch(descriptor)) ?? []
        // T8: gasto de dia ou ciclo apagado não sobe — o DELETE do pai o remove em cascata.
        // P4: o gasto parado fica de fora pelo `deveTentar`, mesmo com `forcar`.
        let gastos = todos.filter {
            $0.dia?.ciclo?.userId == userId
                && $0.dia?.deletadoEm == nil
                && $0.dia?.ciclo?.deletadoEm == nil
                && deveTentar($0, agora: agora, forcar: forcar)
        }

        // A viagem de cada gasto, lida antes de qualquer envio: se uma viagem
        // compartilhada sair do aparelho no meio da etapa (a pessoa não
        // participa mais), os gastos dela que vêm depois não são tocados.
        let viagens = gastos.map { gasto in
            ViagemDoGasto(
                uuid: gasto.dia?.ciclo?.id,
                backendId: gasto.dia?.ciclo?.backendId,
                convidado: gasto.dia?.ciclo?.ehConvidado ?? false,
                titulo: gasto.dia?.ciclo?.titulo ?? ""
            )
        }

        for (gasto, viagem) in zip(gastos, viagens) {
            if deveParar { break }
            if let uuid = viagem.uuid, viagensDescartadasNesteSync.contains(uuid) { continue }
            guard let diaIdReal = gasto.dia?.backendId else {
                continue
            }

            let gastoUUID = gasto.id
            let foto = FotoGasto(gasto)
            let estavaNoServidor = gasto.backendId != nil
            guard await mesmoUsuario() else { break }
            do {
                let response: GastosDia
                if let backendId = gasto.backendId {
                    let updateRequest = GastoUpdateRequest(
                        titulo: LimiteTexto.titulo(gasto.titulo),
                        valor: gasto.valor,
                        categoria: gasto.categoria,
                        dia_id: diaIdReal,
                        moeda_original: gasto.moedaOriginal,
                        valor_original: gasto.valorOriginal,
                        cotacao: gasto.cotacao,
                        divisao: gasto.divisaoParaEnvio,
                        omitirDivisao: gasto.divisaoARefazer,
                        pago_por: gasto.quemPagou,
                        enviarPagoPor: gasto.pagoPorMexido
                    )
                    response = try await chamarAPI(para: .item(gastoUUID)) {
                        try await api.putGasto(gastoId: backendId, request: updateRequest)
                    }
                } else {
                    let createRequest = GastoCreateRequest(
                        client_id: gasto.clientId,
                        titulo: LimiteTexto.titulo(gasto.titulo),
                        valor: gasto.valor,
                        categoria: gasto.categoria,
                        dia_id: diaIdReal,
                        moeda_original: gasto.moedaOriginal,
                        valor_original: gasto.valorOriginal,
                        cotacao: gasto.cotacao,
                        divisao: gasto.divisaoParaEnvio,
                        omitirDivisao: gasto.divisaoARefazer,
                        pago_por: gasto.quemPagou,
                        criado_em: gasto.criadoEm
                    )
                    response = try await chamarAPI(para: .item(gastoUUID)) {
                        try await api.postGasto(request: createRequest)
                    }
                    guard response.backendId != nil else {
                        throw URLError(.cannotParseResponse)
                    }
                }
                guard await mesmoUsuario() else { break }
                gravarGasto(gastoUUID, etapa: "syncGastos") { atual in
                    // Sempre grava o backendId, mesmo se mudou: senão o POST se repetiria.
                    if let novoId = response.backendId { atual.backendId = novoId }
                    atual.comprovanteUrl = response.comprovanteUrl
                    atual.copiarOpenFinance(de: response)
                    // Quem lançou é do servidor (no `POST`, a conta logada).
                    atual.receberLancadoPorDoServidor(de: response)
                    let mudou = FotoGasto(atual) != foto
                    // A marca "quem pagou" subiu como está: o próximo PUT não
                    // manda mais a chave. Mexida durante o envio, fica ligada.
                    if !mudou { atual.pagoPorMexido = false }
                    // Com nota pendente, o gasto espera o `syncComprovantes`.
                    aplicar(EnvioDeComprovante.desfechoDoGasto(atual, mudou: mudou), em: atual, agora: agora)
                }
            } catch {
                guard await mesmoUsuario() else { break }
                let classe = PoliticaDeReenvio.classificar(error)
                if freia(classe) {
                    gravarGasto(gastoUUID, etapa: "syncGastos-limite") { atual in
                        aplicar(.aguardandoLimite, em: atual, agora: agora)
                    }
                    break
                }
                if classe == .semPermissao {
                    // O convidado pode lançar e editar gasto; um 403 aqui é o
                    // servidor dizendo que não. Gasto novo sai do aparelho; o
                    // editado volta a valer o do servidor na próxima leitura.
                    // Sem backoff e sem virar falha.
                    if estavaNoServidor {
                        gravarGasto(gastoUUID, etapa: "syncGastos-403") { atual in
                            aplicar(.desfeito, em: atual, agora: agora)
                        }
                    } else {
                        descartarGasto(gastoUUID, etapa: "syncGastos-403")
                    }
                    if let uuid = viagem.uuid { avisarSoODono(cicloUUID: uuid, titulo: viagem.titulo) }
                    continue
                }
                if classe == .naoEncontrado, viagem.convidado,
                   let cicloUUID = viagem.uuid, let cicloBackendId = viagem.backendId {
                    let saida = await saidaDaViagem(cicloUUID: cicloUUID, cicloBackendId: cicloBackendId,
                                                    etapa: "syncGastos-404-convidado")
                    // `.saiu`: a viagem inteira já saiu do aparelho, com a
                    // frase para a tela. `.naoSei`: o gasto espera, sem
                    // descarte e sem contar tentativa.
                    if saida == .saiu { continue }
                    if saida == .naoSei {
                        gravarGasto(gastoUUID, etapa: "syncGastos-404-sem-confirmar") { atual in
                            aplicar(.aguardandoLimite, em: atual, agora: agora)
                        }
                        continue
                    }
                }
                if classe == .naoEncontrado && !estavaNoServidor {
                    // T4: o dia do POST foi apagado em outro aparelho — o gasto
                    // novo não existe no servidor e é descartado no aparelho.
                    descartarGasto(gastoUUID, etapa: "syncGastos-404")
                } else {
                    registrarFalha("syncGastos: envio falhou", error)
                    let erro = classe == .naoEncontrado && estavaNoServidor
                        ? PoliticaDeReenvio.erroGastoNaoEncontrado
                        : PoliticaDeReenvio.textoDaFalha(error)
                    // P4: a 3ª recusa de conteúdo para o gasto.
                    let conteudo = PoliticaDeReenvio.ehErroDeConteudo(error)
                    gravarGasto(gastoUUID, etapa: "syncGastos-catch") { atual in
                        let desfecho = PoliticaDeReenvio.desfechoDaFalhaDoGasto(
                            erroDeConteudo: conteudo, mudou: FotoGasto(atual) != foto,
                            tentativasAntes: atual.tentativas, mensagem: erro
                        )
                        aplicar(desfecho, em: atual, agora: agora)
                    }
                }
            }
        }
    }

    // MARK: - Comprovantes (a regra mora no `EnvioDeComprovante`)

    private func syncComprovantes(agora: Date, userId: String, forcar: Bool = false) async {
        guard !deveParar else { return }
        let contexto = contextoNovo()
        let synced = SyncStatus.synced.rawValue
        let descriptor = FetchDescriptor<GastosDia>(
            predicate: #Predicate { item in
                item.syncStatusRaw != synced &&
                (item.comprovanteDataCriptografado != nil || item.comprovanteParaRemover) &&
                item.deletadoEm == nil
            },
            sortBy: [SortDescriptor(\.criadoEm)]
        )
        let todos = (try? contexto.fetch(descriptor)) ?? []
        // T8: comprovante de gasto de dia ou ciclo apagado não sobe — o DELETE
        // do pai remove tudo em cascata.
        let gastos = todos.filter {
            $0.dia?.ciclo?.userId == userId
                && $0.dia?.deletadoEm == nil
                && $0.dia?.ciclo?.deletadoEm == nil
                && $0.backendId != nil
                && deveTentar($0, agora: agora, forcar: forcar)
        }

        let viagens = gastos.map { gasto in
            ViagemDoGasto(
                uuid: gasto.dia?.ciclo?.id,
                backendId: gasto.dia?.ciclo?.backendId,
                convidado: gasto.dia?.ciclo?.ehConvidado ?? false,
                titulo: gasto.dia?.ciclo?.titulo ?? ""
            )
        }

        for (gasto, viagem) in zip(gastos, viagens) {
            if deveParar { break }
            if let uuid = viagem.uuid, viagensDescartadasNesteSync.contains(uuid) { continue }
            guard let backendId = gasto.backendId else { continue }
            let gastoUUID = gasto.id
            let foto = FotoGasto(gasto)
            do {
                try await sincronizarComprovante(gasto, backendId: backendId, foto: foto, agora: agora)
            } catch {
                guard await mesmoUsuario() else { break }
                let classe = PoliticaDeReenvio.classificar(error)
                if freia(classe) {
                    gravarGasto(gastoUUID, etapa: "syncComprovantes-limite") { atual in
                        aplicar(.aguardandoLimite, em: atual, agora: agora)
                    }
                    break
                }
                if classe == .naoEncontrado, viagem.convidado,
                   let cicloUUID = viagem.uuid, let cicloBackendId = viagem.backendId {
                    let saida = await saidaDaViagem(cicloUUID: cicloUUID, cicloBackendId: cicloBackendId,
                                                    etapa: "syncComprovantes-404-convidado")
                    if saida == .saiu { continue }
                    if saida == .naoSei {
                        gravarGasto(gastoUUID, etapa: "syncComprovantes-404-sem-confirmar") { atual in
                            aplicar(.aguardandoLimite, em: atual, agora: agora)
                        }
                        continue
                    }
                }
                registrarFalha("syncComprovantes: envio falhou", error)
                let erro = PoliticaDeReenvio.textoDaFalha(error)
                // P4: a 3ª recusa de conteúdo (ex.: 413, nota grande demais) para o gasto.
                let conteudo = PoliticaDeReenvio.ehErroDeConteudo(error)
                gravarGasto(gastoUUID, etapa: "syncComprovantes-catch") { atual in
                    let desfecho = PoliticaDeReenvio.desfechoDaFalhaDoGasto(
                        erroDeConteudo: conteudo, mudou: FotoGasto(atual) != foto,
                        tentativasAntes: atual.tentativas, mensagem: erro
                    )
                    aplicar(desfecho, em: atual, agora: agora)
                }
            }
        }
    }

    /// Envia (ou apaga) o comprovante e grava o resultado relendo o gasto. O
    /// passo vem do `EnvioDeComprovante.passo` (a ordem dos ramos mora lá).
    private func sincronizarComprovante(_ gasto: GastosDia, backendId: Int, foto: FotoGasto, agora: Date) async throws {
        let gastoUUID = gasto.id
        let passo = EnvioDeComprovante.passo(para: gasto, crypto: crypto)

        switch passo {
        case .enviar(let comprovanteData):
            guard await mesmoUsuario() else { return }
            let atualizado = try await chamarAPI(para: .item(gastoUUID)) {
                try await api.uploadComprovante(
                    gastoId: backendId,
                    imageData: comprovanteData,
                    mime: gasto.comprovanteMime
                )
            }
            // Erro do upload: o `catch` do `syncComprovantes` confere o usuário.
            guard await mesmoUsuario() else { return }
            gravarGasto(gastoUUID, etapa: "syncComprovantes-upload") { atual in
                let desfecho = EnvioDeComprovante.aplicarEnvio(em: atual, foto: foto, comprovanteUrl: atualizado.comprovanteUrl)
                aplicar(desfecho, em: atual, agora: agora)
            }
        case .remover:
            guard await mesmoUsuario() else { return }
            do {
                _ = try await chamarAPI(para: .item(gastoUUID)) {
                    try await api.deleteComprovante(gastoId: backendId)
                }
            } catch {
                if PoliticaDeReenvio.classificar(error) != .naoEncontrado {
                    throw error
                }
            }
            // O 404 engolido acima também passa por aqui: com outra conta
            // logada, ele não prova que a nota sumiu.
            guard await mesmoUsuario() else { return }
            gravarGasto(gastoUUID, etapa: "syncComprovantes-delete") { atual in
                aplicar(EnvioDeComprovante.aplicarRemocao(em: atual, foto: foto), em: atual, agora: agora)
            }
        case .erroDaChave(let erro):
            throw erro
        case .esperarDesbloqueio, .naoAbre:
            // Nota trancada: pode estar boa, só não abre agora — espera sem
            // falhar e sem mexer nos bytes. Nota que não abre: falha com o
            // motivo na tela e backoff; os bytes ficam e a tela oferece
            // "Descartar nota".
            gravarGasto(gastoUUID, etapa: "syncComprovantes-sem-envio") { atual in
                aplicar(EnvioDeComprovante.desfechoSemEnvio(passo, atual: atual, foto: foto), em: atual, agora: agora)
            }
        }
    }

    // MARK: - Apagar item sem backendId (T7)

    /// T7 de `docs/revisao-sync-offline-ios.md` (R7): resultado de procurar no
    /// servidor um item apagado no aparelho que ainda não tem `backendId`.
    private enum Recuperacao {
        /// O servidor tem o item (o POST idempotente devolveu o existente, ou
        /// criou agora): este é o id para o `DELETE`.
        case encontrado(Int)
        /// O item não pode estar no servidor: nunca foi enviado, ou o pai dele
        /// não existe lá (404). Basta apagar no aparelho.
        case naoExiste
        /// 429 do limite por minuto: não é falha — espera 60 s como os envios.
        case aguardandoLimite
        /// Não deu para saber agora: fica para a próxima, com backoff.
        case falhou(String)
        /// Outra conta entrou antes ou durante o POST (`mesmoUsuario`): a
        /// resposta não vale, e o item fica como estava, sem nenhuma marca.
        case usuarioTrocou
    }

    /// 404 da API: o pai não existe no servidor. `403 subscription_required`: com o
    /// servidor corrigido (AS2, §3.3 de `docs/assinatura.md`), um `client_id`
    /// que já existe devolveria o item; o 403 garante que ele não está lá.
    private func classificarRecuperacao(_ error: Error) -> Recuperacao {
        let classe = PoliticaDeReenvio.classificar(error)
        if classe == .naoEncontrado || classe == .assinaturaNecessaria { return .naoExiste }
        if freia(classe) { return .aguardandoLimite }
        registrarFalha("syncDeletions: recuperação do backendId falhou", error)
        return .falhou(PoliticaDeReenvio.textoDaFalha(error))
    }

    /// Repete o POST do gasto com o mesmo `client_id` só para descobrir o
    /// `backendId` (o servidor devolve o existente). Se o primeiro POST nunca
    /// chegou, este cria o gasto e o `DELETE` logo em seguida o remove.
    private func recuperarBackendId(_ gasto: GastosDia) async -> Recuperacao {
        // Sem dia no servidor o gasto nunca pôde subir (o syncGastos espera o dia).
        guard gasto.podeTerSidoCriadoNoServidor, let diaId = gasto.dia?.backendId else { return .naoExiste }
        let request = GastoCreateRequest(
            client_id: gasto.clientId,
            titulo: LimiteTexto.titulo(gasto.titulo),
            valor: gasto.valor,
            categoria: gasto.categoria,
            dia_id: diaId,
            moeda_original: gasto.moedaOriginal,
            valor_original: gasto.valorOriginal,
            cotacao: gasto.cotacao,
            divisao: gasto.divisaoParaEnvio,
            omitirDivisao: gasto.divisaoARefazer,
            pago_por: gasto.quemPagou,
            criado_em: gasto.criadoEm
        )
        guard await mesmoUsuario() else { return .usuarioTrocou }
        do {
            let resposta = try await chamarAPI(para: .item(gasto.id)) {
                try await api.postGasto(request: request)
            }
            guard await mesmoUsuario() else { return .usuarioTrocou }
            guard let id = resposta.backendId else { return .falhou("Resposta do servidor sem id do gasto") }
            return .encontrado(id)
        } catch {
            guard await mesmoUsuario() else { return .usuarioTrocou }
            return classificarRecuperacao(error)
        }
    }

    private func recuperarBackendId(_ dia: DiaSoftex) async -> Recuperacao {
        guard dia.podeTerSidoCriadoNoServidor, let cicloId = dia.ciclo?.backendId else { return .naoExiste }
        let request = DiaLoteRequest(clientId: dia.clientId, dia: dia.diaCivil)
        guard await mesmoUsuario() else { return .usuarioTrocou }
        do {
            // POST /dias/lote deduplica por client_id (o PUT, por data, não é usado aqui).
            let resposta = try await chamarAPI(para: .item(dia.id)) {
                try await api.postDiasLote(cicloId: cicloId, dias: [request])
            }
            guard await mesmoUsuario() else { return .usuarioTrocou }
            guard let id = resposta.first?.backendId else { return .falhou("Resposta do servidor sem id do dia") }
            return .encontrado(id)
        } catch {
            guard await mesmoUsuario() else { return .usuarioTrocou }
            return classificarRecuperacao(error)
        }
    }

    private func recuperarBackendId(_ ciclo: CicloSoftex) async -> Recuperacao {
        guard ciclo.podeTerSidoCriadoNoServidor else { return .naoExiste }
        let request = CicloCreateRequest(
            client_id: ciclo.clientId,
            titulo: LimiteTexto.titulo(ciclo.titulo),
            valor_total: ciclo.valor_total,
            diaria: ciclo.diaria,
            periodo: ciclo.periodo,
            moeda: ciclo.moeda,
            participantes: ciclo.participantesParaEnvio,
            criado_em: ciclo.criadoEm
        )
        guard await mesmoUsuario() else { return .usuarioTrocou }
        do {
            let resposta = try await chamarAPI(para: .item(ciclo.id)) {
                try await api.postCiclo(request: request)
            }
            guard await mesmoUsuario() else { return .usuarioTrocou }
            guard let id = resposta.backendId else { return .falhou("Resposta do servidor sem id da viagem") }
            return .encontrado(id)
        } catch {
            guard await mesmoUsuario() else { return .usuarioTrocou }
            return classificarRecuperacao(error)
        }
    }

    // MARK: - Deleções

    /// Resultado de um item apagado: `.parar` = o laço para (sessão encerrada).
    nonisolated private enum ResultadoDelecao {
        case seguir
        case parar
    }

    /// Item apagado no aparelho que precisa do `DELETE`.
    nonisolated private enum Apagado {
        case gasto(GastosDia)
        case dia(DiaSoftex)
        case ciclo(CicloSoftex)

        var item: any Syncavel {
            switch self {
            case .gasto(let gasto): return gasto
            case .dia(let dia): return dia
            case .ciclo(let ciclo): return ciclo
            }
        }

        var backendId: Int? {
            switch self {
            case .gasto(let gasto): return gasto.backendId
            case .dia(let dia): return dia.backendId
            case .ciclo(let ciclo): return ciclo.backendId
            }
        }

        var uuid: UUID {
            switch self {
            case .gasto(let gasto): return gasto.id
            case .dia(let dia): return dia.id
            case .ciclo(let ciclo): return ciclo.id
            }
        }

        func gravarBackendId(_ id: Int) {
            switch self {
            case .gasto(let gasto): gasto.backendId = id
            case .dia(let dia): dia.backendId = id
            case .ciclo(let ciclo): ciclo.backendId = id
            }
        }

        /// Apagar dia ou viagem de uma viagem compartilhada em que a conta é
        /// convidada: só o dono pode. Gasto o convidado apaga.
        var proibidoAoConvidado: Bool {
            switch self {
            case .gasto: return false
            case .dia(let dia): return dia.ciclo?.ehConvidado == true
            case .ciclo(let ciclo): return ciclo.ehConvidado
            }
        }
    }

    private func recuperarBackendId(_ apagado: Apagado) async -> Recuperacao {
        switch apagado {
        case .gasto(let gasto): return await recuperarBackendId(gasto)
        case .dia(let dia): return await recuperarBackendId(dia)
        case .ciclo(let ciclo): return await recuperarBackendId(ciclo)
        }
    }

    private func mandarDelete(_ apagado: Apagado, id: Int) async throws {
        switch apagado {
        case .gasto: try await api.deleteGasto(gastoId: id)
        case .dia: try await api.deleteDia(diaId: id)
        case .ciclo: try await api.deleteCiclo(cicloId: id)
        }
    }

    /// Manda o `DELETE` de um item apagado (recuperando o `backendId` se
    /// preciso, T7) e grava o desfecho nele. Os três tipos seguem a mesma regra.
    private func apagarNoServidor(_ apagado: Apagado, agora: Date) async -> ResultadoDelecao {
        let item = apagado.item
        // Viagem compartilhada: o `DELETE` do dia ou da viagem nem sai (o
        // servidor recusaria com 403); a exclusão é desfeita.
        if apagado.proibidoAoConvidado {
            desfazerExclusao(apagado, agora: agora)
            return .seguir
        }
        let id: Int
        if let backendId = apagado.backendId {
            id = backendId
        } else {
            // T7: sem backendId, mas o POST pode ter sido processado com a
            // resposta perdida. Nunca enviado: só no aparelho, sem requisição.
            switch await recuperarBackendId(apagado) {
            case .encontrado(let encontrado):
                apagado.gravarBackendId(encontrado)
                id = encontrado
            case .naoExiste:
                aplicar(.sucesso, em: item, agora: agora)
                return .seguir
            case .aguardandoLimite:
                aplicar(.aguardandoLimite, em: item, agora: agora)
                return .seguir
            case .falhou(let erro):
                aplicar(.falha(erro), em: item, agora: agora)
                return .seguir
            case .usuarioTrocou:
                // `deveParar` ligado: a volta seguinte sai do laço.
                return .seguir
            }
        }

        guard await mesmoUsuario() else { return .parar }
        do {
            try await chamarAPI(para: .item(apagado.uuid)) {
                try await mandarDelete(apagado, id: id)
            }
        } catch {
            guard await mesmoUsuario() else { return .parar }
            let classe = PoliticaDeReenvio.classificar(error)
            if freia(classe) {
                aplicar(.aguardandoLimite, em: item, agora: agora)
                return .seguir
            }
            if classe == .semPermissao {
                // Só o dono apaga dia ou viagem: a exclusão é desfeita, sem
                // backoff e sem virar falha.
                desfazerExclusao(apagado, agora: agora)
                return .seguir
            }
            if classe != .naoEncontrado {
                registrarFalha("syncDeletions: DELETE falhou", error)
                aplicar(.falha(PoliticaDeReenvio.textoDaFalha(error)), em: item, agora: agora)
                return .seguir
            }
        }
        guard await mesmoUsuario() else { return .parar }
        aplicar(.sucesso, em: item, agora: agora)
        return .seguir
    }

    private func syncDeletions(agora: Date, userId: String, forcar: Bool = false) async {
        guard !deveParar else { return }
        let modelContext = contextoNovo()
        let synced = SyncStatus.synced.rawValue

        let gastoDescriptor = FetchDescriptor<GastosDia>(
            predicate: #Predicate { item in item.syncStatusRaw != synced && item.deletadoEm != nil },
            sortBy: [SortDescriptor(\.criadoEm)]
        )

        let todosGastos = ((try? modelContext.fetch(gastoDescriptor)) ?? [])
        // Gasto apagado cujo dia (ou cuja viagem) também tem `deletadoEm` não
        // manda DELETE próprio: o servidor já o apaga em cascata junto com o
        // pai (`remover_dia` leva os gastos do dia). Ele conclui junto quando
        // o DELETE do pai termina — encerramento no fim desta etapa. Sem isso,
        // encurtar uma viagem com 100 gastos nos dias que saem fazia mais de
        // 100 pedidos e esbarrava no limite por minuto (429).
        let gastos = todosGastos
            .filter {
                $0.dia?.ciclo?.userId == userId
                    && $0.dia?.deletadoEm == nil
                    && $0.dia?.ciclo?.deletadoEm == nil
                    && deveTentar($0, agora: agora, forcar: forcar)
            }
        logger.info("syncDeletions: \(gastos.count, privacy: .public) gasto(s) para deletar")

        for gasto in gastos {
            if deveParar { break }
            if await apagarNoServidor(.gasto(gasto), agora: agora) == .parar { break }
        }

        let diaDescriptor = FetchDescriptor<DiaSoftex>(
            predicate: #Predicate { item in item.syncStatusRaw != synced && item.deletadoEm != nil },
            sortBy: [SortDescriptor(\.criadoEm)]
        )
        let todosDias = ((try? modelContext.fetch(diaDescriptor)) ?? [])
        // Mesma cascata: dia apagado de uma viagem apagada espera o `DELETE`
        // da viagem — o servidor o remove junto com ela.
        let dias = todosDias
            .filter {
                $0.ciclo?.userId == userId
                    && $0.ciclo?.deletadoEm == nil
                    && deveTentar($0, agora: agora, forcar: forcar)
            }
        logger.info("syncDeletions: \(dias.count, privacy: .public) dia(s) para deletar")

        for dia in dias {
            if deveParar { break }
            if await apagarNoServidor(.dia(dia), agora: agora) == .parar { break }
        }

        let cicloDescriptor = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { item in item.syncStatusRaw != synced && item.deletadoEm != nil && item.userId == userId },
            sortBy: [SortDescriptor(\.criadoEm)]
        )
        let ciclos = ((try? modelContext.fetch(cicloDescriptor)) ?? [])
            .filter { deveTentar($0, agora: agora, forcar: forcar) }
        logger.info("syncDeletions: \(ciclos.count, privacy: .public) ciclo(s) para deletar")

        for ciclo in ciclos {
            if deveParar { break }
            if await apagarNoServidor(.ciclo(ciclo), agora: agora) == .parar { break }
        }

        // Encerramento da cascata: o pai apagado com `.synced` já saiu do
        // servidor (sucesso ou 404 da API no DELETE, ou nunca existiu lá) e
        // levou os filhos junto — eles concluem sem DELETE próprio. Se o
        // DELETE do pai falhou, os filhos ficam como estão e saem junto na
        // próxima vez. Dias antes dos gastos: um dia recém-concluído pela
        // viagem já leva os gastos dele junto.
        for dia in todosDias where dia.syncStatus != .synced && dia.ciclo?.userId == userId {
            if let ciclo = dia.ciclo, ciclo.deletadoEm != nil, ciclo.syncStatus == .synced {
                aplicar(.sucesso, em: dia, agora: agora)
            }
        }
        for gasto in todosGastos where gasto.syncStatus != .synced && gasto.dia?.ciclo?.userId == userId {
            let diaConcluido = gasto.dia.map { $0.deletadoEm != nil && $0.syncStatus == .synced } ?? false
            let cicloConcluido = gasto.dia?.ciclo.map { $0.deletadoEm != nil && $0.syncStatus == .synced } ?? false
            if diaConcluido || cicloConcluido {
                aplicar(.sucesso, em: gasto, agora: agora)
            }
        }

        // Sessão encerrada no meio: `salvar` não grava nada (as marcas acima
        // ficam só neste contexto, que é descartado).
        salvar(modelContext, etapa: "syncDeletions")
    }
}
