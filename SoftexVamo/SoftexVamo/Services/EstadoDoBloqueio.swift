//
//  EstadoDoBloqueio.swift
//  SoftSpend
//
//  A máquina de estados do bloqueio do app, pura (sem UIKit, sem relógio, sem
//  Task): cada linha da tabela de `docs/bloqueio-do-app.md` (a mesma do
//  Android, `services/EstadoDoBloqueio.kt`) é um ramo de
//  `MaquinaDoBloqueio.transicao`. O `BloqueioDoApp` só traduz as fases da cena
//  e os pedidos ao sistema em eventos e guarda o estado.
//
//  No iOS, `comecou` é a cena ficando `.active` e `parou` é a cena indo para
//  `.background` (no Android: `onStart`/`onStop` do processo). O `.inactive`
//  não entra na máquina: é o que o próprio pedido do Face ID provoca.
//

import Foundation

/// Onde a máquina estava quando o pedido abriu: é para lá que volta se ele não desbloquear.
nonisolated enum OrigemDoPedido: Equatable, Sendable {
    case livre
    case trancado
}

/// A ida para o segundo plano que chegou com um pedido aberto. `desde` `nil` =
/// o app nunca esteve na frente (partida a frio): conta como fora desde
/// sempre. `voltou` = a cena já ficou ativa depois dela, ainda com o pedido aberto.
nonisolated struct ParadaNoPedido: Equatable, Sendable {
    var desde: Int64?
    var voltou: Bool
}

/// Como um pedido de desbloqueio terminou.
nonisolated enum FimDoPedido: Equatable, Sendable {
    /// Face ID, Touch ID ou código do iPhone conferidos.
    case desbloqueou
    /// A pessoa fechou o pedido (ou o sistema o cancelou).
    case cancelou
    /// O pedido não chegou a abrir (a cena não estava ativa, ou foi descartado).
    case naoAbriu
    /// O pedido deu erro (erro do `LAContext` que não é cancelamento); vai ao log.
    case falhou
    /// A `Task` de quem pediu foi cancelada no meio.
    case interrompido
    /// O iPhone não tem código: destranca só desta vez, sem mudar a escolha.
    case semTrava
}

nonisolated enum EstadoDoBloqueio: Equatable, Sendable {
    /// Destrancado, com a cena na frente (ou sem prazo correndo).
    case livre
    /// Destrancado, fora do app desde `paradoEm`; `nil` = partida a frio (o estado inicial).
    case contando(paradoEm: Int64?)
    /// A cortina está fechada; `pedirSozinho` = a próxima volta pede uma vez, sem toque.
    case trancado(pedirSozinho: Bool)
    /// Um pedido ao sistema está aberto. `id` separa o pedido vigente de um
    /// descartado; `parada` guarda a ida ao segundo plano do meio, que só some
    /// se o pedido desbloquear.
    case pedindo(id: Int64, origem: OrigemDoPedido, parada: ParadaNoPedido?)

    /// O app acabou de nascer: a primeira volta é a partida a frio.
    static let inicial: EstadoDoBloqueio = .contando(paradoEm: nil)

    /// A cortina aparece: trancado, inclusive com o pedido de desbloqueio aberto.
    var estaTrancado: Bool {
        switch self {
        case .trancado: return true
        case .pedindo(_, let origem, _): return origem == .trancado
        case .livre, .contando: return false
        }
    }
}

nonisolated enum EventoDoBloqueio: Equatable, Sendable {
    /// A cena ficou ativa.
    case comecou(agora: Int64)
    /// A cena foi para o segundo plano.
    case parou(agora: Int64)
    /// Um pedido quer abrir. Com outro pedido aberto, só entra no lugar dele
    /// se `peloToque` (o botão "Desbloquear") e `podeDescartarOAtual` (o atual
    /// é de outra entrada e ainda não abriu o prompt).
    case pedidoComecou(id: Int64, peloToque: Bool, podeDescartarOAtual: Bool)
    /// O pedido `id` terminou; se ele não é o vigente, nada muda.
    case pedidoTerminou(id: Int64, fim: FimDoPedido, agora: Int64)
    /// Desligou a escolha (sair da conta, apagar a conta, Perfil).
    case desligou
}

nonisolated enum MaquinaDoBloqueio {
    /// Fora do app por mais que isto (em milissegundos), tranca na volta.
    static let esperaMs: Int64 = 30_000

    /// O próximo estado para `evento` a partir de `estado`. `podeTrancar` é
    /// "o bloqueio está ligado, há sessão e o iPhone tem código"; só é
    /// consultado quando o prazo já mandaria trancar.
    static func transicao(
        _ estado: EstadoDoBloqueio,
        _ evento: EventoDoBloqueio,
        podeTrancar: () -> Bool
    ) -> EstadoDoBloqueio {
        switch evento {
        case .comecou(let agora):
            return aoComecar(estado, agora: agora, podeTrancar: podeTrancar)
        case .parou(let agora):
            return aoParar(estado, agora: agora)
        case .pedidoComecou(let id, let peloToque, let podeDescartarOAtual):
            return aoPedir(estado, id: id, peloToque: peloToque, podeDescartarOAtual: podeDescartarOAtual)
        case .pedidoTerminou(let id, let fim, let agora):
            return aoTerminarPedido(estado, id: id, fim: fim, agora: agora, podeTrancar: podeTrancar)
        case .desligou:
            return aoDesligar(estado)
        }
    }

    /// "Passou do prazo": partida a frio, ou mais de 30 s fora (30 s cravados não trancam).
    static func passouDoPrazo(_ paradoEm: Int64?, agora: Int64) -> Bool {
        guard let paradoEm else { return true }
        return agora - paradoEm > esperaMs
    }

    /// Volta à frente depois de `paradoEm`: tranca se passou do prazo e pode trancar; se não, fica livre.
    private static func voltar(_ paradoEm: Int64?, agora: Int64, podeTrancar: () -> Bool) -> EstadoDoBloqueio {
        if passouDoPrazo(paradoEm, agora: agora) && podeTrancar() {
            return .trancado(pedirSozinho: true)
        }
        return .livre
    }

    private static func aoComecar(_ estado: EstadoDoBloqueio, agora: Int64,
                                  podeTrancar: () -> Bool) -> EstadoDoBloqueio {
        switch estado {
        case .livre, .trancado:
            return estado                                            // C6, C7
        case .contando(let paradoEm):
            return voltar(paradoEm, agora: agora, podeTrancar: podeTrancar)  // C1–C5
        case .pedindo(let id, let origem, let parada):
            // Quem decide é o fim do pedido: só marca que a cena voltou.
            guard var parada else { return estado }                  // C8
            parada.voltou = true
            return .pedindo(id: id, origem: origem, parada: parada)  // C9
        }
    }

    private static func aoParar(_ estado: EstadoDoBloqueio, agora: Int64) -> EstadoDoBloqueio {
        switch estado {
        case .livre:
            return .contando(paradoEm: agora)                        // P1
        case .contando, .trancado:
            // Uma segunda ida ao fundo sem volta no meio não encurta o tempo fora.
            return estado                                            // P2, P3
        case .pedindo(let id, let origem, let parada):
            if let parada, !parada.voltou { return estado }          // P5
            return .pedindo(id: id, origem: origem,
                            parada: ParadaNoPedido(desde: agora, voltou: false))  // P4, P6
        }
    }

    private static func aoPedir(_ estado: EstadoDoBloqueio, id: Int64, peloToque: Bool,
                                podeDescartarOAtual: Bool) -> EstadoDoBloqueio {
        switch estado {
        case .livre:
            return .pedindo(id: id, origem: .livre, parada: nil)     // Q1
        case .contando(let paradoEm):
            // Pedido com o app ainda fora (só em teste: o prompt precisa da cena ativa).
            return .pedindo(id: id, origem: .livre,
                            parada: ParadaNoPedido(desde: paradoEm, voltou: false))  // Q2
        case .trancado:
            return .pedindo(id: id, origem: .trancado, parada: nil)  // Q3
        case .pedindo(_, let origem, let parada):
            if peloToque && podeDescartarOAtual {
                return .pedindo(id: id, origem: origem, parada: parada)  // Q4
            }
            return estado                                            // Q5
        }
    }

    private static func aoTerminarPedido(_ estado: EstadoDoBloqueio, id: Int64, fim: FimDoPedido,
                                         agora: Int64, podeTrancar: () -> Bool) -> EstadoDoBloqueio {
        guard case .pedindo(let vigente, let origem, let parada) = estado, vigente == id else {
            return estado                                            // T1
        }
        switch fim {
        case .desbloqueou, .semTrava:
            // A ida ao fundo do próprio pedido (tela do código do iPhone) some.
            return .livre                                            // T2, T3
        case .cancelou, .naoAbriu, .falhou, .interrompido:
            switch origem {
            case .trancado:
                // Continua trancado, sem pedir sozinho de novo: espera o toque em "Desbloquear".
                return .trancado(pedirSozinho: false)                // T4
            case .livre:
                // A ida ao fundo do meio conta como uma comum.
                guard let parada else { return .livre }              // T5
                guard parada.voltou else { return .contando(paradoEm: parada.desde) }  // T6
                return voltar(parada.desde, agora: agora, podeTrancar: podeTrancar)    // T7, T8
            }
        }
    }

    private static func aoDesligar(_ estado: EstadoDoBloqueio) -> EstadoDoBloqueio {
        switch estado {
        case .trancado:
            return .livre                                            // D1
        case .pedindo(let id, _, let parada):
            return .pedindo(id: id, origem: .livre, parada: parada)  // D2
        case .livre, .contando:
            return estado                                            // D3
        }
    }
}
