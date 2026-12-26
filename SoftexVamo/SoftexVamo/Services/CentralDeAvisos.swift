//
//  CentralDeAvisos.swift
//  SoftSpend
//
//  Porta das notificações imediatas dos avisos de diária (`AvisoDiaria`).
//  O app usa a central do sistema (`UNUserNotificationCenter`); os testes,
//  uma central em memória.
//

import Foundation
import UserNotifications

/// O que o aviso de diária usa da central de notificações. Só lida com
/// notificações mostradas na hora; os lembretes agendados de fim de dia
/// passam pela `CentralDeLembretes`.
protocol CentralDeAvisos: AnyObject {
    /// Permissão de notificação do aparelho, como o sistema a devolve.
    func status() async -> UNAuthorizationStatus
    /// Abre o pedido do sistema. Devolve `true` se a pessoa permitiu.
    func pedirPermissao() async throws -> Bool
    /// Mostra a notificação na hora (`trigger: nil`), com som padrão.
    func mostrarAgora(id: String, titulo: String, corpo: String) async throws
}

/// Central real, sobre `UNUserNotificationCenter`.
final class CentralDeAvisosDoSistema: CentralDeAvisos {
    static let compartilhada = CentralDeAvisosDoSistema()

    private var centro: UNUserNotificationCenter { .current() }

    func status() async -> UNAuthorizationStatus {
        await centro.notificationSettings().authorizationStatus
    }

    func pedirPermissao() async throws -> Bool {
        try await centro.requestAuthorization(options: [.alert, .sound])
    }

    func mostrarAgora(id: String, titulo: String, corpo: String) async throws {
        let conteudo = UNMutableNotificationContent()
        conteudo.title = titulo
        conteudo.body = corpo
        conteudo.sound = .default
        try await centro.add(UNNotificationRequest(identifier: id, content: conteudo, trigger: nil))
    }
}
