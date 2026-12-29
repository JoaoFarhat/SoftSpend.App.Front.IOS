//
//  CicloViewModel.swift
//  SoftSpend
//
//  Created by Joao Victor on 27/07/26.
//

import Foundation
import Combine
import SwiftUI
import SwiftData
import os

@MainActor
final class CiclosViewModel: ObservableObject {
    @Published var allCiclos: [CicloSoftex] = []
    /// Resumos imutáveis publicados pelo `ObservadorViagens` (background). As
    /// telas de lista não observam mais os gastos de cada viagem: um gasto novo
    /// remonta só a viagem dele no ator e chega aqui como valor pronto.
    @Published private(set) var viagensObservadas: [ViagemObservada] = []
    /// `false` até a primeira leitura do observador; `true` mesmo com a lista vazia.
    @Published private(set) var viagensObservadasProntas = false
    /// `true` quando o `MainView` ligou o observador neste ViewModel.
    private(set) var observadorViagensConfigurado = false
    @Published var atualCiclo: CicloSoftex = CicloSoftex.vazio
    @Published var gastosInfo: GastosDia = GastosDia.example
    @Published var availableInfo: GastosDia = GastosDia.example
    @Published var isLoading: Bool = true
    @Published var selectedTab: Int = 0
    @Published var hasMorePages: Bool = true
    @Published var isOffline: Bool = false
    
    var modelContext: ModelContext?
    weak var errorManager: ErrorManager?
    
    private var hasLoadedOnce = false
    var index: Int = 0
    /// `antes_de` da próxima página do resumo: o menor `backendId` da página
    /// anterior (`nil` na primeira). Viagem apagada em outro aparelho no meio
    /// da leitura não desloca a próxima página, como o `skip` deslocava.
    private var proximoAntesDe: Int? = nil
    private let limit = 5

    /// Leituras das listas (resumo das viagens, dias da viagem aberta);
    /// injetável para os testes — produção usa `NetworkManager.shared`
    /// (padrão do `init`). Ver `Network/ListasAPI.swift`.
    private let api: ListasAPI
    /// Cifra da nota; injetável para os testes não dependerem do Keychain.
    private let crypto: ComprovanteCrypto

    /// Conectividade consultada antes de chamar a rede; injetável para os
    /// testes — produção usa `NetworkMonitor.shared.isConnected` (padrão do
    /// `init`). Sem ela, um teste com `ListasAPI` falsa cairia no ramo
    /// offline quando o CI rodasse sem rede.
    private let estaConectado: @MainActor () -> Bool

    /// Por que o banco abriu só em memória (`BancoLocal.motivoSoEmMemoria`:
    /// sem espaço ou erro passageiro), `nil` na abertura normal; injetável
    /// para os testes — produção usa o `BancoLocal` (padrão do `init`). Junto
    /// com `estaConectado`, decide se a escrita manual pode acontecer
    /// (`garantirGravavel`) e qual frase a recusa mostra.
    private let soEmMemoria: @MainActor () -> BancoLocal.MotivoSoEmMemoria?

    /// Recebe o nome do modelo antes de cada fetch feito pelo ViewModel;
    /// injetável para o teste de desempenho contar as leituras. Produção usa `nil`.
    private let registrarFetch: (@MainActor (String) -> Void)?

    /// Devolve `true` para o nome do modelo cujo fetch deve falhar; injetável
    /// para os testes passarem pelos caminhos de erro do SwiftData. Produção usa `nil`.
    private let falharFetch: (@MainActor (String) -> Bool)?

    /// Gravação do contexto; injetável para o teste simular a falha do `save`
    /// sem depender de erro real do SwiftData. Produção usa o `save` de sempre.
    private let salvarModelContext: @MainActor (ModelContext) throws -> Void

    /// Pedido de envio disparado depois de cada alteração local (criar,
    /// editar ou apagar viagem, gasto ou comprovante); injetável para os
    /// testes — produção usa `SyncManager.shared` (padrão, como o
    /// `sincronizarAntesDeExportar`). Sem ele, um teste que chamasse uma
    /// dessas operações dispararia o sync de verdade no banco do app
    /// hospedeiro, com quem estiver logado no simulador — e nenhum teste
    /// garantiria que a alteração pede o envio.
    var pedirEnvio: @MainActor () async -> Void = {
        await SyncManager.shared.sync(forcar: true)
    }

    var depoisDeSalvarLocal: @MainActor () -> Void = {}

    /// Refaz os lembretes de fim do dia (`LembreteFimDoDiaApp.replanejar`)
    /// depois de cada gravação, com as viagens vivas do usuário lidas do
    /// banco e o `userId` logado; injetável para os testes usarem a central
    /// falsa. Só é chamado quando a leitura do banco deu certo.
    var replanejarLembretes: @MainActor ([CicloSoftex], String) -> Void = { ciclos, userId in
        _ = LembreteFimDoDiaApp.replanejar(ciclos: ciclos, userId: userId,
                                           calendario: DiaDoCalendario.calendarioDoAparelho())
    }

    private var diasSkip = 0
    /// Teto do `limit` de `GET /ciclos/{id}/dias` (`le=100` no servidor).
    /// Com 100, a leitura por `skip` só tem mais de uma página em viagem com
    /// mais de 100 dias: uma de 30 dias sobe em uma chamada, e um dia apagado
    /// em outro aparelho no meio da leitura não faz a limpeza (T5) tirar um
    /// dia vivo daqui até a próxima.
    private let diasLimit = 100
    private var hasMoreDias = true
    var isLoadingDias = false

    /// `private(set)` em vez de `private` para os testes aguardarem o fim da
    /// carga (`await vm.loadCiclosTask?.value`).
    private(set) var loadCiclosTask: Task<Void, Never>?
    private(set) var loadMoreDiasTask: Task<Void, Never>?
    private var networkObservationTask: Task<Void, Never>?
    private var observadorViagens: ObservadorViagens?
    private var geracaoViagensObservadas: UInt64 = 0

    /// Usuário logado; injetável para os testes não trocarem o
    /// `AuthService.shared.currentUser` (compartilhado com as suítes que
    /// rodam em paralelo). Produção lê o `AuthService.shared`.
    var lerUsuario: @MainActor () -> UserModel? = { AuthService.shared.currentUser }

    private var currentUser: UserModel? {
        lerUsuario()
    }

    private let viewModelLogger = Logger(subsystem: "br.com.softspend", category: "CiclosViewModel")

    init(api: ListasAPI = NetworkManager.shared,
         estaConectado: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isConnected },
         soEmMemoria: @escaping @MainActor () -> BancoLocal.MotivoSoEmMemoria? = { BancoLocal.motivoSoEmMemoria },
         observarRede: Bool = true,
         registrarFetch: (@MainActor (String) -> Void)? = nil,
         falharFetch: (@MainActor (String) -> Bool)? = nil,
         crypto: ComprovanteCrypto = .shared,
         salvarModelContext: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() }) {
        self.api = api
        self.crypto = crypto
        self.estaConectado = estaConectado
        self.soEmMemoria = soEmMemoria
        self.registrarFetch = registrarFetch
        self.falharFetch = falharFetch
        self.salvarModelContext = salvarModelContext
        if observarRede { observeNetwork() }
    }

    deinit {
        networkObservationTask?.cancel()
        loadCiclosTask?.cancel()
        loadMoreDiasTask?.cancel()
        // O `deinit` do `ObservadorViagens` já remove o ouvinte.
    }

    /// Liga a observação incremental das viagens no container do app. Pode ser
    /// chamada mais de uma vez (o `onAppear` do `MainView` repete); só a primeira cria.
    func configurarObservadorViagens(modelContainer: ModelContainer) {
        // No iOS 17 o `ModelContext.didSave` não existe e os saves não passam
        // todos por um só lugar (lançar, editar e apagar gasto, sync): sem o
        // observador, as telas continuam lendo os modelos, sempre em dia.
        guard #available(iOS 18.0, *) else { return }
        observadorViagensConfigurado = true
        if let observadorViagens {
            observadorViagens.comecar()
            return
        }
        let observador = ObservadorViagens(
            modelContainer: modelContainer,
            publicar: { [weak self] atualizacao in
                await MainActor.run { [weak self] in
                    self?.receberAtualizacaoViagens(atualizacao)
                }
            }
        )
        observadorViagens = observador
        observador.comecar()
    }

    private func receberAtualizacaoViagens(_ atualizacao: AtualizacaoViagens) {
        // Uma publicação mais antiga pode terminar depois de uma mais nova (o
        // ator espera o fechamento da publicação). A geração impede voltar no tempo.
        guard atualizacao.geracao > geracaoViagensObservadas else { return }
        geracaoViagensObservadas = atualizacao.geracao
        viagensObservadas = atualizacao.viagens
        viagensObservadasProntas = true
    }

    private func observeNetwork() {
        networkObservationTask = Task {
            for await connected in NetworkMonitor.shared.$isConnected.values {
                self.isOffline = !connected
            }
        }
    }

    private func showError(_ error: Error) {
        let descricao = ErrorManager.ehErroDoSistema(error)
            ? ErrorManager.identificacaoParaLog(de: error)
            : error.localizedDescription
        viewModelLogger.error("CiclosViewModel error: \(descricao, privacy: .public)")
        // Leituras em segundo plano (abrir o app, trocar de viagem): sem
        // conexão o app segue com o que está no iPhone, e a faixa da
        // `MainView` já diz que está sem internet. Nada de alerta.
        guard !ErroDeConexao.eh(error) else { return }
        errorManager?.show(error: error)
    }

    private func registrarFalhaLocal(_ operacao: String, _ error: Error) {
        let identificacao = ErrorManager.identificacaoParaLog(de: error)
        viewModelLogger.error("\(operacao, privacy: .public): \(identificacao, privacy: .public)")
    }

    private static func erroDeGravacaoLocal() -> APIError {
        .serverError(message: FrasesDeErroLocal.gravacao, requestId: "-", statusCode: 500)
    }

    private static func erroDeLeituraLocal() -> APIError {
        .serverError(message: FrasesDeErroLocal.leitura, requestId: "-", statusCode: 500)
    }

    nonisolated private struct ErroLeituraLocal: Error, Sendable {}

    private func salvarContexto(_ modelContext: ModelContext) throws {
        do {
            try salvarModelContext(modelContext)
        } catch {
            registrarFalhaLocal("salvar dados locais", error)
            throw Self.erroDeGravacaoLocal()
        }
    }

    /// Porta das escritas manuais (viagem nova ou editada, gasto novo ou
    /// editado, nota anexada), chamada no começo de cada uma, antes de mexer
    /// no `modelContext`: com o banco só em memória (sem espaço no iPhone ou
    /// erro passageiro na abertura) e sem internet para o envio subir o item,
    /// ele apareceria como salvo e sumiria ao fechar o app. Com internet ou
    /// com o banco de verdade, grava como sempre — com internet, o envio
    /// garante que nada se perde.
    private func garantirGravavel() throws {
        if let motivo = soEmMemoria(), !estaConectado() { throw ErroSemEspaco(motivo: motivo) }
    }

    /// Gravação das leituras do servidor e do apagar viagem: a falha só vai
    /// ao log e ao alerta da raiz (quem chamou não tem formulário aberto).
    private func salvarLocal() {
        do {
            try salvarLocalOuLancar()
        } catch {
            errorManager?.show(message: FrasesDeErroLocal.gravacao)
        }
    }

    /// Mesmo caminho do `salvarLocal` no sucesso (painel, lembretes e
    /// `depoisDeSalvarLocal`), mas a falha relança (`FrasesDeErroLocal.gravacao`)
    /// em vez de ir ao alerta da raiz: criar e editar viagem desfazem o que
    /// mexeram e a tela avisa no próprio formulário (o alerta não aparece
    /// sobre o `fullScreenCover`). O log leva só o tipo do erro.
    private func salvarLocalOuLancar() throws {
        guard let modelContext else { return }
        try salvarContexto(modelContext)
        atualizarDepoisDeGravar()
        depoisDeSalvarLocal()
    }

    /// Caminho comum de fetch do ViewModel: além de centralizar a ausência de
    /// `modelContext`, avisa o contador injetado pelos testes de desempenho.
    /// A consulta compartilhada de viagens vivas usa `CiclosLocais.vivosOuErro`
    /// para não duplicar o predicado, registrando o mesmo contador antes.
    private func executarFetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T] {
        let tipo = String(describing: T.self)
        registrarFetch?(tipo)
        if falharFetch?(tipo) == true {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: nil)
        }
        guard let modelContext else { return [] }
        return try modelContext.fetch(descriptor)
    }

    /// Viagens vivas do usuário com o erro do banco preservado. O fetch é
    /// contado como os demais sem duplicar o predicado de `CiclosLocais`.
    private func vivosOuErroDoUsuario(userId: String, em contexto: ModelContext) throws -> [CicloSoftex] {
        registrarFetch?(String(describing: CicloSoftex.self))
        return try CiclosLocais.vivosOuErro(userId: userId, em: contexto)
    }

    /// Depois de gravar: regrava o resumo "quanto posso gastar hoje" do
    /// widget no App Group (`PainelHojeApp.atualizar`) e refaz os lembretes
    /// de fim do dia (`replanejarLembretes`), os dois com as viagens vivas do
    /// usuário lidas do banco numa leitura só — `allCiclos` pode estar
    /// atrasada em relação ao save. Leitura que falha não regrava o painel
    /// nem replaneja: a lista vazia apagaria os dois. O log leva só o tipo
    /// do erro; lista lida e vazia continua apagando.
    private func atualizarDepoisDeGravar() {
        guard let modelContext else { return }
        let userId = currentUser?.id ?? ""
        do {
            let ciclos = try vivosOuErroDoUsuario(userId: userId, em: modelContext)
            PainelHojeApp.atualizar(ciclos: ciclos, userId: userId, hoje: .now,
                                    calendario: DiaDoCalendario.calendarioDoAparelho())
            replanejarLembretes(ciclos, userId)
        } catch {
            viewModelLogger.error("Painel e lembretes mantidos; falha ao ler as viagens (\(String(describing: type(of: error)), privacy: .public))")
        }
    }

    /// Refaz os lembretes de fim do dia lendo o banco agora (sem gravar
    /// nada). Usado depois que a permissão de notificação é concedida.
    /// Leitura que falha mantém os lembretes como estavam.
    func replanejarLembretesAgora() {
        guard let modelContext else { return }
        let userId = currentUser?.id ?? ""
        do {
            let ciclos = try vivosOuErroDoUsuario(userId: userId, em: modelContext)
            replanejarLembretes(ciclos, userId)
        } catch {
            viewModelLogger.error("Lembretes mantidos; falha ao ler as viagens (\(String(describing: type(of: error)), privacy: .public))")
        }
    }
    
    func reset() {
        loadCiclosTask?.cancel()
        loadMoreDiasTask?.cancel()
        loadCiclosTask = nil
        loadMoreDiasTask = nil
        
        self.allCiclos = []
        self.atualCiclo = CicloSoftex.vazio
        self.index = 0
        self.isLoading = true
        self.hasLoadedOnce = false
        self.hasMorePages = true
        self.proximoAntesDe = nil
        self.diasSkip = 0
        self.hasMoreDias = true
        self.leituraDeCiclos = nil
        self.viagensObservadas = []
        self.viagensObservadasProntas = false
        // A geração não zera no reset: ela continua descartando uma publicação
        // da conta antiga que ainda estava em voo.
        // Troca de usuário: o observador relê tudo no banco da conta nova,
        // em vez de aplicar o diff da conta antiga.
        observadorViagens?.remapearTudo()
    }

    func fetchCiclosResumo() {
        loadCiclos(append: false)
    }
    
    func loadMoreCiclos() {
        guard hasMorePages, !isLoading else { return }
        loadCiclos(append: true)
    }
    
    private func loadCiclos(append: Bool) {
        guard currentUser != nil else {
            showError(APIError.serverError(message: FrasesDeErroLocal.semUsuario, requestId: "-", statusCode: 401))
            self.isLoading = false
            return
        }
        
        if append, !hasMorePages { return }
        if !append, hasLoadedOnce { return }
        
        loadCiclosTask?.cancel()
        loadMoreDiasTask?.cancel()
        loadCiclosTask = nil
        loadMoreDiasTask = nil
        
        loadCiclosTask = Task {
            isLoading = true
            let antesDeDaPagina = append ? proximoAntesDe : nil

            if !append {
                proximoAntesDe = nil
                deduplicarCiclosLocais()
                iniciarLeituraDeCiclos()
            }
            
            let userId = currentUser?.id ?? ""
            var ciclosLocais: [CicloSoftex] = []
            if !append, modelContext != nil {
                var descriptor = FetchDescriptor<CicloSoftex>(
                    predicate: #Predicate { $0.deletadoEm == nil && $0.userId == userId },
                    sortBy: [SortDescriptor(\.criadoEm, order: .reverse)]
                )
                descriptor.relationshipKeyPathsForPrefetching = [\.dias]
                ciclosLocais = (try? executarFetch(descriptor)) ?? []
            }

            if !ciclosLocais.isEmpty {
                self.allCiclos = ciclosLocais
                let inicio = cicloDoInicio(ciclosLocais, hoje: .now,
                                           calendario: DiaDoCalendario.calendarioDoAparelho()) ?? ciclosLocais[0]
                self.atualCiclo = inicio
                self.index = ciclosLocais.firstIndex(where: { $0.id == inicio.id }) ?? 0
                self.isLoading = false
            }

            guard estaConectado() else {
                if !append, !ciclosLocais.isEmpty {
                    self.diasSkip = 0
                    self.hasMoreDias = false
                    carregarDiasLocais()
                }
                isLoading = false
                hasLoadedOnce = true
                return
            }

            do {
                // A viagem local já está na tela e o `backendId` dela não depende da
                // lista: os dias sobem em paralelo. O resultado só é aplicado se,
                // depois da lista, ela continuar sendo a viagem aberta; se a lista
                // a trocou ou apagou, a leitura é descartada.
                let idCicloAbertoNoInicio = self.atualCiclo.id
                let backendIdCicloAbertoNoInicio: Int? = append ? nil : self.atualCiclo.backendId
                // Os candidatos à limpeza (T5) são fotografados na largada da
                // busca, não depois da lista: um dia/gasto que o sync subir durante
                // ela não pode ser apagado por ainda não ter vindo na resposta.
                var idsDiasSincronizadosNoInicio: Set<Int> = []
                var candidatosGastosNoInicio = CandidatosDeGastos.vazio
                // No mesmo ponto, a foto de cada viagem, dia e gasto: a resposta
                // só sobrescreve o que não mudou enquanto ela estava em voo.
                let fotosNaLargada = FotosDaLargada()
                fotosNaLargada.fotografar(viagens: append ? ciclosLocaisDoUsuario() : ciclosLocais)
                if backendIdCicloAbertoNoInicio != nil {
                    idsDiasSincronizadosNoInicio = idsDeDiasSincronizados(de: self.atualCiclo)
                    candidatosGastosNoInicio = candidatosDeGastos(de: self.atualCiclo)
                    fotosNaLargada.fotografar(diasDe: self.atualCiclo)
                }
                // Copiadas antes do `async let`: assim os dois filhos não precisam
                // voltar ao MainActor nem capturar o ViewModel para ler estas constantes.
                let apiDasListas = api
                let limiteCiclos = limit
                let limiteDias = diasLimit
                async let ciclosEmVoo = Self.buscarResumoCiclos(
                    api: apiDasListas, antesDe: antesDeDaPagina, limite: limiteCiclos
                )
                async let diasEmVoo = Self.buscarDiasAntecipados(
                    cicloId: backendIdCicloAbertoNoInicio, api: apiDasListas, limite: limiteDias
                )

                let respostaCiclos = try await ciclosEmVoo
                let ciclos = respostaCiclos.ciclos

                guard !Task.isCancelled else { return }

                hasMorePages = ciclos.count == limit
                if let menorId = ciclos.compactMap(\.backendId).min() {
                    proximoAntesDe = menorId
                }

                // Lido antes: depois do delete, o `atualCiclo` pode ser um objeto apagado.
                let idAberto = self.atualCiclo.id
                let pagina = try registrarPaginaDeCiclosDetalhada(
                    ciclos, antesDe: antesDeDaPagina, limit: limit, fotos: fotosNaLargada
                )
                let removidos = pagina.removidos

                salvarLocal()
                mesclarCiclosNaLista(upsertados: pagina.upsertados, removidos: removidos, userId: userId)

                if !append {
                    self.index = 0

                    if let inicio = self.cicloInicio ?? self.allCiclos.first {
                        self.atualCiclo = inicio
                        self.index = self.allCiclos.firstIndex(where: { $0.id == inicio.id }) ?? 0
                    } else {
                        self.atualCiclo = CicloSoftex.vazio
                    }
                } else {
                    // A viagem aberta foi apagada em outro aparelho (T5): abre a do início.
                    if removidos.contains(idAberto) {
                        if let inicio = self.cicloInicio ?? self.allCiclos.first {
                            abrirViagem(inicio)
                        } else {
                            self.atualCiclo = CicloSoftex.vazio
                            self.index = 0
                        }
                    }
                }

                if !append, self.allCiclos.indices.contains(self.index) {
                    let cicloParaSalvar = self.allCiclos[self.index]
                    
                    guard let cicloId = cicloParaSalvar.backendId else {
                        // Ciclo ainda não sincronizado (offline) — carrega os dias
                        // do SwiftData para que seja possível adicionar gastos.
                        carregarDiasLocais()
                        isLoading = false
                        hasLoadedOnce = true
                        return
                    }
                    
                    // Sem zerar `dias`: isso desligava os dias locais do ciclo
                    // (os pendentes ficavam órfãos). O upsert por `backendId`
                    // religa os do servidor e tira os que sumiram de lá.
                    self.atualCiclo = cicloParaSalvar
                    self.diasSkip = 0
                    self.hasMoreDias = true
                    loadMoreDiasTask?.cancel()
                    loadMoreDiasTask = nil

                    if let backendIdCicloAbertoNoInicio,
                       backendIdCicloAbertoNoInicio == cicloId,
                       cicloParaSalvar.id == idCicloAbertoNoInicio {
                        // A leitura da lista já terminou; esperar os dias aqui não
                        // pode deixar `hasLoadedOnce` falso por mais tempo que antes.
                        isLoading = false
                        hasLoadedOnce = true
                        let leituraAntecipada = await diasEmVoo
                        await carregarDiasDoServidor(
                            cicloId: cicloId,
                            diasSincronizadosNaLargada: idsDiasSincronizadosNoInicio,
                            candidatosGastosNaLargada: candidatosGastosNoInicio,
                            fotosNaLargada: fotosNaLargada
                        ) { skip, _ in
                            if let pagina = leituraAntecipada.pagina(noSkip: skip) { return pagina }
                            if let erro = leituraAntecipada.erro { throw erro }
                            return []
                        }
                    } else {
                        // Viagem trocada ou apagada pela lista: a leitura em voo
                        // é da viagem antiga e não entra no banco.
                        loadMoreDiasTask = Task {
                            await loadMoreDias(cicloId: cicloId)
                        }
                    }
                } else if !append {
                    self.atualCiclo = CicloSoftex.vazio
                }

                isLoading = false
                hasLoadedOnce = true

            } catch {
                guard !Task.isCancelled else { return }
                // Página perdida: a leitura não chega mais ao fim sem buraco.
                leituraDeCiclos = nil
                if error is ErroLeituraLocal {
                    errorManager?.show(title: FrasesDeErroLocal.tituloLeitura,
                                       message: FrasesDeErroLocal.leitura)
                } else {
                    showError(error)
                }

                if !append, self.allCiclos.isEmpty {
                    self.allCiclos = []
                    self.atualCiclo = CicloSoftex.vazio
                }
                
                isLoading = false
                hasLoadedOnce = true
            }
        }
    }
    
    // MARK: Ciclos apagados no servidor (T5)

    /// Leitura das páginas de `fetchCicloResumo` desde a primeira (sem
    /// `antes_de`). Só com todas as páginas lidas em sequência, sem buraco,
    /// dá para saber o que sumiu do servidor.
    struct LeituraDeCiclos {
        /// Ciclos já sincronizados antes da primeira página: um ciclo que o
        /// `SyncActor` enviar durante a leitura não está aqui e não é apagado.
        let candidatos: Set<Int>
        var vistos: Set<Int> = []
        /// `antes_de` que a próxima página precisa ter para não deixar buraco:
        /// o menor `backendId` da página anterior (`nil` na primeira).
        var antesDe: Int? = nil
    }
    private(set) var leituraDeCiclos: LeituraDeCiclos?

    /// Começa uma leitura nova (antes da primeira página). Interno para os testes.
    func iniciarLeituraDeCiclos() {
        let candidatos = ciclosLocaisDoUsuario()
            .filter { $0.syncStatus == .synced }
            .compactMap(\.backendId)
        leituraDeCiclos = LeituraDeCiclos(candidatos: Set(candidatos))
    }

    /// Grava uma página do servidor e, se foi a última de uma leitura sem buraco,
    /// apaga os ciclos que sumiram de lá. Devolve os `id`s locais apagados.
    /// Interno para os testes.
    @discardableResult
    func registrarPaginaDeCiclos(
        _ ciclos: [CicloSoftex], antesDe: Int?, limit: Int, fotos: FotosDaLargada? = nil
    ) throws -> Set<UUID> {
        let pagina = try registrarPaginaDeCiclosDetalhada(ciclos, antesDe: antesDe, limit: limit, fotos: fotos)
        if !pagina.removidos.isEmpty { salvarLocal() }
        return pagina.removidos
    }

    /// `fotos`: as viagens fotografadas na largada da leitura; a que mudou
    /// depois dela não é sobrescrita pela página (`FotosDaLargada`).
    private func registrarPaginaDeCiclosDetalhada(
        _ ciclos: [CicloSoftex], antesDe: Int?, limit: Int, fotos: FotosDaLargada? = nil
    ) throws -> (removidos: Set<UUID>, upsertados: [CicloSoftex]) {
        let ids = ciclos.compactMap(\.backendId)
        let userId = currentUser?.id ?? ""

        // Todas as buscas acontecem antes do primeiro upsert: se uma falhar,
        // nenhuma viagem da página entra pela metade (como em
        // `carregarIndiceDaPagina` para os dias).
        var encontrados: [CicloSoftex?] = []
        do {
            for ciclo in ciclos {
                encontrados.append(try buscarCicloLocalExistente(
                    backendId: ciclo.backendId, clientId: ciclo.clientId, userId: userId
                ))
            }
        } catch {
            registrarFalhaLocal("buscar viagens locais", error)
            leituraDeCiclos = nil
            throw ErroLeituraLocal()
        }

        var upsertados: [CicloSoftex] = []
        for (ciclo, existente) in zip(ciclos, encontrados) {
            if modelContext != nil,
               let salvo = aplicarUpsertCicloLocal(ciclo, existente: existente, userId: userId, fotos: fotos) {
                upsertados.append(salvo)
            }
        }
        // Página fora de ordem (outra pulada por falha, cancelamento ou offline):
        // a leitura não serve mais para apagar nada até recomeçar do zero.
        guard var leitura = leituraDeCiclos, leitura.antesDe == antesDe else {
            leituraDeCiclos = nil
            return ([], upsertados)
        }
        leitura.vistos.formUnion(ids)
        leitura.antesDe = ids.min()
        guard ciclos.count < limit else {
            leituraDeCiclos = leitura
            return ([], upsertados)
        }
        leituraDeCiclos = nil
        let removidos = removerCiclosSumidos(candidatos: leitura.candidatos, mantendo: leitura.vistos)
        return (removidos, upsertados)
    }

    private func mesclarCiclosNaLista(upsertados: [CicloSoftex], removidos: Set<UUID>, userId: String) {
        var porId = Dictionary(
            allCiclos.filter { $0.deletadoEm == nil && $0.userId == userId }.map { ($0.id, $0) },
            uniquingKeysWith: { atual, _ in atual }
        )
        for ciclo in upsertados where ciclo.deletadoEm == nil && ciclo.userId == userId {
            porId[ciclo.id] = ciclo
        }
        for id in removidos { porId.removeValue(forKey: id) }
        allCiclos = porId.values.sorted { $0.criadoEm > $1.criadoEm }
    }

    private func ciclosLocaisDoUsuario() -> [CicloSoftex] {
        let descriptor = CiclosLocais.descritorVivos(userId: currentUser?.id ?? "")
        return (try? executarFetch(descriptor)) ?? []
    }

    /// Ciclo sincronizado antes da leitura e ausente da lista completa foi apagado
    /// no servidor: sai daqui (o delete em cascata leva dias e gastos). Fica se ele
    /// ou qualquer dia/gasto dele tiver alteração local ainda não enviada.
    private func removerCiclosSumidos(candidatos: Set<Int>, mantendo vistos: Set<Int>) -> Set<UUID> {
        let sumidos = ciclosLocaisDoUsuario().filter { ciclo in
            guard let id = ciclo.backendId, candidatos.contains(id), !vistos.contains(id),
                  !CicloSoftex.temAlteracaoLocal(ciclo.syncStatus, deletadoEm: ciclo.deletadoEm) else { return false }
            return !ciclo.temAlteracaoNaViagem
        }
        guard !sumidos.isEmpty else { return [] }
        let removidos = Set(sumidos.map(\.id))
        for ciclo in sumidos { modelContext?.delete(ciclo) }
        return removidos
    }

    private func deduplicarCiclosLocais() {
        guard let context = modelContext else { return }
        let userId = currentUser?.id ?? ""
        // Inclui a cópia com exclusão pendente: ela também é alteração local e,
        // se for a única alterada do par, é a que fica (o pedido de apagar não se perde).
        let descriptor = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.userId == userId },
            sortBy: [SortDescriptor(\.criadoEm, order: .forward)]
        )
        let todos: [CicloSoftex]
        do {
            todos = try executarFetch(descriptor)
        } catch {
            registrarFalhaLocal("deduplicar ciclos locais", error)
            return
        }

        // Cópias ligadas por qualquer uma das duas chaves ficam no mesmo grupo:
        // uma pode ter o `backendId` que a outra ainda não recebeu, com o mesmo
        // `clientId` nas duas.
        var grupos: [[CicloSoftex]] = []
        var grupoDoBackendId: [Int: Int] = [:]
        var grupoDoClientId: [String: Int] = [:]
        for ciclo in todos {
            var encontrados = Set<Int>()
            if let backendId = ciclo.backendId, let grupo = grupoDoBackendId[backendId] {
                encontrados.insert(grupo)
            }
            if let grupo = grupoDoClientId[ciclo.clientId] {
                encontrados.insert(grupo)
            }

            let destino: Int
            if let existente = encontrados.min() {
                destino = existente
            } else {
                destino = grupos.count
                grupos.append([])
            }
            for origem in encontrados where origem != destino {
                for outro in grupos[origem] {
                    grupos[destino].append(outro)
                    if let backendId = outro.backendId { grupoDoBackendId[backendId] = destino }
                    grupoDoClientId[outro.clientId] = destino
                }
                grupos[origem] = []
            }

            grupos[destino].append(ciclo)
            if let backendId = ciclo.backendId { grupoDoBackendId[backendId] = destino }
            grupoDoClientId[ciclo.clientId] = destino
        }

        guard grupos.contains(where: { $0.count > 1 }) else { return }

        for copias in grupos where copias.count > 1 {
            let comAlteracao = copias.filter {
                CicloSoftex.temAlteracaoLocal($0.syncStatus, deletadoEm: $0.deletadoEm)
            }
            // Uma única cópia com edição/exclusão ainda não enviada fica: apagar
            // essa cópia perderia a alteração sem aviso. Sem nenhuma — ou com a
            // alteração nas duas — vale a regra anterior, a cópia mais antiga.
            let fica: CicloSoftex?
            if comAlteracao.count == 1 {
                fica = comAlteracao.first
            } else {
                fica = copias.min(by: { $0.criadoEm < $1.criadoEm })
            }
            guard let fica else { continue }

            for copia in copias where copia.id != fica.id {
                // A cópia alterada pode ainda não ter recebido o id do servidor
                // (resposta do POST perdida): sem ele o próximo sync faria POST de novo.
                if fica.backendId == nil { fica.backendId = copia.backendId }
                for dia in Array(copia.dias ?? []) {
                    dia.ciclo = fica
                }
                context.delete(copia)
            }
        }

        salvarLocal()
    }

    /// Resposta da lista lida no filho paralelo. Como a dos dias, os modelos
    /// ainda não estão no `ModelContext` e cruzam uma vez para o MainActor.
    nonisolated private struct LeituraResumoCiclos: @unchecked Sendable {
        let ciclos: [CicloSoftex]
    }

    private nonisolated static func buscarResumoCiclos(
        api: ListasAPI, antesDe: Int?, limite: Int
    ) async throws -> LeituraResumoCiclos {
        // Próprias e compartilhadas (viagem em que a conta entrou por convite),
        // com o mesmo cursor: a regra do `removerCiclosSumidos` vale igual, e
        // a viagem de que a pessoa saiu (ou foi removida) some na leitura
        // completa seguinte, se não tiver alteração local.
        let ciclos = try await api.fetchCicloResumo(antesDe: antesDe, skip: 0, limit: limite, compartilhadas: true)
        return LeituraResumoCiclos(ciclos: ciclos)
    }

    /// Uma página crua de dias. Os modelos ainda não estão em nenhum
    /// `ModelContext`: o embrulho `@unchecked Sendable` deixa a página cruzar
    /// uma vez da leitura para quem decide se a insere no banco.
    nonisolated private struct PaginaDeDias: @unchecked Sendable {
        let dias: [DiaSoftex]
    }

    /// Resultado da leitura paginada. `erro` guarda a falha da próxima página
    /// sem perder as páginas que já tinham chegado: ao reexecutar a leitura,
    /// o erro vem só depois delas, como na busca direta página a página.
    /// `completa` é `true` só quando uma página veio com menos de `limit` —
    /// no teto de páginas a lista pode estar incompleta e não autoriza limpeza.
    nonisolated private struct LeituraPaginadaDias: @unchecked Sendable {
        let paginas: [[DiaSoftex]]
        let erro: (any Error)?
        let completa: Bool

        /// A página cujo começo é este `skip`, mantendo as bordas exatas das
        /// respostas (sem fatiar de novo nem assumir `limit` itens por página).
        func pagina(noSkip skip: Int) -> [DiaSoftex]? {
            var inicio = 0
            for pagina in paginas {
                if inicio == skip { return pagina }
                inicio += pagina.count
            }
            return nil
        }

        var totalLido: Int {
            paginas.reduce(0) { $0 + $1.count }
        }
    }

    /// Regra única das páginas por `skip`: pede com `limit`, junta as respostas
    /// e para na primeira página curta. Erro ou cancelamento conservam as
    /// páginas já lidas; o teto de 100 protege contra um servidor que ignore
    /// o `skip`. O que fazer com cada página fica no fechamento recebido —
    /// aqui só moram o pedido, o ajuntamento e a parada.
    private nonisolated static func buscarPaginasDeDias(
        limite: Int,
        buscar: @Sendable (_ skip: Int, _ limite: Int) async throws -> PaginaDeDias
    ) async -> LeituraPaginadaDias {
        var skip = 0
        var paginas: [[DiaSoftex]] = []
        var erro: (any Error)?
        var completa = false
        for _ in 0..<100 {
            if Task.isCancelled {
                erro = CancellationError()
                break
            }
            do {
                let pagina = try await buscar(skip, limite).dias
                paginas.append(pagina)
                skip += pagina.count
                if pagina.count < limite {
                    completa = true
                    break
                }
            } catch {
                erro = error
                break
            }
        }
        return LeituraPaginadaDias(paginas: paginas, erro: erro, completa: completa)
    }

    /// Baixa todas as páginas de dias sem tocar no SwiftData. Roda fora do
    /// MainActor junto com a leitura da lista de viagens; quem decide se o
    /// resultado entra no banco é o `loadCiclos`, depois que a lista confirma
    /// qual viagem ficou aberta.
    private nonisolated static func buscarDiasAntecipados(
        cicloId: Int?, api: ListasAPI, limite: Int
    ) async -> LeituraPaginadaDias {
        guard let cicloId else { return LeituraPaginadaDias(paginas: [], erro: nil, completa: true) }
        return await buscarPaginasDeDias(limite: limite) { skip, limite in
            let dias = try await api.fetchDias(cicloId: cicloId, skip: skip, limit: limite)
            return PaginaDeDias(dias: dias)
        }
    }

    /// Busca no servidor todas as páginas de dias (viagens com mais de
    /// `diasLimit` dias inclusive); sem conexão, mostra os dias locais.
    func loadMoreDias(cicloId: Int) async {
        guard estaConectado() else {
            carregarDiasLocais()
            return
        }
        await carregarDiasDoServidor(cicloId: cicloId) { skip, limit in
            try await self.api.fetchDias(cicloId: cicloId, skip: skip, limit: limit)
        }
    }

    /// Busca página a página (até uma vir com menos de `diasLimit`), faz o
    /// upsert por `backendId` e tira os dias sincronizados que sumiram do
    /// servidor. `buscar` recebe `skip` e `limit`; injetável nos testes.
    /// `dias/candidatosGastosNaLargada` só vem preenchido quando a rede já
    /// tinha começado antes (leitura antecipada da abertura): a fotografia dos
    /// candidatos à limpeza precisa ser da largada da busca, não da hora em que
    /// ela pôde ser aplicada. O mesmo vale para `fotosNaLargada` (foto de cada
    /// dia e gasto da viagem): dia ou gasto que mudou depois dela não é
    /// sobrescrito pela resposta (`FotosDaLargada`).
    func carregarDiasDoServidor(
        cicloId: Int,
        diasSincronizadosNaLargada: Set<Int>? = nil,
        candidatosGastosNaLargada: CandidatosDeGastos? = nil,
        fotosNaLargada: FotosDaLargada? = nil,
        buscar: @escaping @Sendable @MainActor (_ skip: Int, _ limit: Int) async throws -> [DiaSoftex]
    ) async {
        guard !Task.isCancelled else { return }

        loadMoreDiasTask?.cancel()
        let ciclo = atualCiclo
        // Só busca para a viagem que está aberta: se o `atualCiclo` já é
        // outro, os dias do servidor seriam gravados na viagem errada.
        guard ciclo.backendId == cicloId else { return }
        let limite = diasLimit
        // Candidatos à remoção: dias já sincronizados ANTES da busca. Um dia
        // que o SyncActor enviar durante a busca não está aqui e não é apagado.
        let sincronizadosAntes = diasSincronizadosNaLargada ?? idsDeDiasSincronizados(de: ciclo)
        let candidatosGastosAntes = candidatosGastosNaLargada ?? candidatosDeGastos(de: ciclo)
        let fotos: FotosDaLargada
        if let fotosNaLargada {
            fotos = fotosNaLargada
        } else {
            fotos = FotosDaLargada()
            fotos.fotografar(diasDe: ciclo)
        }
        // Lido antes: a viagem compartilhada pode sair do banco no meio
        // (`sairDaViagemCompartilhada`) e o objeto não pode mais ser lido.
        let idDaViagem = ciclo.id
        let tarefa = Task {
            isLoadingDias = true
            var precisaSalvar = false
            defer {
                isLoadingDias = false
                if precisaSalvar {
                    salvarLocal()
                    if atualCiclo.id == idDaViagem { carregarDiasLocais() }
                }
            }
            var idsServidor = Set<Int>()
            var idsGastosServidor = Set<Int>()
            do {
                let buscarEProcessar: @Sendable @MainActor (Int, Int) async throws -> PaginaDeDias = { skip, limite in
                    let dias = try await buscar(skip, limite)
                    guard !Task.isCancelled, self.atualCiclo.id == ciclo.id else {
                        throw CancellationError()
                    }
                    if !dias.isEmpty {
                        let indice: IndiceDiasGastos
                        do {
                            indice = try self.carregarIndiceDaPagina(dias)
                        } catch {
                            self.registrarFalhaLocal("buscar dias e gastos locais", error)
                            throw ErroLeituraLocal()
                        }
                        for dia in dias {
                            if let id = dia.backendId { idsServidor.insert(id) }
                            // `GET /dias` traz todos os gastos de cada dia (joinedload).
                            // Lidos antes do upsert, que move os objetos para o dia local.
                            idsGastosServidor.formUnion(dia.gastos.compactMap(\.backendId))
                            self.salvarOuAtualizarDiaLocal(dia, no: ciclo, indice: indice, fotos: fotos)
                        }
                    }
                    return PaginaDeDias(dias: dias)
                }
                let leitura = await Self.buscarPaginasDeDias(limite: limite, buscar: buscarEProcessar)
                precisaSalvar = !leitura.paginas.isEmpty
                if let erro = leitura.erro { throw erro }
                diasSkip = leitura.totalLido
                hasMoreDias = false
                // Sem a última página (teto atingido ou erro), a lista está
                // incompleta: não dá para saber o que sumiu do servidor.
                if leitura.completa {
                    removerSumidos(
                        de: ciclo,
                        dias: Candidatos(antes: sincronizadosAntes, noServidor: idsServidor),
                        gastos: candidatosGastosAntes,
                        idsGastosServidor: idsGastosServidor
                    )
                }
            } catch {
                // A leitura antecipada pode trazer o cancelamento guardado:
                // cancelamento não é falha de rede e nunca vira alerta.
                if error is CancellationError { return }
                if let urlError = error as? URLError, urlError.code == .cancelled { return }
                guard !Task.isCancelled else { return }
                // Viagem compartilhada que responde 404 da API: a conta saiu ou
                // foi removida (ou o dono a apagou). Sai do aparelho com o aviso.
                if ciclo.ehConvidado, PoliticaDeReenvio.classificar(error) == .naoEncontrado {
                    sairDaViagemCompartilhada(ciclo)
                    return
                }
                // Com dias locais na tela, a falha em segundo plano não
                // interrompe o usuário (offline-first).
                guard (ciclo.dias ?? []).isEmpty else { return }
                if error is ErroLeituraLocal {
                    errorManager?.show(title: FrasesDeErroLocal.tituloLeitura,
                                       message: FrasesDeErroLocal.leitura)
                } else {
                    showError(error)
                }
            }
        }
        loadMoreDiasTask = tarefa
        await tarefa.value
    }

    private func idsDeDiasSincronizados(de ciclo: CicloSoftex) -> Set<Int> {
        Set((ciclo.dias ?? []).compactMap { dia in
            dia.syncStatus == .synced ? dia.backendId : nil
        })
    }

    /// Fotografia dos gastos candidatos à limpeza na largada da busca.
    nonisolated struct CandidatosDeGastos: Sendable {
        /// `backendId`s dos gastos `.synced` ou `.failed` pelo 404 do PUT, sem exclusão local.
        let antes: Set<Int>
        /// Subconjunto que na largada estava `.failed` com `erroGastoNaoEncontrado`.
        /// Ele só pode sair se continuar exatamente assim na hora da remoção.
        let comFalhaDeNaoEncontrado: Set<Int>

        static let vazio = CandidatosDeGastos(antes: [], comFalhaDeNaoEncontrado: [])

        /// Candidato antes da busca e ausente da lista completa. Quem entrou na
        /// fotografia pela falha do 404 do PUT só sai se continuar `.failed` com
        /// o mesmo marcador na hora da remoção: se subiu ou foi editado de novo
        /// no meio da busca, a fotografia da largada não autoriza apagar.
        func sumiu(
            _ backendId: Int?, status: SyncStatus, deletadoEm: Date?,
            syncError: String?, noServidor: Set<Int>
        ) -> Bool {
            guard let backendId, antes.contains(backendId), !noServidor.contains(backendId) else { return false }
            if comFalhaDeNaoEncontrado.contains(backendId) {
                return status == .failed
                    && syncError == PoliticaDeReenvio.erroGastoNaoEncontrado
                    && deletadoEm == nil
            }
            return !CicloSoftex.temAlteracaoLocal(status, deletadoEm: deletadoEm)
        }
    }

    /// Gastos candidatos à limpeza da viagem, tirados antes da busca (T5): os
    /// sincronizados e os que falharam pelo 404 do PUT — para estes, a lista
    /// completa é a confirmação de que o servidor apagou o gasto.
    private func candidatosDeGastos(de ciclo: CicloSoftex) -> CandidatosDeGastos {
        var antes = Set<Int>()
        var comFalha = Set<Int>()
        for gasto in (ciclo.dias ?? []).flatMap(\.gastos) {
            guard gasto.deletadoEm == nil, let backendId = gasto.backendId else { continue }
            if gasto.syncStatus == .synced {
                antes.insert(backendId)
            } else if gasto.syncStatus == .failed,
                      gasto.syncError == PoliticaDeReenvio.erroGastoNaoEncontrado {
                antes.insert(backendId)
                comFalha.insert(backendId)
            }
        }
        return CandidatosDeGastos(antes: antes, comFalhaDeNaoEncontrado: comFalha)
    }

    /// `backendId`s candidatos antes da busca e os que vieram na lista do servidor.
    struct Candidatos {
        let antes: Set<Int>
        let noServidor: Set<Int>

        /// Sincronizado antes da busca e ausente da lista completa: foi apagado no servidor.
        func sumiu(_ backendId: Int?, status: SyncStatus, deletadoEm: Date?) -> Bool {
            guard let backendId, antes.contains(backendId), !noServidor.contains(backendId) else { return false }
            return !CicloSoftex.temAlteracaoLocal(status, deletadoEm: deletadoEm)
        }
    }

    /// Com a lista completa do servidor, o que já estava sincronizado antes da busca
    /// e não veio nela foi apagado lá (em outro aparelho): sai daqui também (T5).
    /// - Gasto: compara com os gastos de todos os dias da viagem, então um gasto
    ///   movido para outro dia não sai.
    /// - Dia: só sai se todos os gastos dele também sumiram (o delete em cascata
    ///   nunca leva um gasto que ainda existe ou que tem alteração local).
    /// Nada com alteração local (`pending`/`failed`/`deletadoEm`) é apagado, com
    /// uma exceção: o gasto `.failed` pelo 404 do PUT que já era candidato na
    /// largada e continua com o mesmo marcador — a lista completa confirma que
    /// o servidor o apagou.
    /// Tudo é decidido antes do primeiro delete; o chamador salva uma vez só.
    private func removerSumidos(
        de ciclo: CicloSoftex, dias: Candidatos,
        gastos: CandidatosDeGastos, idsGastosServidor: Set<Int>
    ) {
        let todosOsDias = ciclo.dias ?? []
        let gastosSumidos = todosOsDias.flatMap(\.gastos).filter {
            gastos.sumiu(
                $0.backendId, status: $0.syncStatus, deletadoEm: $0.deletadoEm,
                syncError: $0.syncError, noServidor: idsGastosServidor
            )
        }
        let idsGastosSumidos = Set(gastosSumidos.map(\.id))
        let diasSumidos = todosOsDias.filter { dia in
            dias.sumiu(dia.backendId, status: dia.syncStatus, deletadoEm: dia.deletadoEm)
                && dia.gastos.allSatisfy { idsGastosSumidos.contains($0.id) }
        }
        guard !gastosSumidos.isEmpty || !diasSumidos.isEmpty else { return }
        let idsDiasSumidos = Set(diasSumidos.map(\.id))
        for gasto in gastosSumidos {
            // Como o `descartarGasto` do `SyncActor`: a falha pelo 404 do PUT
            // impedia o `gasto_total` do servidor de entrar; ao confirmar a
            // ausência, o valor do gasto sai do total local uma vez.
            if gasto.deletadoEm == nil,
               gasto.syncStatus == .failed,
               gasto.syncError == PoliticaDeReenvio.erroGastoNaoEncontrado {
                ciclo.gasto_total -= gasto.valor
            }
            // Os gastos de um dia que sai vão no delete em cascata dele.
            if let diaId = gasto.dia?.id, idsDiasSumidos.contains(diaId) { continue }
            modelContext?.delete(gasto)
        }
        for dia in diasSumidos { modelContext?.delete(dia) }
    }

    /// Viagem mostrada no início: a que contém hoje, senão a próxima, senão a última encerrada.
    var cicloInicio: CicloSoftex? {
        cicloDoInicio(allCiclos, hoje: .now, calendario: DiaDoCalendario.calendarioDoAparelho())
    }

    /// Relê do servidor os dias e gastos da viagem aberta — inclusive os que
    /// a outra conta lançou numa viagem compartilhada (não há push nesta
    /// versão). Chamado quando o app volta ao primeiro plano (`MainView`); a
    /// abertura da viagem (`abrirViagem`) já relê. Sem internet, sem viagem
    /// no servidor ou com uma leitura dos dias em andamento, não faz nada.
    func releerViagemAberta() async {
        guard let cicloId = atualCiclo.backendId, atualCiclo.deletadoEm == nil,
              estaConectado(), !isLoadingDias else { return }
        await loadMoreDias(cicloId: cicloId)
    }

    /// Avisos da viagem compartilhada para a tela; injetável nos testes.
    var avisosDaViagem: any CaixaDeAvisosDaViagem = AvisosDaViagem.shared

    /// A leitura dos dias de uma viagem compartilhada voltou 404 da API: a
    /// conta saiu ou foi removida. A viagem sai do aparelho inteira (como o
    /// descarte do `SyncActor`), com a frase "Você não participa mais desta
    /// viagem." e a contagem dos gastos que não tinham subido. Viagem do
    /// dono não passa por aqui (a leitura completa da lista decide, T5).
    private func sairDaViagemCompartilhada(_ ciclo: CicloSoftex) {
        guard ciclo.ehConvidado, let modelContext else { return }
        let naoEnviados = (ciclo.dias ?? [])
            .filter { $0.deletadoEm == nil }
            .flatMap(\.gastos)
            .filter { $0.deletadoEm == nil && ($0.backendId == nil || $0.syncStatus != .synced) }
            .count
        let aviso = AvisoDaViagem.naoParticipaMais(titulo: ciclo.titulo, gastosNaoEnviados: naoEnviados)
        tirarViagemCompartilhadaDoAparelho(ciclo, contexto: modelContext)
        if let userId = currentUser?.id {
            avisosDaViagem.guardar(aviso, userId: userId)
        }
        viewModelLogger.info("Viagem compartilhada removida do aparelho: a conta não participa mais")
    }

    /// Tira a viagem compartilhada do aparelho inteira (a cascata leva dias e
    /// gastos), da lista e da viagem aberta; o `salvarLocal` regrava o
    /// widget e refaz os lembretes sem ela.
    private func tirarViagemCompartilhadaDoAparelho(_ ciclo: CicloSoftex, contexto modelContext: ModelContext) {
        let cicloId = ciclo.id
        allCiclos.removeAll { $0.id == cicloId }
        if atualCiclo.id == cicloId {
            if let inicio = cicloInicio ?? allCiclos.first {
                atualCiclo = inicio
                index = allCiclos.firstIndex(where: { $0.id == inicio.id }) ?? 0
            } else {
                atualCiclo = CicloSoftex.vazio
                index = 0
            }
        }
        modelContext.delete(ciclo)
        salvarLocal()
    }

    // MARK: Viagem compartilhada: sair e remover (a rede fica no `ParticipantesDaViagemViewModel`)

    /// Id da conta logada, para a tela comparar com o `lancadoPor` e os
    /// membros ("você").
    var idDoUsuarioLogado: String? { currentUser?.id }

    /// Sync forçado antes de sair de uma viagem compartilhada com alteração
    /// não enviada (injetável nos testes; produção: `SyncManager.shared`).
    var sincronizarAntesDeSair: @MainActor () async -> Void = {
        await SyncManager.shared.sync(forcar: true)
    }

    /// Teto da espera do `sincronizarAntesDeSair` (20 s, como a exportação).
    var tetoSyncAntesDeSair: Duration = .seconds(20)

    /// A viagem relida no banco por `id` (não pela lista: um sync no meio
    /// pode ter apagado o objeto, e lê-lo apagado derruba o app).
    private func cicloNoBanco(id: UUID) -> CicloSoftex? {
        let descriptor = FetchDescriptor<CicloSoftex>(predicate: #Predicate { $0.id == id })
        return (try? executarFetch(descriptor))?.first
    }

    /// Antes do `DELETE` do "Sair": com alteração da viagem ainda não
    /// enviada, tenta enviar (sync forçado, esperado no máximo
    /// `tetoSyncAntesDeSair`) e devolve quantas sobraram — sair agora as
    /// perderia. `nil` quando a viagem já não está no aparelho.
    func alteracoesAntesDeSair(cicloId: UUID) async -> Int? {
        guard let ciclo = cicloNoBanco(id: cicloId) else { return nil }
        guard ciclo.temAlteracaoNaViagem else { return 0 }
        await EsperaComTeto.esperar(teto: tetoSyncAntesDeSair) {
            await self.sincronizarAntesDeSair()
        }
        return cicloNoBanco(id: cicloId)?.alteracoesNaoEnviadas
    }

    /// O servidor aceitou o "Sair da viagem" (ou respondeu que a conta já não
    /// participa): a viagem sai do aparelho, da lista, do widget e dos
    /// lembretes, sem o aviso "Você não participa mais" — foi a pessoa quem
    /// saiu. Só viagem de convidado.
    func saiuDaViagem(cicloId: UUID) {
        guard let modelContext else { return }
        guard let ciclo = cicloNoBanco(id: cicloId) else {
            allCiclos.removeAll { $0.id == cicloId }
            return
        }
        guard ciclo.ehConvidado else { return }
        tirarViagemCompartilhadaDoAparelho(ciclo, contexto: modelContext)
        viewModelLogger.info("Viagem compartilhada removida do aparelho: a conta saiu")
    }

    /// O servidor aceitou o "Remover" do dono: a conta já sai da lista de
    /// membros guardada; a releitura logo depois traz a do servidor por cima.
    func membroRemovido(cicloId: UUID, userId: String) {
        guard let ciclo = cicloNoBanco(id: cicloId) else { return }
        ciclo.tirarMembro(id: userId)
        salvarLocal()
    }

    /// A viagem relida depois do "Remover". Papel e membros são só do
    /// servidor e entram mesmo com alteração local; o resto da viagem segue
    /// as leituras de sempre, para uma resposta em voo não atropelar edição.
    func receberViagemRelida(_ lida: CicloSoftex, cicloId: UUID) {
        guard let backendId = lida.backendId,
              let ciclo = cicloNoBanco(id: cicloId), ciclo.backendId == backendId else { return }
        let papelAntes = ciclo.papel
        let membrosAntes = ciclo.membrosJSON
        ciclo.receberCompartilhamentoDoServidor(de: lida)
        guard ciclo.papel != papelAntes || ciclo.membrosJSON != membrosAntes else { return }
        salvarLocal()
    }

    /// A viagem que o `POST /convites/aceitar` devolveu (o convidado entrou,
    /// ou já participava, ou é o dono dela): grava no aparelho com o upsert
    /// de sempre (`salvarOuAtualizarCicloLocal`, que casa pelo `backendId` e
    /// respeita alteração local), põe na lista e relê os dias e gastos antes
    /// de devolver — a tela abre a viagem já com os gastos. Os dias que
    /// vieram na resposta não entram por aqui: a releitura passa pelo
    /// caminho normal da leitura dos dias (T1/T5).
    func receberViagemDoConvite(_ ciclo: CicloSoftex) async throws -> CicloSoftex {
        guard let modelContext else { throw Self.erroDeGravacaoLocal() }
        ciclo.dias = nil
        let local: CicloSoftex
        do {
            guard let salvo = try salvarOuAtualizarCicloLocal(ciclo) else { throw Self.erroDeGravacaoLocal() }
            local = salvo
        } catch let erro as APIError {
            throw erro
        } catch {
            registrarFalhaLocal("gravar viagem do convite", error)
            throw Self.erroDeGravacaoLocal()
        }
        try salvarContexto(modelContext)
        mesclarCiclosNaLista(upsertados: [local], removidos: [], userId: currentUser?.id ?? "")
        abrirViagem(local)
        await loadMoreDiasTask?.value
        return local
    }

    /// Carrega a viagem escolhida em Viagens sem mudar `cicloInicio`.
    func abrirViagem(_ ciclo: CicloSoftex) {
        loadMoreDiasTask?.cancel()
        loadMoreDiasTask = nil
        atualCiclo = ciclo
        index = allCiclos.firstIndex(where: { $0.id == ciclo.id }) ?? 0
        diasSkip = 0
        carregarDiasLocais()
        if let cicloId = ciclo.backendId, estaConectado() {
            hasMoreDias = true
            loadMoreDiasTask = Task { await loadMoreDias(cicloId: cicloId) }
        } else {
            hasMoreDias = false
        }
    }

    private func carregarDiasLocais() {
        let cicloLocalId = self.atualCiclo.id
        // Busca também os dias apagados: `atualCiclo.dias = ...` com só os vivos desligava do
        // ciclo (`dia.ciclo = nil`) o dia com exclusão pendente, e o `syncDeletions` (que filtra
        // por `dia.ciclo?.userId`) nunca o enviava (T1). As telas já filtram `deletadoEm == nil`.
        var descriptor = FetchDescriptor<DiaSoftex>(
            predicate: #Predicate { $0.ciclo?.id == cicloLocalId },
            sortBy: [SortDescriptor(\.dataLocal)]
        )
        descriptor.relationshipKeyPathsForPrefetching = [\.ciclo]
        var diasAtualizados: [DiaSoftex]
        do {
            diasAtualizados = try executarFetch(descriptor)
        } catch {
            registrarFalhaLocal("buscar dias locais", error)
            errorManager?.show(title: FrasesDeErroLocal.tituloLeitura,
                               message: FrasesDeErroLocal.leitura)
            return
        }

        // Recuperação defensiva: ciclos antigos/corrompidos podem ter perdido
        // seus dias. Se o ciclo tem um periodo valido, re-gera os dias localmente
        // para o usuario nao ficar bloqueado. Só para ciclo nunca sincronizado:
        // os dias de um ciclo com `backendId` vêm do servidor (`loadMoreDias`);
        // recriá-los aqui geraria clientIds novos que subiriam como duplicatas.
        if !diasAtualizados.contains(where: { $0.deletadoEm == nil }),
           atualCiclo.backendId == nil, !atualCiclo.periodo.isEmpty {
            diasAtualizados += reconstruirDiasParaCicloAtual()
        }

        self.atualCiclo.dias = diasAtualizados
        self.objectWillChange.send()
    }

    /// Gera `DiaSoftex` para o `atualCiclo` a partir do string `periodo`.
    /// Usado como fallback quando o array `dias` esta vazio/corrompido.
    @discardableResult
    private func reconstruirDiasParaCicloAtual() -> [DiaSoftex] {
        let periodo = atualCiclo.periodo
        let partes = periodo
            .split(separator: "-")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        guard partes.count == 2 else { return [] }

        // O ano é o de hoje no fuso do aparelho (o `periodo` não guarda ano).
        let anoAtual = DiaCivil(instante: Date(), fuso: DiaDoCalendario.fusoDoAparelho()).ano
        func diaDoPeriodo(_ texto: String) -> DiaCivil? {
            let p = texto.split(separator: "/").compactMap { Int($0) }
            guard p.count == 2 else { return nil }
            return DiaCivil(ano: anoAtual, mes: p[1], dia: p[0])
        }

        guard let inicio = diaDoPeriodo(partes[0]),
              let fim = diaDoPeriodo(partes[1]) else {
            return []
        }

        let safeDayCount = max(inicio.dias(ate: fim) + 1, 1)
        var dias: [DiaSoftex] = []

        for i in 0..<safeDayCount {
            let dia = DiaSoftex(clientId: UUID().uuidString, dia: inicio.somando(dias: i), saldo: atualCiclo.diaria)
            dia.ciclo = atualCiclo
            modelContext?.insert(dia)
            dias.append(dia)
        }

        salvarLocal()
        return dias
    }
    
    private final class IndiceDiasGastos {
        private var diasPorBackendId: [Int: [DiaSoftex]] = [:]
        private var diasPorClientId: [String: [DiaSoftex]] = [:]
        private var backendIdIndexadoDeDia: [UUID: Int] = [:]
        private var gastosPorBackendId: [Int: [GastosDia]] = [:]
        private var gastosPorClientId: [String: [GastosDia]] = [:]
        private var backendIdIndexadoDeGasto: [UUID: Int] = [:]

        init(dias: [DiaSoftex], gastos: [GastosDia]) {
            for dia in dias { adicionarDia(dia) }
            for gasto in gastos { adicionarGasto(gasto) }
        }

        func adicionarDia(_ dia: DiaSoftex) {
            if let anterior = backendIdIndexadoDeDia[dia.id], anterior != dia.backendId {
                diasPorBackendId[anterior]?.removeAll { $0.id == dia.id }
                backendIdIndexadoDeDia.removeValue(forKey: dia.id)
            }
            if let backendId = dia.backendId {
                var iguais = diasPorBackendId[backendId] ?? []
                if !iguais.contains(where: { $0.id == dia.id }) { iguais.append(dia) }
                diasPorBackendId[backendId] = iguais
                backendIdIndexadoDeDia[dia.id] = backendId
            }
            var porClientId = diasPorClientId[dia.clientId] ?? []
            if !porClientId.contains(where: { $0.id == dia.id }) { porClientId.append(dia) }
            diasPorClientId[dia.clientId] = porClientId
        }

        func removerDia(_ dia: DiaSoftex) {
            if let backendId = backendIdIndexadoDeDia.removeValue(forKey: dia.id) {
                diasPorBackendId[backendId]?.removeAll { $0.id == dia.id }
            }
            diasPorClientId[dia.clientId]?.removeAll { $0.id == dia.id }
        }

        func dia(backendId: Int?) -> DiaSoftex? {
            guard let backendId else { return nil }
            return diasPorBackendId[backendId]?.first
        }

        func dia(clientId: String) -> DiaSoftex? {
            let dias = diasPorClientId[clientId] ?? []
            return dias.first(where: { $0.deletadoEm == nil }) ?? dias.first
        }

        func duplicatas(de dia: DiaSoftex) -> [DiaSoftex] {
            (diasPorClientId[dia.clientId] ?? []).filter { $0.id != dia.id }
        }

        func adicionarGasto(_ gasto: GastosDia) {
            if let anterior = backendIdIndexadoDeGasto[gasto.id], anterior != gasto.backendId {
                gastosPorBackendId[anterior]?.removeAll { $0.id == gasto.id }
                backendIdIndexadoDeGasto.removeValue(forKey: gasto.id)
            }
            if let backendId = gasto.backendId {
                var iguais = gastosPorBackendId[backendId] ?? []
                if !iguais.contains(where: { $0.id == gasto.id }) { iguais.append(gasto) }
                gastosPorBackendId[backendId] = iguais
                backendIdIndexadoDeGasto[gasto.id] = backendId
            }
            var porClientId = gastosPorClientId[gasto.clientId] ?? []
            if !porClientId.contains(where: { $0.id == gasto.id }) { porClientId.append(gasto) }
            gastosPorClientId[gasto.clientId] = porClientId
        }

        func removerGasto(_ gasto: GastosDia) {
            if let backendId = backendIdIndexadoDeGasto.removeValue(forKey: gasto.id) {
                gastosPorBackendId[backendId]?.removeAll { $0.id == gasto.id }
            }
            gastosPorClientId[gasto.clientId]?.removeAll { $0.id == gasto.id }
        }

        func gasto(backendId: Int?) -> GastosDia? {
            guard let backendId else { return nil }
            return gastosPorBackendId[backendId]?.first
        }

        func gasto(clientId: String, no dia: DiaSoftex) -> GastosDia? {
            let gastos = (gastosPorClientId[clientId] ?? []).filter { $0.dia?.id == dia.id }
            return gastos.first(where: { $0.deletadoEm == nil }) ?? gastos.first
        }

        func gastos(backendId: Int) -> [GastosDia] {
            gastosPorBackendId[backendId] ?? []
        }
    }

    private func carregarIndiceDaPagina(_ dias: [DiaSoftex]) throws -> IndiceDiasGastos {
        let diasLocais = try buscarDiasDaPagina(dias)
        let gastosLocais = try buscarGastosDaPagina(diasServidor: dias, diasLocais: diasLocais)
        return IndiceDiasGastos(dias: diasLocais, gastos: gastosLocais)
    }

    private func buscarDiasDaPagina(_ dias: [DiaSoftex]) throws -> [DiaSoftex] {
        let backendIds = Array(Set(dias.compactMap(\.backendId)))
        let clientIds = Array(Set(dias.map(\.clientId)))
        var descriptor = FetchDescriptor<DiaSoftex>(
            predicate: #Predicate { dia in
                (dia.backendId.flatMap { id in backendIds.contains(id) } ?? false)
                    || clientIds.contains(dia.clientId)
            }
        )
        descriptor.relationshipKeyPathsForPrefetching = [\.gastos]
        return try executarFetch(descriptor)
    }

    private func buscarGastosDaPagina(diasServidor: [DiaSoftex], diasLocais: [DiaSoftex]) throws -> [GastosDia] {
        let backendIdsServidor = diasServidor.flatMap { $0.gastos.compactMap(\.backendId) }
        let backendIdsLocais = diasLocais.flatMap { $0.gastos.compactMap(\.backendId) }
        let backendIds = Array(Set(backendIdsServidor + backendIdsLocais))
        let clientIds = Array(Set(diasServidor.flatMap { $0.gastos.map(\.clientId) }))
        guard !backendIds.isEmpty || !clientIds.isEmpty else { return [] }
        var descriptor = FetchDescriptor<GastosDia>(
            predicate: #Predicate { gasto in
                (gasto.backendId.flatMap { id in backendIds.contains(id) } ?? false)
                    || clientIds.contains(gasto.clientId)
            }
        )
        descriptor.relationshipKeyPathsForPrefetching = [\.dia]
        return try executarFetch(descriptor)
    }

    /// `fotos`: dias e gastos da viagem na largada da leitura. O que mudou
    /// depois dela fica como está, como uma alteração local (T1).
    private func salvarOuAtualizarDiaLocal(
        _ dia: DiaSoftex, no ciclo: CicloSoftex, indice: IndiceDiasGastos, fotos: FotosDaLargada? = nil
    ) {
        // Casa pelo backendId e, sem ele, pelo clientId: um dia criado no iPhone que ainda não tinha
        // recebido o backendId não era reconhecido e o do servidor entrava como outro dia (10/11:
        // cada data aparecia duas vezes ao escolher a data do gasto).
        if let existente = indice.dia(backendId: dia.backendId) ?? indice.dia(clientId: dia.clientId) {
            // T1: com alteração local ainda não enviada, o servidor traz a versão antiga.
            // Só completa o que falta para casar; campos e status ficam como o usuário deixou.
            // Dia que mudou desde a largada (saldo de um gasto editado que já subiu)
            // também: a resposta é de antes da mudança.
            if CicloSoftex.temAlteracaoLocal(existente.syncStatus, deletadoEm: existente.deletadoEm)
                || fotos?.mudou(existente) == true {
                if existente.backendId == nil {
                    existente.backendId = dia.backendId
                    indice.adicionarDia(existente)
                }
                if existente.ciclo == nil { existente.ciclo = ciclo }
                // Dia com exclusão pendente: nada do servidor entra nele (não revive).
                guard existente.deletadoEm == nil else { return }
                for gasto in dia.gastos {
                    salvarOuAtualizarGastoLocal(gasto, no: existente, indice: indice, fotos: fotos)
                }
                absorverDuplicatas(de: existente, indice: indice, fotos: fotos)
                absorverDuplicatasDeGasto(no: existente, indice: indice, fotos: fotos)
                return
            }
            existente.backendId = dia.backendId ?? existente.backendId
            indice.adicionarDia(existente)
            // Compara como data de calendário: só grava quando o dia mudou.
            if existente.diaCivil != dia.diaCivil { existente.diaCivil = dia.diaCivil }
            existente.saldo = dia.saldo
            existente.ciclo = ciclo
            fotos?.registrar(existente)
            for gasto in dia.gastos {
                salvarOuAtualizarGastoLocal(gasto, no: existente, indice: indice, fotos: fotos)
            }
            existente.syncStatus = .synced
            existente.syncError = nil
            absorverDuplicatas(de: existente, indice: indice, fotos: fotos)
            absorverDuplicatasDeGasto(no: existente, indice: indice, fotos: fotos)
            return
        }
        dia.syncStatus = .synced
        dia.syncError = nil
        dia.ciclo = ciclo
        modelContext?.insert(dia)
        indice.adicionarDia(dia)
        fotos?.registrar(dia)
        for gasto in dia.gastos {
            salvarOuAtualizarGastoLocal(gasto, no: dia, indice: indice, fotos: fotos)
        }
    }

    /// Duplicatas que já ficaram no aparelho (mesmo clientId, outro registro): os gastos delas
    /// passam para o dia que ficou e elas saem. Roda a cada carga dos dias do servidor.
    private func absorverDuplicatas(de dia: DiaSoftex, indice: IndiceDiasGastos, fotos: FotosDaLargada? = nil) {
        for outro in indice.duplicatas(de: dia) {
            for gasto in Array(outro.gastos) {
                if let fotos {
                    fotos.acompanhar(gasto) { gasto.dia = dia }
                } else {
                    gasto.dia = dia
                }
            }
            modelContext?.delete(outro)
            indice.removerDia(outro)
        }
    }

    /// Duplicatas de gasto que já ficaram no aparelho (mesmo `backendId` em registros
    /// diferentes): fica a cópia com alteração local ainda não enviada (edição ou
    /// exclusão pendente — sem isso o valor antigo voltava ou o gasto apagado
    /// ressurgia); entre elas, a de nota guardada, senão a mais antiga. Sem
    /// alteração local em nenhuma, vale a regra de antes: a de nota guardada,
    /// senão a mais antiga. Se a que fica não tem nota guardada e uma das que
    /// saem tem, os bytes cifrados migram para ela (sem decifrar) antes do
    /// delete, para a nota não se perder. Roda a cada carga dos dias do
    /// servidor, junto com a dedup de dia (T6).
    private func absorverDuplicatasDeGasto(no dia: DiaSoftex, indice: IndiceDiasGastos, fotos: FotosDaLargada? = nil) {
        for backendId in Set(dia.gastos.compactMap(\.backendId)) {
            let iguais = indice.gastos(backendId: backendId)
            guard iguais.count > 1 else { continue }
            let comAlteracao = iguais.filter {
                CicloSoftex.temAlteracaoLocal($0.syncStatus, deletadoEm: $0.deletadoEm)
            }
            let candidatos = comAlteracao.isEmpty ? iguais : comAlteracao
            guard let fica = candidatos.first(where: { $0.comprovanteDataCriptografado != nil })
                ?? candidatos.min(by: { $0.criadoEm < $1.criadoEm }) else { continue }
            if fica.comprovanteDataCriptografado == nil && !fica.comprovanteParaRemover,
               let doadora = iguais.first(where: { $0.id != fica.id && $0.comprovanteDataCriptografado != nil }) {
                let migrarNota = {
                    fica.comprovanteDataCriptografado = doadora.comprovanteDataCriptografado
                    fica.comprovanteMime = doadora.comprovanteMime
                }
                if let fotos { fotos.acompanhar(fica, migrarNota) } else { migrarNota() }
            }
            for outro in iguais where outro.id != fica.id {
                modelContext?.delete(outro)
                indice.removerGasto(outro)
            }
        }
    }

    private func salvarOuAtualizarGastoLocal(
        _ gasto: GastosDia, no dia: DiaSoftex, indice: IndiceDiasGastos, fotos: FotosDaLargada? = nil
    ) {
        // Casa pelo backendId e, sem ele, pelo clientId dentro do mesmo dia: um gasto criado
        // no iPhone cujo POST o servidor já processou mas que ainda não tinha o backendId
        // gravado (resposta perdida ou refresh com o POST em voo) entrava como segundo
        // gasto, duplicando o lançamento na lista (T6).
        if let existente = indice.gasto(backendId: gasto.backendId)
            ?? indice.gasto(clientId: gasto.clientId, no: dia) {
            // Quem lançou é só do servidor (o app nunca o envia): entra mesmo
            // com alteração local.
            existente.receberLancadoPorDoServidor(de: gasto)
            // A hora de criação também (`HoraDoServidor`): fica a mais antiga,
            // mesmo com alteração local; não mexe em título, valor nem status.
            existente.receberCriadoEmDoServidor(de: gasto)
            // T1: edição ou exclusão pendente vence a versão do servidor; só completa
            // o `backendId` para o próximo sync fazer PUT/DELETE em vez de POST.
            // Gasto que mudou desde a largada da leitura também fica, mesmo já
            // `.synced`: a edição subiu e a resposta em voo é de antes dela.
            if CicloSoftex.temAlteracaoLocal(existente.syncStatus, deletadoEm: existente.deletadoEm)
                || fotos?.mudou(existente) == true {
                if existente.backendId == nil {
                    existente.backendId = gasto.backendId
                    indice.adicionarGasto(existente)
                }
                return
            }
            existente.backendId = gasto.backendId ?? existente.backendId
            indice.adicionarGasto(existente)
            existente.titulo = gasto.titulo
            existente.valor = gasto.valor
            existente.categoria = gasto.categoria
            existente.moedaOriginal = gasto.moedaOriginal
            existente.valorOriginal = gasto.valorOriginal
            existente.cotacao = gasto.cotacao
            // Resposta sem a chave `divisao` (servidor que não a conhece) não
            // apaga a divisão já enviada.
            existente.receberDivisaoDoServidor(de: gasto)
            // Idem a marca "quem pagou"; valor desconhecido já chega como
            // "não informado" e não volta ao servidor (o `PUT` só a manda
            // quando a pessoa mexe).
            existente.receberPagoPorDoServidor(de: gasto)
            existente.comprovanteUrl = gasto.comprovanteUrl
            existente.openFinanceStatusRaw = gasto.openFinanceStatusRaw
            existente.openFinanceMatchBackendId = gasto.openFinanceMatchBackendId
            existente.openFinanceTransactionBackendId = gasto.openFinanceTransactionBackendId
            existente.openFinanceProviderTransactionId = gasto.openFinanceProviderTransactionId
            existente.openFinanceTransactionDescription = gasto.openFinanceTransactionDescription
            existente.openFinanceTransactionAmount = gasto.openFinanceTransactionAmount
            existente.openFinanceTransactionDate = gasto.openFinanceTransactionDate
            existente.openFinanceMatchScore = gasto.openFinanceMatchScore
            existente.openFinanceMatchConfirmed = gasto.openFinanceMatchConfirmed
            existente.dia = dia
            existente.syncStatus = .synced
            existente.syncError = nil
            fotos?.registrar(existente)
            return
        }
        gasto.syncStatus = .synced
        gasto.syncError = nil
        gasto.dia = dia
        modelContext?.insert(gasto)
        indice.adicionarGasto(gasto)
        fotos?.registrar(gasto)
    }

    /// Upsert de um ciclo vindo do servidor: casa pelo `backendId` e, sem ele, pelo `clientId`.
    /// Interno (não `private`) para os testes. Falha de leitura do SwiftData sobe:
    /// tratá-la como "não achou" inseria a mesma viagem de novo.
    @discardableResult
    func salvarOuAtualizarCicloLocal(_ ciclo: CicloSoftex) throws -> CicloSoftex? {
        let userId = currentUser?.id ?? ""
        let existente = try buscarCicloLocalExistente(
            backendId: ciclo.backendId, clientId: ciclo.clientId, userId: userId
        )
        return aplicarUpsertCicloLocal(ciclo, existente: existente, userId: userId)
    }

    /// Aplica o upsert depois da busca. Separar as duas fases deixa a página do
    /// servidor procurar todas as viagens antes de mexer na primeira: uma falha
    /// de leitura no meio não insere nem atualiza nada pela metade.
    private func aplicarUpsertCicloLocal(
        _ ciclo: CicloSoftex, existente: CicloSoftex?, userId: String, fotos: FotosDaLargada? = nil
    ) -> CicloSoftex? {
        ciclo.userId = userId

        if let existente {
            // T1: edição ou exclusão pendente vence a versão (antiga) do servidor; só
            // completa o `backendId` para o próximo sync fazer PUT/DELETE em vez de POST.
            // Viagem que mudou desde a largada da leitura (mesmo já `.synced`: a
            // edição subiu enquanto a resposta estava em voo) também fica.
            // Papel e membros são só do servidor (o app nunca os envia): entram
            // mesmo com alteração local. Nunca mexem no grupo "Dividir com
            // amigos" (`participantesJSON`).
            existente.receberCompartilhamentoDoServidor(de: ciclo)
            // A hora de criação idem (`HoraDoServidor`: fica a mais antiga).
            existente.receberCriadoEmDoServidor(de: ciclo)
            if CicloSoftex.temAlteracaoLocal(existente.syncStatus, deletadoEm: existente.deletadoEm)
                || fotos?.mudou(existente) == true {
                if existente.backendId == nil { existente.backendId = ciclo.backendId }
                return existente
            }
            existente.titulo = ciclo.titulo
            existente.valor_total = ciclo.valor_total
            // Gasto/dia local ainda não enviado: o total do servidor não o conta.
            existente.receberGastoTotalDoServidor(ciclo.gasto_total)
            existente.periodo = ciclo.periodo
            existente.diaria = ciclo.diaria
            existente.moeda = ciclo.moeda
            // Resposta sem a chave `participantes` não apaga o grupo.
            existente.receberParticipantesDoServidor(de: ciclo)
            existente.backendId = ciclo.backendId ?? existente.backendId
            existente.userId = userId
            existente.syncStatus = .synced
            existente.syncError = nil
            fotos?.registrar(existente)
            return existente
        }

        ciclo.syncStatus = .synced
        ciclo.syncError = nil
        modelContext?.insert(ciclo)
        fotos?.registrar(ciclo)
        return ciclo
    }

    /// Inclui ciclos com exclusão pendente: casar com eles impede que o refresh os reviva.
    private func buscarCicloLocalExistente(backendId: Int?, clientId: String, userId: String) throws -> CicloSoftex? {
        if let porBackend = try buscarCicloLocal(backendId: backendId, userId: userId) {
            return porBackend
        }
        return try buscarCicloLocal(clientId: clientId, userId: userId)
    }

    private func buscarCicloLocal(backendId: Int?, userId: String) throws -> CicloSoftex? {
        guard let backendId else { return nil }
        let descriptor = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.backendId == backendId && $0.userId == userId }
        )
        return try executarFetch(descriptor).first
    }

    private func buscarCicloLocal(clientId: String, userId: String) throws -> CicloSoftex? {
        let descriptor = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.clientId == clientId && $0.userId == userId }
        )
        return try executarFetch(descriptor).first
    }
    
    /// Cria a viagem de `inicio` a `fim` (datas de calendário, inclusive; no
    /// mínimo um dia). A tela converte as datas escolhidas com o fuso do
    /// aparelho antes de chamar (`docs/fuso-horario.md`).
    /// `moeda`: código ISO 4217 da viagem (padrão `"BRL"`).
    func createNewCiclo(inicio: DiaCivil, fim: DiaCivil, totalValue: Decimal, titulo: String, moeda: String = "BRL") async throws {
        try garantirGravavel()
        let dias: [DiaLoteRequest] = createAllDiasLoteRequest(de: inicio, ate: fim)

        // Mesma diária que o servidor grava (arredondada a 2 casas): a crua
        // (33,3333…) ficava diferente do que voltava na leitura — e vira o
        // saldo de cada dia em `salvarNovoCicloLocal`.
        let saldo = ValoresViagem.diaria(total: totalValue, dias: dias.count)
        let periodo = createPeriodoString(from: inicio, to: fim)

        let newCiclo = CicloSoftex(userId: currentUser?.id ?? "", valor_total: totalValue, gasto_total: Decimal(0), periodo: periodo, diaria: saldo, titulo: LimiteTexto.titulo(titulo), dias: nil)
        newCiclo.moeda = moeda
        try await postToNetwork(newCiclo: newCiclo, dias: dias)
    }
    
    /// `moeda`: nova moeda da viagem (ISO 4217); `nil` (padrão) mantém a que
    /// ela já tem — a tela de edição de hoje não conhece moeda e não pode
    /// voltar para reais uma viagem em outra moeda criada em outro aparelho.
    /// `participantes`: o grupo novo da viagem (sem o dono); `nil` (padrão)
    /// mantém o que ela tem, e `[]` tira o grupo (o `PUT` manda a lista
    /// vazia). Quem ainda está em algum gasto vivo não pode sair: lança
    /// `ErroGrupoComGasto` antes de mexer no banco (o servidor recusaria com
    /// 422 e a viagem ficaria falhando).
    ///
    /// Forma antiga, pelo id do servidor: acha a viagem e segue pelo id local
    /// (`editCiclo(id:)`).
    func editCiclo(cicloId: Int, ciclo: CicloSoftex, dias: [DiaLoteRequest]? = nil, moeda: String? = nil,
                   participantes: [Participante]? = nil) async throws {
        guard let cicloLocal = self.allCiclos.first(where: { $0.backendId == cicloId }) else {
            viewModelLogger.warning("editCiclo: ciclo nao encontrado allCiclos backendId=\(cicloId, privacy: .public)")
            throw ViagemApagada()
        }
        try await editCiclo(id: cicloLocal.id, ciclo: ciclo, dias: dias, moeda: moeda, participantes: participantes)
    }

    /// Edita a viagem pelo id local (`UUID`): vale também para a viagem que
    /// ainda não subiu (sem `backendId`, criada sem internet ou parada em
    /// "Assinatura necessária"). Ela fica `.pending` e o `syncCiclos` a sobe
    /// num `POST` só, já com os campos novos; os dias tirados que nunca
    /// subiram saem sem pedido (T7) e os novos sobem no lote.
    func editCiclo(id: UUID, ciclo: CicloSoftex, dias: [DiaLoteRequest]? = nil, moeda: String? = nil,
                   participantes: [Participante]? = nil) async throws {
        guard let cicloLocal = self.allCiclos.first(where: { $0.id == id }) else {
            viewModelLogger.warning("editCiclo: ciclo nao encontrado allCiclos id=\(id, privacy: .public)")
            throw ViagemApagada()
        }
        guard cicloLocal.deletadoEm == nil else {
            viewModelLogger.warning("editCiclo: ciclo apagado id=\(id, privacy: .public)")
            throw ViagemApagada()
        }
        // Viagem compartilhada: só o dono edita a viagem (e cria ou apaga dia).
        guard !cicloLocal.ehConvidado else { throw SoODonoPodeFazerIsso() }
        try garantirGravavel()
        if let participantes {
            let ficam = Set(participantes.map(\.id)).union([AcertoDaViagem.idDono])
            if !GrupoDaViagem.idsEmGasto(cicloLocal).isSubset(of: ficam) {
                throw ErroGrupoComGasto()
            }
        }

        // Sem título nem valor no log.
        viewModelLogger.info("editCiclo: atualizando cicloLocal id=\(id, privacy: .public) backendId=\(cicloLocal.backendId.map(String.init) ?? "nil", privacy: .public)")
        // Sem `await` daqui até o save: o que é guardado agora é o que o
        // desfazer volta se a gravação falhar.
        let antes = EstadoDaViagemAntes(de: cicloLocal)
        var diasMarcados: [(dia: DiaSoftex, deletadoEm: Date?, syncStatusRaw: String)] = []
        var gastosMarcados: [(gasto: GastosDia, deletadoEm: Date?, syncStatusRaw: String)] = []
        var diasInseridos: [DiaSoftex] = []

        cicloLocal.titulo = LimiteTexto.titulo(ciclo.titulo)
        cicloLocal.valor_total = ciclo.valor_total
        cicloLocal.diaria = ciclo.diaria
        cicloLocal.periodo = ciclo.periodo
        if let moeda { cicloLocal.moeda = moeda }
        if let participantes { cicloLocal.definirParticipantes(participantes) }
        cicloLocal.syncStatus = .pending
        cicloLocal.syncError = nil

        if let novasDatas = dias, !novasDatas.isEmpty {
            // Datas de calendário: o mesmo dia é o mesmo dia em qualquer fuso
            // (antes, trocar de fuso fazia um dia existente "sair" do
            // intervalo e ser apagado com os gastos).
            let datasNovas = Set(novasDatas.map(\.diaCivil))

            if let diasExistentes = cicloLocal.dias {
                for dia in diasExistentes where dia.deletadoEm == nil {
                    if !datasNovas.contains(dia.diaCivil) {
                        // Marca mesmo sem backendId: o syncDeletions recupera o id
                        // de um dia cujo POST se perdeu (T7) e não envia nada
                        // para o que nunca subiu.
                        diasMarcados.append((dia, dia.deletadoEm, dia.syncStatusRaw))
                        dia.deletadoEm = Date()
                        dia.syncStatus = .pending
                        for gasto in dia.gastos where gasto.deletadoEm == nil {
                            gastosMarcados.append((gasto, gasto.deletadoEm, gasto.syncStatusRaw))
                            gasto.deletadoEm = Date()
                            gasto.syncStatus = .pending
                            cicloLocal.gasto_total -= gasto.valor
                        }
                    }
                }
            }

            let diasVivos = Set((cicloLocal.dias ?? []).filter { $0.deletadoEm == nil }.map(\.diaCivil))
            for novo in novasDatas {
                if !diasVivos.contains(novo.diaCivil) {
                    let dia = DiaSoftex(
                        clientId: novo.clientId ?? UUID().uuidString,
                        dia: novo.diaCivil,
                        saldo: cicloLocal.diaria,
                        gastos: []
                    )
                    dia.ciclo = cicloLocal
                    modelContext?.insert(dia)
                    diasInseridos.append(dia)
                    // Não faça append manual em relação inversa: definir dia.ciclo basta.
                }
            }
        }

        do {
            try salvarLocalOuLancar()
        } catch {
            // Desfaz só esta edição: um save que falha deixa tudo pendente no
            // contexto, e o próximo save de qualquer coisa gravaria a viagem
            // encurtada (dias e gastos apagados, total descontado) que a tela
            // disse não ter salvo. Nunca `rollback`: apagaria outras telas.
            for dia in diasInseridos {
                dia.ciclo = nil
                if dia.modelContext != nil { modelContext?.delete(dia) }
            }
            for marcado in gastosMarcados {
                marcado.gasto.deletadoEm = marcado.deletadoEm
                marcado.gasto.syncStatusRaw = marcado.syncStatusRaw
            }
            for marcado in diasMarcados {
                marcado.dia.deletadoEm = marcado.deletadoEm
                marcado.dia.syncStatusRaw = marcado.syncStatusRaw
            }
            antes.restaurar(em: cicloLocal)
            throw error
        }

        if let index = self.allCiclos.firstIndex(where: { $0.id == id }) {
            self.allCiclos[index] = cicloLocal
        }

        if self.atualCiclo.id == id {
            self.atualCiclo = cicloLocal
        }

        Task {
            await pedirEnvio()
        }
    }
    
    func deleteCiclo(ciclo: CicloSoftex) async throws {
        // Viagem compartilhada: só o dono apaga a viagem (o convidado sai
        // dela pelo `DELETE /ciclos/{id}/participantes/{id}`).
        guard !ciclo.ehConvidado else { throw SoODonoPodeFazerIsso() }
        let cicloId = ciclo.id

        if let index = self.allCiclos.firstIndex(where: { $0.id == cicloId }) {
            self.allCiclos.remove(at: index)
        }

        if self.atualCiclo.id == cicloId {
            if let primeiroCiclo = self.cicloInicio ?? self.allCiclos.first {
                self.atualCiclo = primeiroCiclo
                if let firstIndex = self.allCiclos.firstIndex(of: primeiroCiclo) {
                    self.index = firstIndex
                } else {
                    self.index = 0
                }
            } else {
                self.atualCiclo = CicloSoftex.vazio
                self.index = 0
            }
        }

        // T7: sem backendId, mas com envio já tentado, a viagem pode existir no
        // servidor (resposta do POST perdida): marca e o syncDeletions descobre
        // o id repetindo o POST com o mesmo client_id e manda o DELETE. Viagem
        // nunca enviada sai só do aparelho.
        if ciclo.backendId != nil || ciclo.podeTerSidoCriadoNoServidor {
            ciclo.deletadoEm = Date()
            ciclo.syncStatus = .pending
            salvarLocal()

            Task {
                await pedirEnvio()
            }
        } else {
            modelContext?.delete(ciclo)
            salvarLocal()
        }
    }

    private func salvarCicloLocal(_ ciclo: CicloSoftex) throws {
        try salvarOuAtualizarCicloLocal(ciclo)
        salvarLocal()
    }
    
    /// Um pedido por data de `inicio` a `fim`, inclusive; `fim` antes de
    /// `inicio` dá só o dia de `inicio` (no mínimo um dia, como antes).
    func createAllDiasLoteRequest(de inicio: DiaCivil, ate fim: DiaCivil) -> [DiaLoteRequest] {
        let datas = inicio.ate(fim)
        return (datas.isEmpty ? [inicio] : datas).map {
            DiaLoteRequest(clientId: UUID().uuidString, dia: $0)
        }
    }

    private func createPeriodoString(from: DiaCivil, to: DiaCivil) -> String {
        String(format: "%02d/%02d - %02d/%02d", from.dia, from.mes, to.dia, to.mes)
    }

    /// Insere a viagem e os dias e grava. Se o save falha, tira do contexto
    /// o que acabou de inserir e relança: sem isso o próximo save de outra
    /// coisa gravaria a viagem que a tela disse não ter criado (e criar de
    /// novo deixaria duas). Nunca `rollback`: apagaria outras telas.
    private func salvarNovoCicloLocal(_ ciclo: CicloSoftex, comDias diasRequests: [DiaLoteRequest]) throws {
        viewModelLogger.info("salvarNovoCicloLocal: inserindo ciclo id=\(ciclo.id, privacy: .public) clientId=\(ciclo.clientId, privacy: .private) userId=\(ciclo.userId, privacy: .private)")
        ciclo.syncStatus = .pending
        modelContext?.insert(ciclo)

        let dias: [DiaSoftex] = diasRequests.compactMap { req in
            let dia = DiaSoftex(clientId: req.clientId ?? UUID().uuidString, dia: req.diaCivil, saldo: ciclo.diaria)
            dia.ciclo = ciclo
            dia.syncStatus = .pending
            modelContext?.insert(dia)
            return dia
        }
        ciclo.dias = dias
        do {
            try salvarLocalOuLancar()
        } catch {
            for dia in dias {
                dia.ciclo = nil
                if dia.modelContext != nil { modelContext?.delete(dia) }
            }
            ciclo.dias = []
            if ciclo.modelContext != nil { modelContext?.delete(ciclo) }
            throw error
        }
        viewModelLogger.info("salvarNovoCicloLocal: save concluido, syncStatus=\(ciclo.syncStatus.rawValue, privacy: .public)")
    }

    private func postToNetwork(newCiclo: CicloSoftex, dias: [DiaLoteRequest]) async throws {
        // Falha ao gravar: lança antes de mexer na lista, na viagem aberta e
        // no envio — a tela avisa no formulário e nada fica pela metade.
        try salvarNovoCicloLocal(newCiclo, comDias: dias)

        self.allCiclos.insert(newCiclo, at: 0)
        // Abre a viagem do início (como no carregamento): criar uma viagem no
        // período de outra não tira a que está em andamento do lugar.
        let aberta = cicloInicio ?? newCiclo
        self.atualCiclo = aberta
        self.index = allCiclos.firstIndex(where: { $0.id == aberta.id }) ?? 0

        Task {
            await pedirEnvio()
        }
    }
    
    /// `moedaOriginal`/`valorOriginal`/`cotacao`: gasto feito em outra moeda
    /// (`value` é o valor já em reais). `nil` (padrão): gasto em reais.
    /// `divisao`: quem pagou e entre quem o gasto foi dividido; `nil`
    /// (padrão): gasto só do dono. Divisão por valores que não soma `value`
    /// lança `ErroDivisaoNaoFecha` antes de gravar.
    /// `quemPagou`: `.manter` (padrão) deixa o gasto "não informado";
    /// `.definir` grava a marca (o `POST` só manda a chave com marca).
    func createNewGasto(
        title: String, value: Decimal, dia: DiaSoftex, categoria: Categoria,
        comprovante: Data? = nil, comprovanteMime: String = "image/jpeg",
        moedaOriginal: String? = nil, valorOriginal: Decimal? = nil, cotacao: Decimal? = nil,
        divisao: DivisaoDoGasto? = nil, quemPagou: MudancaNoQuemPagou = .manter
    ) async throws {
        try garantirGravavel()
        guard let modelContext else {
            throw Self.erroDeGravacaoLocal()
        }

        guard let diaNoCiclo = self.atualCiclo.dias?.first(where: { $0.id == dia.id }),
              diaNoCiclo.deletadoEm == nil,
              dia.deletadoEm == nil,
              self.atualCiclo.deletadoEm == nil,
              dia.ciclo?.deletadoEm == nil,
              diaNoCiclo.ciclo?.deletadoEm == nil else {
            throw DiaApagado()
        }

        if let divisao, !divisao.fecha(com: value) {
            throw ErroDivisaoNaoFecha()
        }

        let novoGasto = GastosDia(
            valor: value,
            titulo: LimiteTexto.titulo(title),
            categoria: categoria,
            dia: dia,
            backendId: nil,
            comprovanteUrl: nil,
            comprovanteMime: comprovanteMime
        )
        novoGasto.moedaOriginal = moedaOriginal
        novoGasto.valorOriginal = valorOriginal
        novoGasto.cotacao = cotacao
        novoGasto.divisaoJSON = JSONLivre.texto(de: divisao)
        quemPagou.aplicar(em: novoGasto)

        // Sem `await` daqui até o save: a viagem que recebe o valor é a mesma
        // que o desfazer corrige.
        let ciclo = self.atualCiclo
        var somouNoTotal = false
        do {
            if let comprovante {
                // A chave indisponível falha o lançamento inteiro: a tela avisa e o
                // rascunho fica para tentar de novo, sem gasto salvo sem a nota.
                try novoGasto.gravarComprovante(comprovante, crypto: crypto)
            }

            modelContext.insert(novoGasto)

            ciclo.gasto_total += novoGasto.valor
            somouNoTotal = true
            if self.index < self.allCiclos.count {
                self.allCiclos[self.index] = ciclo
            }

            try salvarContexto(modelContext)
        } catch {
            // Desfaz só este lançamento (molde do `RegistroApplePay.gravarGasto`):
            // o `GastosDia(dia:)` já pode estar no contexto pela relação com o
            // dia, e um save que falha deixa tudo pendente. Sem isto, o próximo
            // save de qualquer coisa gravaria o gasto que a tela disse não ter
            // salvo (e um segundo toque em Salvar o duplicaria, somando o valor
            // duas vezes). Nunca `rollback`: apagaria alterações de outras telas.
            if somouNoTotal { ciclo.gasto_total -= novoGasto.valor }
            novoGasto.dia = nil
            if novoGasto.modelContext != nil { modelContext.delete(novoGasto) }
            throw error
        }
        // Dia com gasto não recebe o lembrete daquela noite.
        atualizarDepoisDeGravar()

        Task {
            await pedirEnvio()
        }
    }

    func anexarComprovante(gastoId: UUID, imageData: Data, mime: String = "image/jpeg") async throws {
        try garantirGravavel()
        guard let modelContext else {
            throw Self.erroDeGravacaoLocal()
        }
        guard let gasto = try encontrarGasto(id: gastoId), gasto.deletadoEm == nil else {
            throw GastoApagado()
        }
        // Estado de antes, para desfazer se o save falhar. Sem `await` daqui
        // até o save.
        let antes = EstadoDoGastoAntes(de: gasto)
        try gasto.gravarComprovante(imageData, crypto: crypto)
        // Gasto parado (P4): a nota nova é conteúdo novo, vale tentar do zero.
        if gasto.parouDeEnviar { PoliticaDeReenvio.recomecar(gasto) }
        gasto.comprovanteMime = mime
        gasto.comprovanteParaRemover = false
        gasto.syncStatus = .pending
        do {
            try salvarContexto(modelContext)
        } catch {
            // A tela diz que não anexou: a nota não pode ficar em memória e
            // subir no próximo save de outra coisa. Só esta operação, nunca
            // `rollback`.
            antes.restaurar(em: gasto)
            throw error
        }

        Task {
            await pedirEnvio()
        }
    }

    func removerComprovante(gastoId: UUID) async throws {
        guard let modelContext else {
            throw Self.erroDeGravacaoLocal()
        }
        guard let gasto = try encontrarGasto(id: gastoId), gasto.deletadoEm == nil else {
            throw GastoApagado()
        }
        let antes = EstadoDoGastoAntes(de: gasto)
        if gasto.parouDeEnviar { PoliticaDeReenvio.recomecar(gasto) }
        gasto.removerComprovante()
        gasto.comprovanteParaRemover = true
        gasto.syncStatus = .pending
        do {
            try salvarContexto(modelContext)
        } catch {
            // A nota guardada volta, sem pedido de remoção pendurado.
            antes.restaurar(em: gasto)
            throw error
        }

        Task {
            await pedirEnvio()
        }
    }
    
    /// "Tentar de novo" do gasto parado (P4): volta para a fila do zero
    /// (`.pending`, sem erro, `tentativas = 0`, sem prazo) e pede o envio
    /// forçado. Gasto que não está parado fica como está.
    func tentarDeNovoGasto(gastoId: UUID) async throws {
        guard let modelContext else {
            throw Self.erroDeGravacaoLocal()
        }
        guard let gasto = try encontrarGasto(id: gastoId), gasto.deletadoEm == nil else {
            throw GastoApagado()
        }
        guard gasto.parouDeEnviar else { return }
        let antes = EstadoDoGastoAntes(de: gasto)
        PoliticaDeReenvio.recomecar(gasto)
        do {
            try salvarContexto(modelContext)
        } catch {
            // Continua parado (mesmo erro, tentativas e prazo): a tela segue
            // com "Tentar de novo".
            antes.restaurar(em: gasto)
            throw error
        }

        Task {
            await pedirEnvio()
        }
    }

    /// `nil` só quando o gasto não está no aparelho. Erro do banco lança a
    /// frase de leitura (`FrasesDeErroLocal.leitura`), nunca vira
    /// "Este gasto foi apagado."
    private func encontrarGasto(id: UUID) throws -> GastosDia? {
        let descriptor = FetchDescriptor<GastosDia>(
            predicate: #Predicate { $0.id == id }
        )
        do {
            return try executarFetch(descriptor).first
        } catch {
            registrarFalhaLocal("buscar gasto local", error)
            throw Self.erroDeLeituraLocal()
        }
    }
    
    func deleteGasto(gastoID: UUID) async throws {
        guard let modelContext else {
            throw Self.erroDeGravacaoLocal()
        }
        guard let dias = atualCiclo.dias else {
            throw APIError.serverError(message: "Ciclo atual não possui dias", requestId: "-", statusCode: 404)
        }
        
        var gastoParaDeletar: GastosDia?

        for dia in dias {
            if let gasto = dia.gastos.first(where: { $0.id == gastoID }) {
                gastoParaDeletar = gasto
                break
            }
        }

        guard let gasto = gastoParaDeletar, gasto.deletadoEm == nil else {
            return
        }

        // Estado de antes, para desfazer se o save falhar (o `recomecar` mexe
        // em quatro deles). Sem `await` daqui até o save.
        let ciclo = self.atualCiclo
        let deletadoEmAntes = gasto.deletadoEm
        let syncStatusAntes = gasto.syncStatus
        let syncErrorAntes = gasto.syncError
        let tentativasAntes = gasto.tentativas
        let proximaTentativaEmAntes = gasto.proximaTentativaEm

        ciclo.gasto_total -= gasto.valor

        if self.index < self.allCiclos.count {
            self.allCiclos[self.index] = ciclo
        }

        // Sempre marca (com ou sem backendId): o syncDeletions decide. Com envio
        // já tentado e sem backendId, ele recupera o id e manda o DELETE (T7);
        // nunca enviado, só marca como feito, sem requisição.
        // Gasto parado (P4): volta do zero antes de marcar, senão o
        // `syncDeletions` o deixaria de fora para sempre. Sem `backendId`, o
        // servidor recusou todo POST dele: sai sem requisição; com `backendId`,
        // o DELETE sobe.
        if gasto.parouDeEnviar { PoliticaDeReenvio.recomecar(gasto) }
        gasto.deletadoEm = Date()
        gasto.syncStatus = .pending
        do {
            try salvarContexto(modelContext)
        } catch {
            // A tela diz "não foi possível apagar": o gasto volta vivo e o
            // total volta, senão o segundo toque sairia calado (idempotente) e
            // a exclusão só gravaria no próximo save de outra coisa. Só esta
            // operação é desfeita, nunca `rollback`.
            gasto.deletadoEm = deletadoEmAntes
            gasto.syncStatus = syncStatusAntes
            gasto.syncError = syncErrorAntes
            gasto.tentativas = tentativasAntes
            gasto.proximaTentativaEm = proximaTentativaEmAntes
            ciclo.gasto_total += gasto.valor
            throw error
        }
        // Era o único gasto do dia: o lembrete daquela noite volta.
        atualizarDepoisDeGravar()

        Task {
            await pedirEnvio()
        }
    }
    
    /// `moeda`: `.manter` (padrão) deixa a moeda, o valor original e a cotação
    /// que o gasto já tem — a tela de edição de hoje não conhece moeda e não
    /// pode apagar a cotação de um gasto em euros lançado em outro aparelho.
    /// Só `.reais` manda as três chaves com `null` no `PUT`.
    /// `divisao`: mesmo molde. `.manter` (padrão) deixa a divisão feita em
    /// outro aparelho e o `PUT` a reenvia; `.remover` manda `divisao: null`.
    /// Mudar o valor de um gasto dividido por valores com `.manter` deixa a
    /// divisão "a refazer" (`GastosDia.divisaoARefazer`; o `PUT` não manda a
    /// chave). `.definir` com partes que não somam `value` lança
    /// `ErroDivisaoNaoFecha` sem mexer no banco.
    /// `quemPagou`: `.manter` (padrão) não mexe na marca nem no
    /// `pagoPorMexido` — o `PUT` vai sem a chave e o servidor mantém a marca
    /// posta em outro aparelho. `.definir` (inclusive `nil`, "não informado")
    /// liga o `pagoPorMexido` e o `PUT` leva a chave.
    func editGasto(
        gastoId: UUID, novoDia: DiaSoftex, titulo: String, value: Decimal, categoria: Categoria,
        moeda: MoedaDoGasto = .manter, divisao: MudancaNaDivisao = .manter,
        quemPagou: MudancaNoQuemPagou = .manter
    ) async throws {
        try garantirGravavel()
        guard let modelContext else {
            throw Self.erroDeGravacaoLocal()
        }
        guard let dias = self.atualCiclo.dias else {
            throw APIError.serverError(message: "Ciclo atual não possui dias", requestId: "-", statusCode: 404)
        }
        guard let oldDiaIndex = dias.firstIndex(where: { $0.gastos.contains(where: { $0.id == gastoId }) }) else {
            throw GastoApagado()
        }
        guard let oldGastoIndex = dias[oldDiaIndex].gastos.firstIndex(where: { $0.id == gastoId }) else {
            throw GastoApagado()
        }
        let gastoLocal = dias[oldDiaIndex].gastos[oldGastoIndex]
        guard gastoLocal.deletadoEm == nil else { throw GastoApagado() }
        guard let newDiaIndex = dias.firstIndex(where: { $0.id == novoDia.id }) else {
            throw DiaApagado()
        }
        guard dias[newDiaIndex].deletadoEm == nil,
              novoDia.deletadoEm == nil,
              self.atualCiclo.deletadoEm == nil,
              novoDia.ciclo?.deletadoEm == nil,
              dias[newDiaIndex].ciclo?.deletadoEm == nil else { throw DiaApagado() }

        if case .definir(let nova) = divisao, !nova.fecha(com: value) {
            throw ErroDivisaoNaoFecha()
        }

        let gastoAntigoValor = gastoLocal.valor
        let diferenca = value - gastoAntigoValor

        // Estado de antes, para desfazer se o save falhar: o gasto (os
        // `aplicar` e o `recomecar` mexem em vários campos), o total da
        // viagem e o saldo dos dois dias. Sem `await` daqui até o save: a
        // viagem e os dias são os mesmos que o desfazer corrige.
        let ciclo = self.atualCiclo
        let diaAntigo = dias[oldDiaIndex]
        let diaNovo = dias[newDiaIndex]
        let gastoAntes = EstadoDoGastoAntes(de: gastoLocal)
        let gastoTotalAntes = ciclo.gasto_total
        let saldoDiaAntigoAntes = diaAntigo.saldo
        let saldoDiaNovoAntes = diaNovo.saldo

        // Editar um gasto pode passar da diária: o saldo do dia fica negativo
        // e a interface mostra quanto passou.

        // Gasto parado (P4): o conteúdo mudou, vale tentar do zero. Fora
        // desse caso a edição não mexe em `tentativas` nem no prazo (caso 10
        // do §7: o `sync(forcar: true)` é que o tenta na hora).
        if gastoLocal.parouDeEnviar { PoliticaDeReenvio.recomecar(gastoLocal) }
        gastoLocal.titulo = LimiteTexto.titulo(titulo)
        gastoLocal.valor = value
        gastoLocal.categoria = categoria
        moeda.aplicar(em: gastoLocal)
        divisao.aplicar(em: gastoLocal)
        quemPagou.aplicar(em: gastoLocal)
        gastoLocal.syncStatus = .pending
        gastoLocal.syncError = nil

        ciclo.gasto_total += diferenca

        if diaAntigo === diaNovo {
            diaAntigo.saldo -= diferenca
        } else {
            diaAntigo.saldo += gastoAntigoValor
            diaNovo.saldo -= value
            // Apenas alteramos o relacionamento; não manipulamos o array
            // `gastos` manualmente, para evitar duplicatas no SwiftData.
            gastoLocal.dia = diaNovo
        }

        if self.index < self.allCiclos.count {
            self.allCiclos[self.index] = ciclo
        }

        do {
            try salvarContexto(modelContext)
        } catch {
            // A tela diz "não foi possível salvar": a lista, o total e os
            // saldos voltam ao de antes, e a edição não grava no próximo save
            // de outra coisa. Só esta operação, nunca `rollback`.
            gastoAntes.restaurar(em: gastoLocal)
            ciclo.gasto_total = gastoTotalAntes
            diaAntigo.saldo = saldoDiaAntigoAntes
            diaNovo.saldo = saldoDiaNovoAntes
            throw error
        }
        // O gasto pode ter mudado de dia: o lembrete de um volta e o do outro sai.
        atualizarDepoisDeGravar()

        Task {
            await pedirEnvio()
        }
    }

    /// Porta da assinatura (§3.5): produção é o `.shared`; os testes injetam
    /// um `AssinaturaViewModel` com loja e API falsas.
    var assinatura: AssinaturaViewModel = .shared

    /// Chamada de exportação, injetável para os testes (produção:
    /// `NetworkManager.shared`).
    var exportarRemoto: (_ cicloId: Int, _ formato: ExportFormato,
                        _ comprovantes: ExportComprovantes) async throws -> Data = {
        try await NetworkManager.shared.exportarCiclo(cicloId: $0, formato: $1, comprovantes: $2)
    }

    /// Sync forçado antes de exportar o relatório, injetável para os
    /// testes (produção: `SyncManager.shared`).
    var sincronizarAntesDeExportar: @MainActor () async -> Void = {
        await SyncManager.shared.sync(forcar: true)
    }

    /// Teto da espera do `sincronizarAntesDeExportar` (20 s em produção;
    /// injetável para os testes não esperarem).
    var tetoSyncExportacao: Duration = .seconds(20)

    /// Nome do arquivo temporário do relatório. O título pode ter "/" (vira
    /// subpasta e o `write` falha depois do download) e pode ser comprido
    /// demais para um nome de arquivo: só letra, número, "-" e "_" ficam,
    /// o resto vira "-"; repetições e pontas são aparadas e o nome é cortado
    /// em 60 caracteres (74 no máximo com `relatorio_` e a extensão), usando
    /// "viagem" quando nada sobra.
    nonisolated static func nomeArquivoExportacao(titulo: String, formato: ExportFormato) -> String {
        var nome = ""
        var ultimoFoiTraco = false
        for caractere in titulo {
            let valido = caractere.isLetter || caractere.isNumber
                || caractere == "-" || caractere == "_"
            let saida: Character = valido ? caractere : "-"
            if saida == "-" && ultimoFoiTraco { continue }
            ultimoFoiTraco = saida == "-"
            nome.append(saida)
        }
        let cortado = String(
            nome.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(60))
        return "\(prefixoArquivoExportacao)\(cortado.isEmpty ? "viagem" : cortado).\(formato.extensao)"
    }

    /// Começo do nome de todo relatório exportado na pasta temporária. A
    /// exclusão de conta apaga por ele (`ApagarDadosLocais.apagar`, etapa `relatoriosExportados`).
    nonisolated static let prefixoArquivoExportacao = "relatorio_"

    /// `.bloqueado` quando a assinatura barra a exportação (§3.5): a tela
    /// de planos abre no lugar e nenhum alerta de erro aparece.
    ///
    /// A viagem vem por parâmetro (nunca do `atualCiclo`): a releitura depois
    /// de um envio pode trocar a viagem aberta no meio da espera.
    ///
    /// O relatório é montado pelo servidor, que não conhece alteração ainda
    /// não enviada (gasto feito sem internet, edição ou exclusão que não
    /// subiu). Com alteração na viagem e `aceitarPendencias == false`, um
    /// sync forçado roda antes, esperado no máximo `tetoSyncExportacao` e
    /// nunca cancelado; sobrando dias/gastos não enviados, devolve
    /// `.pendencias(n)` sem chamar o `exportarRemoto` — a tela pergunta se
    /// gera assim mesmo (refazendo a chamada com `aceitarPendencias: true`,
    /// que exporta direto, sem sync nem checagem).
    func exportarCiclo(
        ciclo: CicloSoftex,
        formato: ExportFormato,
        comprovantes: ExportComprovantes = .imagem,
        aceitarPendencias: Bool = false
    ) async throws -> ResultadoExportacao {
        guard assinatura.exigirAcesso() else { return .bloqueado }

        if !aceitarPendencias
            && (ciclo.backendId == nil || ciclo.temAlteracaoNaViagem) {
            await EsperaComTeto.esperar(teto: tetoSyncExportacao) {
                await self.sincronizarAntesDeExportar()
            }
        }

        guard let cicloId = ciclo.backendId else {
            throw APIError.serverError(message: FrasesDeErroLocal.exportarSemEnvio, requestId: "-", statusCode: 400)
        }

        if !aceitarPendencias {
            let pendentes = ciclo.alteracoesNaoEnviadas
            if pendentes > 0 { return .pendencias(pendentes) }
        }

        let data: Data
        do {
            data = try await exportarRemoto(cicloId, formato, comprovantes)
        } catch {
            // 403 `subscription_required` direto: planos, não "Erro no servidor".
            if assinatura.tratarErroDeAcesso(error) { return .bloqueado }
            throw error
        }

        let nome = Self.nomeArquivoExportacao(titulo: ciclo.titulo, formato: formato)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(nome)
        try data.write(to: url, options: .atomic)
        return .arquivo(url)
    }
}

/// Banco só em memória (`BancoLocal.motivoSoEmMemoria`: sem espaço no
/// iPhone ou erro passageiro na abertura) e sem internet: gravar agora
/// mostraria o item como salvo e ele sumiria ao fechar o app, sem nunca
/// subir. O `CiclosViewModel` lança isto antes de mexer no `modelContext`
/// (`garantirGravavel`); a tela mostra o `localizedDescription` e o
/// formulário continua aberto. O nome ficou do primeiro caso, sem espaço.
nonisolated struct ErroSemEspaco: LocalizedError, Equatable, Sendable {
    var motivo: BancoLocal.MotivoSoEmMemoria = .semEspaco

    var errorDescription: String? {
        switch motivo {
        case .semEspaco:
            return "Sem espaço no iPhone e sem internet: o gasto se perderia ao fechar o app. Libere espaço ou conecte à internet."
        case .erroPassageiro:
            return BancoLocal.avisoErroPassageiro
        }
    }
}

nonisolated struct ViagemApagada: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        "Esta viagem foi apagada. A edição não foi salva."
    }
}

/// Saída do `exportarCiclo`.
nonisolated enum ResultadoExportacao: Equatable, Sendable {
    /// Relatório baixado e gravado no temporário — a tela compartilha.
    case arquivo(URL)
    /// A assinatura barrou: a tela de planos já abriu, nada mais a fazer.
    case bloqueado
    /// N dias/gastos ainda não enviados ficariam fora do relatório — a
    /// tela pergunta antes de gerar (`aceitarPendencias: true`).
    case pendencias(Int)
}

/// Os campos de um gasto que a edição, a nota e o "Tentar de novo" mexem
/// (inclusive os `aplicar` de `MoedaDoGasto`, `MudancaNaDivisao` e
/// `MudancaNoQuemPagou`, e o `PoliticaDeReenvio.recomecar`), guardados
/// antes da mudança para desfazer só esta operação quando o save falha.
/// Nunca vai para log (tem título, valor e nota).
private struct EstadoDoGastoAntes {
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
    let moedaOriginal: String?
    let valorOriginal: Decimal?
    let cotacao: Decimal?
    let divisaoJSON: String?
    let pagoPor: String?
    let pagoPorMexido: Bool
    let comprovanteDataCriptografado: Data?
    let comprovanteMime: String
    let comprovanteParaRemover: Bool
    let syncStatusRaw: String
    let syncError: String?
    let tentativas: Int
    let proximaTentativaEm: Date?
    let dia: DiaSoftex?

    init(de gasto: GastosDia) {
        titulo = gasto.titulo
        valor = gasto.valor
        categoria = gasto.categoria
        moedaOriginal = gasto.moedaOriginal
        valorOriginal = gasto.valorOriginal
        cotacao = gasto.cotacao
        divisaoJSON = gasto.divisaoJSON
        pagoPor = gasto.pagoPor
        pagoPorMexido = gasto.pagoPorMexido
        comprovanteDataCriptografado = gasto.comprovanteDataCriptografado
        comprovanteMime = gasto.comprovanteMime
        comprovanteParaRemover = gasto.comprovanteParaRemover
        syncStatusRaw = gasto.syncStatusRaw
        syncError = gasto.syncError
        tentativas = gasto.tentativas
        proximaTentativaEm = gasto.proximaTentativaEm
        dia = gasto.dia
    }

    /// Volta só o que mudou (escrever o mesmo valor também conta como
    /// alteração para o SwiftData).
    func restaurar(em gasto: GastosDia) {
        if gasto.titulo != titulo { gasto.titulo = titulo }
        if gasto.valor != valor { gasto.valor = valor }
        if gasto.categoria != categoria { gasto.categoria = categoria }
        if gasto.moedaOriginal != moedaOriginal { gasto.moedaOriginal = moedaOriginal }
        if gasto.valorOriginal != valorOriginal { gasto.valorOriginal = valorOriginal }
        if gasto.cotacao != cotacao { gasto.cotacao = cotacao }
        if gasto.divisaoJSON != divisaoJSON { gasto.divisaoJSON = divisaoJSON }
        if gasto.pagoPor != pagoPor { gasto.pagoPor = pagoPor }
        if gasto.pagoPorMexido != pagoPorMexido { gasto.pagoPorMexido = pagoPorMexido }
        if gasto.comprovanteDataCriptografado != comprovanteDataCriptografado {
            gasto.comprovanteDataCriptografado = comprovanteDataCriptografado
        }
        if gasto.comprovanteMime != comprovanteMime { gasto.comprovanteMime = comprovanteMime }
        if gasto.comprovanteParaRemover != comprovanteParaRemover {
            gasto.comprovanteParaRemover = comprovanteParaRemover
        }
        if gasto.syncStatusRaw != syncStatusRaw { gasto.syncStatusRaw = syncStatusRaw }
        if gasto.syncError != syncError { gasto.syncError = syncError }
        if gasto.tentativas != tentativas { gasto.tentativas = tentativas }
        if gasto.proximaTentativaEm != proximaTentativaEm { gasto.proximaTentativaEm = proximaTentativaEm }
        // Só a relação; a inversa (`dia.gastos`) o SwiftData acerta sozinho.
        if gasto.dia !== dia { gasto.dia = dia }
    }
}

/// Os campos da viagem que o `editCiclo` mexe, guardados antes da mudança
/// para desfazer só esta edição quando o save falha. Nunca vai para log
/// (tem título e valores).
private struct EstadoDaViagemAntes {
    let titulo: String
    let valorTotal: Decimal
    let diaria: Decimal
    let periodo: String
    let moeda: String
    let participantesJSON: String?
    let syncStatusRaw: String
    let syncError: String?
    let gastoTotal: Decimal

    init(de ciclo: CicloSoftex) {
        titulo = ciclo.titulo
        valorTotal = ciclo.valor_total
        diaria = ciclo.diaria
        periodo = ciclo.periodo
        moeda = ciclo.moeda
        participantesJSON = ciclo.participantesJSON
        syncStatusRaw = ciclo.syncStatusRaw
        syncError = ciclo.syncError
        gastoTotal = ciclo.gasto_total
    }

    /// Volta só o que mudou (escrever o mesmo valor também conta como
    /// alteração para o SwiftData).
    func restaurar(em ciclo: CicloSoftex) {
        if ciclo.titulo != titulo { ciclo.titulo = titulo }
        if ciclo.valor_total != valorTotal { ciclo.valor_total = valorTotal }
        if ciclo.diaria != diaria { ciclo.diaria = diaria }
        if ciclo.periodo != periodo { ciclo.periodo = periodo }
        if ciclo.moeda != moeda { ciclo.moeda = moeda }
        if ciclo.participantesJSON != participantesJSON { ciclo.participantesJSON = participantesJSON }
        if ciclo.syncStatusRaw != syncStatusRaw { ciclo.syncStatusRaw = syncStatusRaw }
        if ciclo.syncError != syncError { ciclo.syncError = syncError }
        if ciclo.gasto_total != gastoTotal { ciclo.gasto_total = gastoTotal }
    }
}
