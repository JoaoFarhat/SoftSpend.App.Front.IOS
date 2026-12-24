import Foundation
@testable import SoftSpend

/// `ViagemCompartilhadaAPI` falsa para as telas do convite: grava cada
/// chamada e responde o que o teste configurar (código gerado, viagem do
/// aceite ou erro).
nonisolated final class FakeConviteAPI: ViagemCompartilhadaAPI, @unchecked Sendable {

    nonisolated enum Chamada: Equatable, Sendable {
        case gerar(cicloId: Int)
        case cancelar(cicloId: Int)
        case aceitar(codigo: String)
        case membros(cicloId: Int)
        case viagem(cicloId: Int)
        case remover(cicloId: Int, userId: String)
    }

    private let lock = NSLock()
    private var _chamadas: [Chamada] = []
    private var _codigos: [String]
    private var _erro: (any Error)?
    private var _erroDaRemocao: (any Error)?
    private var _erroDaViagem: (any Error)?
    private var _viagemRelida: (@Sendable () -> CicloSoftex)?
    /// Monta a viagem que o `POST /convites/aceitar` devolve (um objeto novo
    /// por chamada, como a resposta decodificada de verdade).
    private let viagemDoAceite: @Sendable () -> CicloSoftex?

    /// `codigos[i]` é o código da i-ésima geração (repete o último).
    init(codigos: [String] = ["ABCD2345"],
         viagemDoAceite: @escaping @Sendable () -> CicloSoftex? = { nil }) {
        _codigos = codigos
        self.viagemDoAceite = viagemDoAceite
    }

    var chamadas: [Chamada] { lock.withLock { _chamadas } }

    /// Toda chamada seguinte lança `erro` (`nil` volta a responder).
    func falhar(com erro: (any Error)?) {
        lock.withLock { _erro = erro }
    }

    /// Só o `DELETE` do membro lança `erro`; a releitura pode responder.
    func falharRemocao(com erro: (any Error)?) {
        lock.withLock { _erroDaRemocao = erro }
    }

    /// Só a releitura da viagem lança `erro`; o `DELETE` pode responder.
    func falharViagem(com erro: (any Error)?) {
        lock.withLock { _erroDaViagem = erro }
    }

    /// Resposta da releitura da viagem depois do "Remover".
    func responderViagem(_ montar: @escaping @Sendable () -> CicloSoftex) {
        lock.withLock { _viagemRelida = montar }
    }

    private func registrar(_ chamada: Chamada) throws {
        let erro = lock.withLock { () -> (any Error)? in
            _chamadas.append(chamada)
            return _erro
        }
        if let erro { throw erro }
    }

    func gerarConvite(cicloId: Int) async throws -> ConviteResponse {
        try registrar(.gerar(cicloId: cicloId))
        let codigo = lock.withLock { _codigos.count > 1 ? _codigos.removeFirst() : (_codigos.first ?? "ABCD2345") }
        return ConviteResponse(codigo: codigo, expiraEm: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func cancelarConvites(cicloId: Int) async throws {
        try registrar(.cancelar(cicloId: cicloId))
    }

    func aceitarConvite(codigo: String) async throws -> CicloSoftex {
        try registrar(.aceitar(codigo: codigo))
        guard let viagem = viagemDoAceite() else {
            throw APIError.serverError(message: "invalid_invite_code", requestId: "r-fake", statusCode: 400)
        }
        return viagem
    }

    func fetchMembros(cicloId: Int) async throws -> [MembroDaViagem] {
        try registrar(.membros(cicloId: cicloId))
        return []
    }

    func fetchCicloById(cicloId: Int) async throws -> CicloSoftex {
        try registrar(.viagem(cicloId: cicloId))
        let (erro, montar) = lock.withLock { (_erroDaViagem, _viagemRelida) }
        if let erro { throw erro }
        guard let viagem = montar?() else {
            throw APIError.serverError(message: "Não encontrado", requestId: "r-fake", statusCode: 404)
        }
        return viagem
    }

    func removerMembro(cicloId: Int, userId: String) async throws {
        try registrar(.remover(cicloId: cicloId, userId: userId))
        let erro = lock.withLock { _erroDaRemocao }
        if let erro { throw erro }
    }
}
