//
//  SessaoDeSync.swift
//  SoftexVamo
//
//  Token de sessão do sync: quem é o dono (`userId`) e de qual época ele é.
//  Capturado no início do sync e conferido antes de cada chamada à API e em
//  toda gravação no banco. O logout (e a entrada de outra conta) muda a época:
//  daí em diante, nada do sync antigo é gravado.
//

import Foundation

nonisolated struct SessaoDeSync: Sendable {
    let userId: String
    let epoca: Int
    let controle: ControleDeSessao

    /// A sessão ainda é a atual (sem logout nem troca de conta desde que abriu).
    var valida: Bool { controle.valida(self) }

    func mesmaSessao(que outra: SessaoDeSync) -> Bool {
        controle === outra.controle && epoca == outra.epoca && userId == outra.userId
    }
}

/// Guarda a época atual. Thread-safe e síncrono de propósito: o `SyncActor`
/// confere a sessão sem pular para o MainActor, e o logout (no MainActor)
/// muda a época na hora, antes de limpar o resto.
nonisolated final class ControleDeSessao: @unchecked Sendable {
    private let trava = NSLock()
    private var epoca = 0
    private var ultimoUserId: String?

    init() {}

    /// Sessão do `userId` logado agora. Outra conta do que a última aberta
    /// muda a época (troca de conta sem o logout passar por aqui).
    func abrir(userId: String) -> SessaoDeSync {
        trava.lock()
        defer { trava.unlock() }
        if let ultimoUserId, ultimoUserId != userId { epoca += 1 }
        ultimoUserId = userId
        return SessaoDeSync(userId: userId, epoca: epoca, controle: self)
    }

    /// Logout: toda sessão aberta até aqui deixa de valer.
    func encerrar() {
        trava.lock()
        defer { trava.unlock() }
        epoca += 1
        ultimoUserId = nil
    }

    func valida(_ sessao: SessaoDeSync) -> Bool {
        trava.lock()
        defer { trava.unlock() }
        return sessao.epoca == epoca
    }

    /// Roda `corpo` só se a sessão ainda vale, com a trava presa: um logout
    /// que chegue no meio espera a gravação acabar, e um que chegou antes
    /// impede a gravação. Devolve `nil` quando não rodou.
    func seValida<T>(_ sessao: SessaoDeSync, _ corpo: () -> T) -> T? {
        trava.lock()
        defer { trava.unlock() }
        guard sessao.epoca == epoca else { return nil }
        return corpo()
    }
}
