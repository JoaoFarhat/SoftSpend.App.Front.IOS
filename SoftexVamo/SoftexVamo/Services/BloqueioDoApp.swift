//
//  BloqueioDoApp.swift
//  SoftSpend
//
//  Bloqueio do app com Face ID, Touch ID ou o código do iPhone — o mesmo do
//  Android (`services/BloqueioDoApp.kt`), com a mesma tabela de estados
//  (`docs/bloqueio-do-app.md`; a máquina pura está em `EstadoDoBloqueio.swift`).
//  Nenhuma chave do Keychain muda: o bloqueio é só da tela.
//

import Combine
import Foundation
import LocalAuthentication
import os
import SwiftData
import SwiftUI

/// O resultado de um pedido de desbloqueio ao sistema (`Biometria`).
nonisolated enum ResultadoBiometria: Equatable, Sendable {
    /// Face ID, Touch ID ou código do iPhone conferidos.
    case desbloqueou
    /// A pessoa fechou o pedido (ou o sistema o cancelou): fica como estava.
    case cancelou
    /// O iPhone não tem código: não há o que pedir.
    case semTrava
}

/// Onde mora a escolha "Bloquear o app" (padrão desligado).
protocol GuardaBloqueio: AnyObject {
    func ler() -> Bool
    func gravar(_ ativo: Bool)
}

/// A escolha no `UserDefaults` do App Group (`PainelHoje.chaveBloqueio`):
/// o widget lê a mesma chave. Sem o App Group no perfil, cai no `.standard`.
final class BloqueioSalvo: GuardaBloqueio {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = PainelHojeApp.userDefaults) {
        self.defaults = defaults
    }

    func ler() -> Bool { PainelHoje.bloqueioAtivo(em: defaults) }
    func gravar(_ ativo: Bool) { PainelHoje.gravarBloqueioAtivo(ativo, em: defaults) }
}

/// A escolha em memória (testes e prévias).
final class BloqueioEmMemoria: GuardaBloqueio {
    var ativo: Bool
    private(set) var gravados: [Bool] = []

    init(ativo: Bool = false) { self.ativo = ativo }

    func ler() -> Bool { ativo }
    func gravar(_ ativo: Bool) {
        self.ativo = ativo
        gravados.append(ativo)
    }
}

/// Um pedido de desbloqueio ao sistema. `nil` = não chegou a abrir; erro =
/// falha do pedido (não é cancelamento).
typealias PedidorDeDesbloqueio = @MainActor () async throws -> ResultadoBiometria?

/// O que cobre a cena (`CortinaNaCena`).
enum EstadoDaCortina: Equatable {
    /// Nada cobre o app.
    case aberta
    /// Bloqueio ligado e a cena fora da frente (seletor de apps, segundo
    /// plano, antes da primeira abertura): só a marca, sem botões.
    case privacidade
    /// Trancado: "SoftSpend bloqueado", "Desbloquear" e "Sair da conta".
    case trancada
}

/// Relógio que não volta para trás e continua contando com o iPhone
/// dormindo (`CLOCK_MONOTONIC` no Darwin; o `systemUptime` para no sono e
/// deixaria o app aberto depois de horas com a tela apagada). Mudar a hora
/// do iPhone não abre nem fecha o app.
nonisolated enum RelogioMonotonico {
    static func agoraMs() -> Int64 {
        Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
    }
}

/// O bloqueio do app: guarda o `EstadoDoBloqueio` e traduz as fases da cena e
/// os pedidos ao sistema em eventos da `MaquinaDoBloqueio`. A raiz
/// (`SoftexVamoApp`) avisa cada fase (`mudouFase`); a cortina
/// (`CortinaNaCena` + `BloqueioView`) e o Perfil leem daqui.
///
/// Regras (as do Android):
/// - desligado nunca tranca;
/// - primeira abertura do processo com sessão tranca;
/// - volta à frente **mais de** 30 s depois de ir para o segundo plano tranca;
///   até 30 s, não (relógio monotônico, `agora`);
/// - a ida ao segundo plano no meio do próprio pedido só some se ele desbloquear;
/// - trancou: pede sozinho uma vez; cancelou, espera o toque em "Desbloquear";
/// - sair da conta e apagar a conta desligam; iPhone sem código não apaga
///   a escolha: `.semTrava` destranca só desta vez e, enquanto `temTrava`
///   der `false`, a máquina não tranca;
/// - erro do pedido vai ao log (só o tipo) e não se confunde com o cancelamento.
@MainActor
final class BloqueioDoApp: ObservableObject {
    static let shared: BloqueioDoApp = {
        let bloqueio = BloqueioDoApp(
            guarda: BloqueioSalvo(),
            agora: RelogioMonotonico.agoraMs,
            // `UsuarioSalvo` cobre o app acordado pelo atalho com o iPhone
            // trancado: o `AuthService` nasce sem token e a primeira abertura
            // tem que trancar do mesmo jeito.
            temSessao: { AuthService.shared.isAuthenticated || UsuarioSalvo.id() != nil },
            pedidor: { try await Biometria.pedir() },
            temTrava: BloqueioDoApp.temTravaNoAparelho
        )
        bloqueio.aoMudarCortina = { cortina, soltarTeclado in
            CortinaNaCena.shared.aplicar(cortina, soltarTeclado: soltarTeclado)
        }
        bloqueio.aoMudarAtivo = { _ in
            let userId = AuthService.shared.currentUser?.id ?? UsuarioSalvo.id() ?? ""
            PainelHojeApp.bloqueioMudou(
                contexto: BancoLocal.container.mainContext,
                userId: userId
            )
            // O título do lembrete de fim do dia perde (ou ganha) a cidade.
            LembreteFimDoDiaApp.replanejar(contexto: BancoLocal.container.mainContext,
                                           userId: userId)
        }
        return bloqueio
    }()

    nonisolated static let logger = Logger(subsystem: "br.com.softspend", category: "BloqueioDoApp")

    /// O iPhone tem código (a consulta real, padrão do `init`).
    nonisolated static func temTravaNoAparelho() -> Bool {
        Biometria.temTravaNoAparelho()
    }

    /// "Bloquear o app" ligado no Perfil.
    @Published private(set) var ativo: Bool
    /// O estado da máquina agora (testes e diagnóstico).
    @Published private(set) var estado: EstadoDoBloqueio = .inicial
    /// O que cobre a cena agora.
    @Published private(set) var cortina: EstadoDaCortina = .aberta

    /// A cortina chama quando muda (produção: `CortinaNaCena`). Síncrono: a
    /// janela tem que cobrir o app antes da foto do seletor de apps.
    var aoMudarCortina: ((EstadoDaCortina, _ soltarTeclado: Bool) -> Void)?
    /// A chave mudou (produção: o widget é regravado).
    var aoMudarAtivo: ((Bool) -> Void)?

    /// O pedido automático em andamento (testes esperam por ele).
    private(set) var tarefaAutomatica: Task<ResultadoBiometria?, Never>?

    private let guarda: GuardaBloqueio
    private let agora: () -> Int64
    private let temSessao: () -> Bool
    private let pedidor: PedidorDeDesbloqueio
    private let temTravaConsulta: () -> Bool
    private let registrar: (String) -> Void
    /// `nil` = a cena ainda não apareceu (primeira abertura).
    private var fase: ScenePhase?
    private var ultimoId: Int64 = 0

    init(
        guarda: GuardaBloqueio,
        agora: @escaping () -> Int64,
        temSessao: @escaping () -> Bool,
        pedidor: @escaping PedidorDeDesbloqueio,
        temTrava: @escaping () -> Bool = BloqueioDoApp.temTravaNoAparelho,
        registrar: @escaping (String) -> Void = { BloqueioDoApp.logger.warning("\($0, privacy: .public)") }
    ) {
        self.guarda = guarda
        self.agora = agora
        self.temSessao = temSessao
        self.pedidor = pedidor
        self.temTravaConsulta = temTrava
        self.registrar = registrar
        self.ativo = guarda.ler()
        self.cortina = calcularCortina()
    }

    /// Um pedido ao sistema está em andamento.
    var pedindo: Bool {
        if case .pedindo = estado { return true }
        return false
    }

    /// A cortina pede sozinha só uma vez por trancada.
    var devePedirSozinho: Bool {
        estado == .trancado(pedirSozinho: true)
    }

    /// O iPhone tem código. Sem ele, desligado não liga; ligado abre sem
    /// pedir até o código voltar.
    func aparelhoTemTrava() -> Bool { temTravaConsulta() }

    // MARK: Fases da cena

    /// `.active` = volta à frente (`comecou`) e, se trancou, o pedido
    /// automático; `.background` = saída (`parou`); `.inactive` (seletor de
    /// apps, Central de Controle, o próprio Face ID) só mexe na cortina.
    func mudouFase(_ nova: ScenePhase) {
        fase = nova
        switch nova {
        case .active:
            aplicar(.comecou(agora: agora()))
            pedirSozinhoSePreciso()
        case .background:
            aplicar(.parou(agora: agora()))
        default:
            atualizarCortina()
        }
    }

    // MARK: Pedidos

    /// O toque em "Desbloquear". Destrancado, não faz nada.
    @discardableResult
    func desbloquear() async -> ResultadoBiometria? {
        guard estado.estaTrancado else { return nil }
        return await pedir(peloToque: true)
    }

    /// O pedido automático da cortina: nunca passa por cima de um pedido em andamento.
    @discardableResult
    func desbloquearSozinho() async -> ResultadoBiometria? {
        guard estado.estaTrancado else { return nil }
        return await pedir(peloToque: false)
    }

    /// Ligar no Perfil: confere antes o Face ID, o Touch ID ou o código (quem
    /// liga prova que consegue abrir). Só grava com `.desbloqueou`.
    @discardableResult
    func ligarComConfirmacao() async -> ResultadoBiometria? {
        let resultado = await pedir(peloToque: false)
        if resultado == .desbloqueou {
            guarda.gravar(true)
            definirAtivo(true)
        }
        return resultado
    }

    /// Desligar no Perfil: também confere. Só desliga com `.desbloqueou`;
    /// cancelou, fica ligado. "Sem código" não grava nada — com o iPhone já
    /// sem código, o Perfil desliga direto por `desligar`, sem abrir pedido.
    @discardableResult
    func desligarComConfirmacao() async -> ResultadoBiometria? {
        let resultado = await pedir(peloToque: false)
        if resultado == .desbloqueou { desligar() }
        return resultado
    }

    /// Desliga e destranca (sair da conta, apagar a conta, desligar no Perfil).
    func desligar() {
        guarda.gravar(false)
        definirAtivo(false)
        aplicar(.desligou)
    }

    // MARK: Interno

    private func aplicar(_ evento: EventoDoBloqueio) {
        estado = MaquinaDoBloqueio.transicao(estado, evento) { ativo && temSessao() && temTravaConsulta() }
        atualizarCortina()
    }

    private func definirAtivo(_ novo: Bool) {
        let mudou = novo != ativo
        ativo = novo
        atualizarCortina()
        if mudou { aoMudarAtivo?(novo) }
    }

    private func calcularCortina() -> EstadoDaCortina {
        if estado.estaTrancado { return .trancada }
        guard ativo else { return .aberta }
        switch fase {
        case .some(.active):
            return .aberta
        case .some(.inactive):
            // O Face ID do Perfil deixa a cena inativa: não cobre a tela por trás dele.
            return pedindo ? .aberta : .privacidade
        default:
            return .privacidade
        }
    }

    private func atualizarCortina() {
        let nova = calcularCortina()
        guard nova != cortina else { return }
        cortina = nova
        aoMudarCortina?(nova, nova == .trancada || fase == .background)
    }

    private func pedirSozinhoSePreciso() {
        guard devePedirSozinho, tarefaAutomatica == nil else { return }
        tarefaAutomatica = Task { [weak self] () -> ResultadoBiometria? in
            guard let self else { return nil }
            let resultado = await self.desbloquearSozinho()
            self.tarefaAutomatica = nil
            return resultado
        }
    }

    /// Abre um pedido ao sistema se a máquina aceitar (`pedidoComecou`);
    /// recusado, devolve `nil` sem chamar ninguém. No iOS há uma entrada só
    /// (o atalho não abre o app), então nenhum pedido descarta outro
    /// (`podeDescartarOAtual` sempre `false`: Q4 da tabela não acontece aqui).
    private func pedir(peloToque: Bool) async -> ResultadoBiometria? {
        ultimoId += 1
        let id = ultimoId
        aplicar(.pedidoComecou(id: id, peloToque: peloToque, podeDescartarOAtual: false))
        guard case .pedindo(let vigente, _, _) = estado, vigente == id else { return nil }

        var resultado: ResultadoBiometria?
        let fim: FimDoPedido
        do {
            resultado = try await pedidor()
            switch resultado {
            case .desbloqueou: fim = .desbloqueou
            case .cancelou: fim = .cancelou
            case .semTrava: fim = .semTrava
            case nil: fim = .naoAbriu
            }
        } catch is CancellationError {
            fim = .interrompido
        } catch {
            // Erro não é cancelamento: fica no log (só o tipo e o código, nada
            // da mensagem) e a cortina continua.
            registrar("pedido de desbloqueio falhou (\(Self.tipoDoErro(error)))")
            fim = .falhou
        }

        let aindaVigente: Bool
        if case .pedindo(let atual, _, _) = estado { aindaVigente = atual == id } else { aindaVigente = false }
        aplicar(.pedidoTerminou(id: id, fim: fim, agora: agora()))
        // T7: o pedido do Perfil cancelado depois de mais de 30 s fora tranca
        // com a cena já ativa — não vai haver outra volta para disparar o
        // pedido automático, então ele sai daqui.
        if fase == .active { pedirSozinhoSePreciso() }
        guard aindaVigente else { return nil }
        return resultado
    }

    /// Tipo, domínio e código do erro — nunca a mensagem.
    nonisolated static func tipoDoErro(_ erro: Error) -> String {
        let ns = erro as NSError
        return "\(type(of: erro)) \(ns.domain) \(ns.code)"
    }
}

/// O pedido ao sistema: `deviceOwnerAuthentication` (Face ID ou Touch ID,
/// com o código do iPhone como alternativa).
nonisolated enum Biometria {
    /// O texto do pedido (o do Face ID vem do `NSFaceIDUsageDescription`).
    static let motivo = "Desbloqueie para ver seus gastos"

    /// Como um erro do `LAContext` vira resultado.
    enum Traducao: Equatable {
        case resultado(ResultadoBiometria)
        /// O pedido não abriu (cena não interativa): `nil`, sem erro.
        case naoAbriu
        /// Falha de verdade: sobe como erro e vira `falhou` no `BloqueioDoApp`.
        case erro
    }

    /// Cancelamento e "sem código" são resultados; o resto é erro.
    static func traduzir(_ erro: Error) -> Traducao {
        guard let la = erro as? LAError else { return .erro }
        switch la.code {
        case .passcodeNotSet:
            return .resultado(.semTrava)
        case .userCancel, .systemCancel, .appCancel, .userFallback:
            return .resultado(.cancelou)
        case .notInteractive:
            return .naoAbriu
        default:
            return .erro
        }
    }

    static func temTravaNoAparelho() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// O contexto do pedido em andamento, guardado até a resposta: o
    /// `LAContext` solto no meio da avaliação cancela o pedido.
    @MainActor private static var contextoEmUso: LAContext?

    @MainActor
    static func pedir() async throws -> ResultadoBiometria? {
        let contexto = LAContext()
        contextoEmUso = contexto
        defer { if contextoEmUso === contexto { contextoEmUso = nil } }
        var erroDaConsulta: NSError?
        guard contexto.canEvaluatePolicy(.deviceOwnerAuthentication, error: &erroDaConsulta) else {
            return try resolver(erroDaConsulta ?? LAError(.passcodeNotSet))
        }
        do {
            try await withCheckedThrowingContinuation { (continuacao: CheckedContinuation<Void, Error>) in
                contexto.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: motivo) { ok, erro in
                    if ok {
                        continuacao.resume()
                    } else {
                        continuacao.resume(throwing: erro ?? LAError(.authenticationFailed))
                    }
                }
            }
            return .desbloqueou
        } catch {
            return try resolver(error)
        }
    }

    private static func resolver(_ erro: Error) throws -> ResultadoBiometria? {
        switch traduzir(erro) {
        case .resultado(let resultado): return resultado
        case .naoAbriu: return nil
        case .erro: throw erro
        }
    }
}
