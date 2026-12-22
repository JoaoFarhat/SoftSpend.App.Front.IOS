//
//  ObservadorViagens.swift
//  SoftexVamo
//
//  Observação incremental das viagens para as telas.
//

import Foundation
import SwiftData
import os

/// Um gasto como valor imutável, com o que o cartão do início e a linha de
/// gasto precisam. Não é o `@Model`: depois de montado no background ele pode
/// cruzar para a tela com segurança.
nonisolated struct GastoObservado: Identifiable, Equatable, Sendable {
    let id: UUID
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
    let criadoEm: Date
    /// Há arquivo/url anexado (o que a linha sempre mostrou).
    let comprovantePresente: Bool
    /// O anexo vale mesmo com remoção pendente descontada (o que a pendência conta).
    let comprovanteValido: Bool
    let estadoEnvio: EstadoEnvio
    /// "€ 12,50 a 6,21" do gasto em outra moeda; `nil` em reais.
    let textoConversao: String?
    /// A divisão lida do gasto; `nil` sem divisão ou numa forma que esta versão não entende.
    let divisao: DivisaoDoGasto?

    init(id: UUID, titulo: String, valor: Decimal, categoria: Categoria, criadoEm: Date,
         comprovantePresente: Bool, comprovanteValido: Bool, estadoEnvio: EstadoEnvio,
         textoConversao: String? = nil, divisao: DivisaoDoGasto? = nil) {
        self.id = id
        self.titulo = titulo
        self.valor = valor
        self.categoria = categoria
        self.criadoEm = criadoEm
        self.comprovantePresente = comprovantePresente
        self.comprovanteValido = comprovanteValido
        self.estadoEnvio = estadoEnvio
        self.textoConversao = textoConversao
        self.divisao = divisao
    }

    init(gasto: GastosDia) {
        self.init(
            id: gasto.id,
            titulo: gasto.titulo,
            valor: gasto.valor,
            categoria: gasto.categoria,
            criadoEm: gasto.criadoEm,
            comprovantePresente: gasto.comprovanteUrl != nil || gasto.comprovanteDataCriptografado != nil,
            comprovanteValido: temComprovanteValido(gasto),
            estadoEnvio: EstadoEnvio.de(gasto),
            textoConversao: MoedaNaTela.textoConversao(gasto),
            divisao: gasto.divisao
        )
    }
}

/// Um dia vivo da viagem, com os gastos vivos em ordem estável.
nonisolated struct DiaObservado: Identifiable, Equatable, Sendable {
    let id: UUID
    /// A data de calendário do dia (`docs/fuso-horario.md`).
    let data: DiaCivil
    let saldo: Decimal
    let gastos: [GastoObservado]

    init(dia: DiaSoftex) {
        id = dia.id
        data = dia.diaCivil
        saldo = dia.saldo
        gastos = dia.gastos
            .filter { $0.deletadoEm == nil }
            .sorted {
                if $0.criadoEm != $1.criadoEm { return $0.criadoEm < $1.criadoEm }
                return $0.id.uuidString < $1.id.uuidString
            }
            .map { GastoObservado(gasto: $0) }
    }
}

/// Uma viagem já resumida para a lista de Viagens e para a escolha da viagem
/// do início. É um valor imutável: a leitura pesada dos relacionamentos fica
/// no `MapeadorViagens` (background), e a tela não passa a observar cada gasto.
nonisolated struct ViagemObservada: Identifiable, Equatable, Sendable {
    let id: UUID
    let titulo: String
    let valorTotal: Decimal
    /// O `gasto_total` gravado na viagem (usado nas linhas, como antes).
    let gastoTotalGravado: Decimal
    /// A soma dos gastos vivos (o mesmo critério do `ResumoViagem`, usado no cartão "Agora").
    let gastoTotal: Decimal
    let diaria: Decimal
    /// Dias vivos com gastos vivos, já em ordem estável. É a parte que o
    /// início usa; a lista de Viagens não abre esse detalhe.
    let dias: [DiaObservado]
    /// Participantes lidos do grupo da viagem; `nil` sem grupo ou numa forma ilegível.
    let participantes: [Participante]?
    /// Viagem compartilhada: dono + convidados ("Compartilhada · N pessoas"
    /// no cartão). `nil` na viagem só do dono ou com `membros` não carregado.
    let pessoas: Int?
    let criadoEm: Date
    /// Primeira e última data da viagem, já resolvidas pelos dias ou pelo `periodo`.
    let inicio: DiaCivil?
    let fim: DiaCivil?

    init(id: UUID, titulo: String, valorTotal: Decimal, gastoTotalGravado: Decimal,
         gastoTotal: Decimal, criadoEm: Date, inicio: DiaCivil?, fim: DiaCivil?,
         diaria: Decimal = 0, dias: [DiaObservado] = [], participantes: [Participante]? = nil,
         pessoas: Int? = nil) {
        self.id = id
        self.titulo = titulo
        self.valorTotal = valorTotal
        self.gastoTotalGravado = gastoTotalGravado
        self.gastoTotal = gastoTotal
        self.diaria = diaria
        self.dias = dias
        self.participantes = participantes
        self.pessoas = pessoas
        self.criadoEm = criadoEm
        self.inicio = inicio
        self.fim = fim
    }

    /// Monta o resumo a partir do modelo. Quem chama precisa estar no mesmo
    /// contexto/ator do objeto (na tela é só o fallback anterior à primeira
    /// leitura do observador; no observador é um contexto próprio de background).
    /// O `calendario` (fuso de quem chama, sem padrão) só lê o `criadoEm`
    /// para escolher o ano do `periodo` de viagem sem dias (`intervaloViagem`).
    init(ciclo: CicloSoftex, calendario: Calendar) {
        let intervalo = intervaloViagem(ciclo, calendario: calendario)
        let diasObservados = (ciclo.dias ?? [])
            .filter { $0.deletadoEm == nil }
            .sorted {
                if $0.diaCivil != $1.diaCivil { return $0.diaCivil < $1.diaCivil }
                return $0.id.uuidString < $1.id.uuidString
            }
            .map(DiaObservado.init)
        let gastoSomado = diasObservados
            .flatMap(\.gastos)
            .reduce(Decimal(0)) { $0 + $1.valor }
        self.init(
            id: ciclo.id,
            titulo: ciclo.titulo,
            valorTotal: ciclo.valor_total,
            gastoTotalGravado: ciclo.gasto_total,
            gastoTotal: gastoSomado,
            criadoEm: ciclo.criadoEm,
            inicio: intervalo?.ini,
            fim: intervalo?.fim,
            diaria: ciclo.diaria,
            dias: diasObservados,
            participantes: ciclo.participantes,
            pessoas: MembrosNaTela.pessoas(ciclo.membros)
        )
    }
}

/// Publicação do observador. A `geracao` descarta uma resposta mais antiga que
/// chegue depois de uma mais nova (o ator publica de dentro de `await`s).
nonisolated struct AtualizacaoViagens: Equatable, Sendable {
    let geracao: UInt64
    let viagens: [ViagemObservada]
}

typealias UsuarioAtualViagens = @Sendable () async -> String?
typealias PublicarViagens = @Sendable (AtualizacaoViagens) async -> Void

/// Como `cicloDoInicio`, mas sobre os resumos leves: não toca nos dias nem nos
/// gastos dos modelos para escolher a viagem.
nonisolated func viagemDoInicio(_ viagens: [ViagemObservada], hoje: Date,
                                calendario: Calendar) -> ViagemObservada? {
    let h = DiaCivil(instante: hoje, fuso: calendario.timeZone)
    let comIntervalo = viagens.compactMap { viagem -> (ViagemObservada, DiaCivil, DiaCivil)? in
        guard let ini = viagem.inicio, let fim = viagem.fim else { return nil }
        return (viagem, ini, fim)
    }

    if let atual = comIntervalo.filter({ $0.1 <= h && h <= $0.2 })
        .min(by: { comecouAntesObservada($0.0, $0.1, que: $1.0, $1.1) }) {
        return atual.0
    }
    if let proxima = comIntervalo.filter({ $0.1 > h }).min(by: { $0.1 < $1.1 }) {
        return proxima.0
    }
    return comIntervalo.max(by: { $0.2 < $1.2 })?.0
}

/// Ordem da sobreposição: primeiro dia mais antigo; no empate, a criada antes.
private nonisolated func comecouAntesObservada(_ a: ViagemObservada, _ iniA: DiaCivil,
                                               que b: ViagemObservada, _ iniB: DiaCivil) -> Bool {
    iniA != iniB ? iniA < iniB : a.criadoEm < b.criadoEm
}

/// Os identificadores de um `ModelContext.didSave`, já separados por operação.
/// O conjunto é `Sendable` e pode cruzar para o ator; a notificação não sai do MainActor.
nonisolated struct MudancasPersistentes: Sendable {
    var inseridos: Set<PersistentIdentifier> = []
    var atualizados: Set<PersistentIdentifier> = []
    var apagados: Set<PersistentIdentifier> = []
    var invalidouTudo = false

    var vazia: Bool {
        inseridos.isEmpty && atualizados.isEmpty && apagados.isEmpty && !invalidouTudo
    }

    mutating func formUnion(_ outra: MudancasPersistentes) {
        inseridos.formUnion(outra.inseridos)
        atualizados.formUnion(outra.atualizados)
        apagados.formUnion(outra.apagados)
        invalidouTudo = invalidouTudo || outra.invalidouTudo
    }

    init() {}

    @available(iOS 18.0, *)
    init?(notificacao: Notification) {
        guard let userInfo = notificacao.userInfo else { return nil }
        inseridos = Self.ids(userInfo[ModelContext.NotificationKey.insertedIdentifiers.rawValue])
        atualizados = Self.ids(userInfo[ModelContext.NotificationKey.updatedIdentifiers.rawValue])
        apagados = Self.ids(userInfo[ModelContext.NotificationKey.deletedIdentifiers.rawValue])
        invalidouTudo = !Self.ids(userInfo[ModelContext.NotificationKey.invalidatedAllIdentifiers.rawValue]).isEmpty
        if vazia { return nil }
    }

    private static func ids(_ valor: Any?) -> Set<PersistentIdentifier> {
        if let lista = valor as? [PersistentIdentifier] { return Set(lista) }
        if let conjunto = valor as? Set<PersistentIdentifier> { return conjunto }
        return []
    }
}

/// Ouvinte do `ModelContext.didSave` no MainActor. Ele só extrai os
/// identificadores da notificação; o banco é relido e as viagens são montadas
/// pelo `MapeadorViagens` em background.
@MainActor
final class ObservadorViagens {
    typealias UsuarioAtual = UsuarioAtualViagens
    typealias Publicar = PublicarViagens

    /// O usuário logado no `AuthService`, lido no MainActor.
    static let usuarioLogado: UsuarioAtual = {
        await MainActor.run { AuthService.shared.currentUser?.id }
    }

    private let mapeador: MapeadorViagens
    private let usuarioAtual: UsuarioAtual
    private let modelContainer: ModelContainer
    private var observacao: NSObjectProtocol?

    init(modelContainer: ModelContainer,
         usuarioAtual: @escaping UsuarioAtual = ObservadorViagens.usuarioLogado,
         publicar: @escaping Publicar,
         aoMapearViagem: @escaping @Sendable (UUID) -> Void = { _ in },
         atrasoDeCoalescencia: Duration = .milliseconds(15),
         calendario: Calendar? = nil) {
        self.usuarioAtual = usuarioAtual
        self.modelContainer = modelContainer
        mapeador = MapeadorViagens(
            modelContainer: modelContainer,
            publicar: publicar,
            aoMapearViagem: aoMapearViagem,
            atrasoDeCoalescencia: atrasoDeCoalescencia,
            calendario: calendario
        )
    }

    deinit {
        if let observacao {
            NotificationCenter.default.removeObserver(observacao)
        }
    }

    /// Começa a ouvir o banco e dispara a leitura inicial em background.
    func comecar() {
        guard observacao == nil else { return }
        // `ModelContext.didSave` só existe no iOS 18 (no 17 o observador nem é
        // criado: `configurarObservadorViagens`).
        if #available(iOS 18.0, *) {
            observacao = NotificationCenter.default.addObserver(
                forName: ModelContext.didSave,
                object: nil,
                queue: .main
            ) { [weak self] notificacao in
                // A fila é a `.main`; sem o `assumeIsolated` o compilador não
                // enxerga esse isolamento dentro do closure do NotificationCenter.
                MainActor.assumeIsolated {
                    self?.registrar(notificacao)
                }
            }
        }
        Task {
            let userId = await usuarioId()
            await mapeador.remapearTudo(userId: userId)
        }
    }

    func parar() {
        if let observacao {
            NotificationCenter.default.removeObserver(observacao)
            self.observacao = nil
        }
    }

    /// Pede uma leitura completa sem esperar (troca de usuário/reset).
    func remapearTudo() {
        Task {
            let userId = await usuarioId()
            await mapeador.remapearTudo(userId: userId)
        }
    }

    /// Versão aguardável, usada pelos testes.
    @discardableResult
    func remapearTudoAgora() async -> [ViagemObservada] {
        let userId = await usuarioId()
        return await mapeador.remapearTudo(userId: userId)
    }

    @available(iOS 18.0, *)
    private func registrar(_ notificacao: Notification) {
        // O ouvinte é global (`object: nil`); containers de teste que rodam
        // em paralelo não podem entrar neste mapeador.
        guard let contexto = notificacao.object as? ModelContext,
              contexto.container === modelContainer,
              let mudancas = MudancasPersistentes(notificacao: notificacao) else { return }
        Task {
            let userId = await usuarioId()
            await mapeador.registrar(mudancas, userId: userId)
        }
    }

    /// Resolve o usuário fora do ator. Assim o `MapeadorViagens` não suspende
    /// antes de ler o banco: cada leitura inteira entra no ator na ordem em que
    /// chega e a geração da publicação acompanha essa ordem.
    private func usuarioId() async -> String? {
        guard let id = await usuarioAtual(), !id.isEmpty else { return nil }
        return id
    }
}

/// Mapeador em background. Cada leitura usa um `ModelContext` novo: um
/// contexto reutilizado poderia não enxergar o que outro contexto salvou
/// durante um `await` (a mesma regra do `SyncActor`).
actor MapeadorViagens {
    typealias Publicar = PublicarViagens

    private struct AssociacoesViagem {
        var ciclo: PersistentIdentifier?
        var dias: Set<PersistentIdentifier> = []
        var gastos: Set<PersistentIdentifier> = []
    }

    private struct Montagem {
        let id: UUID
        let item: ViagemObservada?
        let ciclo: PersistentIdentifier
        let dias: Set<PersistentIdentifier>
        let gastos: Set<PersistentIdentifier>
    }

    private let modelContainer: ModelContainer
    private let publicar: Publicar
    private let aoMapearViagem: @Sendable (UUID) -> Void
    private let atrasoDeCoalescencia: Duration
    private let calendario: Calendar?
    private let logger = Logger(subsystem: "br.com.softspend", category: "MapeadorViagens")

    private var cache: [UUID: ViagemObservada] = [:]
    private var ordem: [UUID] = []
    private var associacoes: [UUID: AssociacoesViagem] = [:]
    private var viagemPorCiclo: [PersistentIdentifier: UUID] = [:]
    private var viagemPorDia: [PersistentIdentifier: UUID] = [:]
    private var viagemPorGasto: [PersistentIdentifier: UUID] = [:]

    private var ultimaSaida: [ViagemObservada] = []
    private var geracaoPublicacao: UInt64 = 0
    private var leituraInicialConcluida = false

    private var pendentes = MudancasPersistentes()
    private var drenagemAgendada = false
    /// Usuário resolvido no MainActor pelo observador no momento de cada save.
    private var usuarioDaObservacao: String?

    init(modelContainer: ModelContainer,
         publicar: @escaping Publicar,
         aoMapearViagem: @escaping @Sendable (UUID) -> Void,
         atrasoDeCoalescencia: Duration,
         calendario: Calendar?) {
        self.modelContainer = modelContainer
        self.publicar = publicar
        self.aoMapearViagem = aoMapearViagem
        self.atrasoDeCoalescencia = atrasoDeCoalescencia
        self.calendario = calendario
    }

    /// Lê todas as viagens vivas do usuário uma vez. As mudanças chegadas
    /// durante essa leitura ficam na fila e são processadas ao fim dela.
    @discardableResult
    func remapearTudo(userId: String?) async -> [ViagemObservada] {
        leituraInicialConcluida = false
        usuarioDaObservacao = userId
        guard let userId else {
            limparTudo()
            leituraInicialConcluida = true
            await publicarSaida([], forcar: true)
            return []
        }

        let contexto = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.deletadoEm == nil && $0.userId == userId },
            sortBy: [SortDescriptor(\.criadoEm, order: .reverse)]
        )
        descriptor.relationshipKeyPathsForPrefetching = [\.dias]

        do {
            let ciclos = try contexto.fetch(descriptor)
            limparTudo()
            for ciclo in ciclos {
                guardar(montar(ciclo, userId: userId))
            }
            leituraInicialConcluida = true
            let saida = saidaAtual()
            await publicarSaida(saida, forcar: true)
            if !pendentes.vazia { agendarDrenagem() }
            return saida
        } catch {
            logger.error("MapeadorViagens: falha na leitura completa: \(error.localizedDescription, privacy: .public)")
            // Não deixa o observador parado para sempre: o próximo save ainda
            // tenta o caminho incremental, e o reset/usuário novo pede outra leitura.
            leituraInicialConcluida = true
            return ultimaSaida
        }
    }

    /// Junta mudanças de um ou mais saves e processa uma vez. Vários gastos na
    /// mesma viagem (ou o gasto + o total da viagem no mesmo save) viram uma
    /// releitura só daquela viagem.
    func registrar(_ mudancas: MudancasPersistentes, userId: String?) {
        guard !mudancas.vazia else { return }
        usuarioDaObservacao = userId
        pendentes.formUnion(mudancas)
        agendarDrenagem()
    }

    private func agendarDrenagem() {
        guard !drenagemAgendada else { return }
        drenagemAgendada = true
        Task { await drenarMudancas() }
    }

    private func drenarMudancas() async {
        try? await Task.sleep(for: atrasoDeCoalescencia)
        // Antes da primeira leitura completa não há o índice filho → viagem.
        // As mudanças ficam na fila: a leitura completa as recolhe no fim.
        guard leituraInicialConcluida else {
            drenagemAgendada = false
            return
        }
        while true {
            let mudancas = pendentes
            if mudancas.vazia {
                drenagemAgendada = false
                return
            }
            pendentes = MudancasPersistentes()
            await processar(mudancas, userId: usuarioDaObservacao)
        }
    }

    private func processar(_ mudancas: MudancasPersistentes, userId: String?) async {
        if mudancas.invalidouTudo {
            await remapearTudo(userId: userId)
            return
        }
        guard let userId else {
            limparTudo()
            await publicarSaida([], forcar: false)
            return
        }

        let contexto = ModelContext(modelContainer)
        var afetadas: Set<UUID> = []
        var removidas: Set<UUID> = []

        let ciclosVivos = Self.ids(mudancas.inseridos.union(mudancas.atualizados), daEntidade: "CicloSoftex")
        let ciclosApagados = Self.ids(mudancas.apagados, daEntidade: "CicloSoftex")
        let diasVivos = Self.ids(mudancas.inseridos.union(mudancas.atualizados), daEntidade: "DiaSoftex")
        let diasApagados = Self.ids(mudancas.apagados, daEntidade: "DiaSoftex")
        let gastosVivos = Self.ids(mudancas.inseridos.union(mudancas.atualizados), daEntidade: "GastosDia")
        let gastosApagados = Self.ids(mudancas.apagados, daEntidade: "GastosDia")

        for pid in ciclosVivos {
            if let id = viagemPorCiclo[pid] {
                afetadas.insert(id)
            } else if let ciclo = contexto.model(for: pid) as? CicloSoftex,
                      ciclo.userId == userId {
                afetadas.insert(ciclo.id)
            }
        }
        for pid in ciclosApagados {
            if let id = viagemPorCiclo[pid] { removidas.insert(id) }
        }

        for pid in diasVivos {
            if let id = viagemPorDia[pid] {
                afetadas.insert(id)
            } else if let dia = contexto.model(for: pid) as? DiaSoftex,
                      let ciclo = dia.ciclo,
                      ciclo.userId == userId {
                afetadas.insert(ciclo.id)
            }
        }
        for pid in gastosVivos {
            if let id = viagemPorGasto[pid] {
                afetadas.insert(id)
            } else if let gasto = contexto.model(for: pid) as? GastosDia,
                      let ciclo = gasto.dia?.ciclo,
                      ciclo.userId == userId {
                afetadas.insert(ciclo.id)
            }
        }
        for pid in diasApagados {
            if let id = viagemPorDia[pid] { afetadas.insert(id) }
        }
        for pid in gastosApagados {
            if let id = viagemPorGasto[pid] { afetadas.insert(id) }
        }

        for id in removidas {
            removerViagem(id)
        }

        var processou = !removidas.isEmpty
        for id in afetadas.subtracting(removidas) {
            processou = recarregarViagem(id, no: contexto, userId: userId) || processou
        }
        guard processou else { return }
        await publicarSaida(saidaAtual(), forcar: false)
    }

    /// Relê só uma viagem no banco e substitui o resumo dela no cache.
    private func recarregarViagem(_ id: UUID, no contexto: ModelContext, userId: String) -> Bool {
        let descriptor = FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.id == id && $0.userId == userId }
        )
        do {
            guard let ciclo = try contexto.fetch(descriptor).first else {
                removerViagem(id)
                return true
            }
            guardar(montar(ciclo, userId: userId))
            return true
        } catch {
            logger.error("MapeadorViagens: falha ao reler viagem: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Monta o valor imutável da viagem e o índice filho → viagem. Os gastos
    /// apagados também entram no índice: o hard delete deles ainda precisa achar
    /// a viagem para a próxima releitura.
    private func montar(_ ciclo: CicloSoftex, userId: String) -> Montagem {
        let dias = ciclo.dias ?? []
        let item: ViagemObservada?
        if ciclo.userId == userId && ciclo.deletadoEm == nil {
            aoMapearViagem(ciclo.id)
            // Sem calendário injetado (o app), o do aparelho lido agora — nunca guardado.
            item = ViagemObservada(ciclo: ciclo, calendario: calendario ?? DiaDoCalendario.calendarioDoAparelho())
        } else {
            item = nil
        }
        return Montagem(
            id: ciclo.id,
            item: item,
            ciclo: ciclo.persistentModelID,
            dias: Set(dias.map(\.persistentModelID)),
            gastos: Set(dias.flatMap { $0.gastos.map(\.persistentModelID) })
        )
    }

    private func guardar(_ montagem: Montagem) {
        limparAssociacoes(de: montagem.id)

        var novas = AssociacoesViagem()
        novas.ciclo = montagem.ciclo
        novas.dias = montagem.dias
        novas.gastos = montagem.gastos
        associacoes[montagem.id] = novas
        viagemPorCiclo[montagem.ciclo] = montagem.id
        for pid in montagem.dias { viagemPorDia[pid] = montagem.id }
        for pid in montagem.gastos { viagemPorGasto[pid] = montagem.id }

        if let item = montagem.item {
            cache[montagem.id] = item
            colocarNaOrdem(item)
        } else {
            cache.removeValue(forKey: montagem.id)
            ordem.removeAll { $0 == montagem.id }
        }
    }

    private func removerViagem(_ id: UUID) {
        cache.removeValue(forKey: id)
        ordem.removeAll { $0 == id }
        limparAssociacoes(de: id)
    }

    private func limparAssociacoes(de id: UUID) {
        guard let antigas = associacoes.removeValue(forKey: id) else { return }
        if let ciclo = antigas.ciclo { viagemPorCiclo.removeValue(forKey: ciclo) }
        for pid in antigas.dias { viagemPorDia.removeValue(forKey: pid) }
        for pid in antigas.gastos { viagemPorGasto.removeValue(forKey: pid) }
    }

    private func limparTudo() {
        cache = [:]
        ordem = []
        associacoes = [:]
        viagemPorCiclo = [:]
        viagemPorDia = [:]
        viagemPorGasto = [:]
    }

    private func colocarNaOrdem(_ item: ViagemObservada) {
        ordem.removeAll { $0 == item.id }
        let posicao = ordem.firstIndex { id in
            guard let outra = cache[id] else { return false }
            return outra.criadoEm < item.criadoEm
        } ?? ordem.endIndex
        ordem.insert(item.id, at: posicao)
    }

    private func saidaAtual() -> [ViagemObservada] {
        var usados: Set<UUID> = []
        var saida: [ViagemObservada] = []
        for id in ordem {
            guard let item = cache[id] else { continue }
            usados.insert(id)
            saida.append(item)
        }
        let faltantes = cache.values
            .filter { !usados.contains($0.id) }
            .sorted {
                if $0.criadoEm != $1.criadoEm { return $0.criadoEm > $1.criadoEm }
                return $0.id.uuidString < $1.id.uuidString
            }
        return saida + faltantes
    }

    private func publicarSaida(_ saida: [ViagemObservada], forcar: Bool) async {
        guard forcar || saida != ultimaSaida else { return }
        ultimaSaida = saida
        geracaoPublicacao &+= 1
        await publicar(AtualizacaoViagens(geracao: geracaoPublicacao, viagens: saida))
    }

    private static func ids(_ ids: Set<PersistentIdentifier>, daEntidade nome: String) -> Set<PersistentIdentifier> {
        ids.filter { $0.entityName == nome }
    }
}
