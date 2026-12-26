//
//  CentralDeLembretes.swift
//  SoftSpend
//
//  Porta das notificações locais: os lembretes agendados de fim do dia
//  (`LembreteFimDoDiaApp`) e a limpeza dos avisos de diária na saída da
//  conta (`AvisoDiaria`). O app usa a central do sistema
//  (`UNUserNotificationCenter`); os testes, uma central em memória.
//

import Foundation
import UserNotifications

/// Permissão de notificação do aparelho, do jeito que o lembrete precisa.
nonisolated enum PermissaoDeLembrete: Equatable, Sendable {
    /// Ainda não perguntada: só a chave do Perfil e o primeiro gasto de uma
    /// viagem em andamento podem pedir (regra 7).
    case naoPerguntada
    /// Permite mostrar (inclui a provisória e a temporária).
    case permitida
    /// Negada nos Ajustes do iPhone.
    case negada

    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .naoPerguntada
        case .denied: self = .negada
        case .authorized, .provisional, .ephemeral: self = .permitida
        @unknown default: self = .permitida
        }
    }
}

/// Um pedido de notificação com data marcada (ano, mês, dia, hora, minuto).
nonisolated struct PedidoDeLembrete: Equatable, Sendable {
    let id: String
    let quando: DateComponents
    let titulo: String
    let corpo: String
}

/// O que o app usa da central de notificações: agenda os lembretes de fim
/// do dia e, na saída da conta, tira os avisos de diária pendentes e todas
/// as notificações entregues.
protocol CentralDeLembretes: AnyObject {
    /// Identificadores de todos os pedidos pendentes (de qualquer tipo).
    func idsPendentes() async -> [String]
    /// Agenda o pedido; um pedido com o mesmo `id` é substituído.
    func adicionar(_ pedido: PedidoDeLembrete) async throws
    /// Tira os pendentes com esses `id`s (os outros ficam).
    func remover(ids: [String]) async
    /// Tira todas as notificações entregues do app.
    func removerEntregues()
    func permissao() async -> PermissaoDeLembrete
    /// Abre o pedido do sistema. Devolve `true` se a pessoa permitiu.
    func pedirPermissao() async -> Bool
}

/// Central real, sobre `UNUserNotificationCenter`. Agenda com
/// `UNCalendarNotificationTrigger` sem `repeats`: cada noite é um pedido.
final class CentralDeLembretesDoSistema: CentralDeLembretes {
    static let compartilhada = CentralDeLembretesDoSistema()

    private var centro: UNUserNotificationCenter { .current() }

    func idsPendentes() async -> [String] {
        await centro.pendingNotificationRequests().map(\.identifier)
    }

    func adicionar(_ pedido: PedidoDeLembrete) async throws {
        let conteudo = UNMutableNotificationContent()
        conteudo.title = pedido.titulo
        conteudo.body = pedido.corpo
        conteudo.sound = .default
        let gatilho = UNCalendarNotificationTrigger(dateMatching: pedido.quando, repeats: false)
        try await centro.add(UNNotificationRequest(identifier: pedido.id, content: conteudo,
                                                   trigger: gatilho))
    }

    func remover(ids: [String]) async {
        guard !ids.isEmpty else { return }
        centro.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func removerEntregues() {
        centro.removeAllDeliveredNotifications()
    }

    func permissao() async -> PermissaoDeLembrete {
        PermissaoDeLembrete(await centro.notificationSettings().authorizationStatus)
    }

    func pedirPermissao() async -> Bool {
        (try? await centro.requestAuthorization(options: [.alert, .sound])) ?? false
    }
}
