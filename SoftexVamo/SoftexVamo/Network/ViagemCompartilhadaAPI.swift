//
//  ViagemCompartilhadaAPI.swift
//  SoftexVamo
//

import Foundation

/// Chamadas do convite e dos membros da viagem compartilhada
/// (`docs/viagem-compartilhada.md` do servidor, §8.3). Protocolo à parte,
/// como o `ListasAPI` e o `SyncAPI`, para as telas poderem ser testadas com
/// uma API falsa. Em produção quem implementa é o `NetworkManager`.
///
/// `nonisolated` pelo mesmo motivo do `SyncAPI` (ver "Isolamento de actor"
/// no `AGENTS.md`).
nonisolated protocol ViagemCompartilhadaAPI: Sendable {
    /// `POST /ciclos/{id}/convites`: só o dono, com assinatura.
    func gerarConvite(cicloId: Int) async throws -> ConviteResponse
    /// `DELETE /ciclos/{id}/convites`: só o dono, sem exigir assinatura.
    func cancelarConvites(cicloId: Int) async throws
    /// `POST /convites/aceitar`: devolve a viagem em que a conta entrou.
    func aceitarConvite(codigo: String) async throws -> CicloSoftex
    /// `GET /ciclos/{id}/participantes`: dono ou convidado.
    func fetchMembros(cicloId: Int) async throws -> [MembroDaViagem]
    /// `GET /ciclos/{id}`: releitura da viagem depois do "Remover".
    func fetchCicloById(cicloId: Int) async throws -> CicloSoftex
    /// `DELETE /ciclos/{id}/participantes/{user_id}`: o dono remove qualquer
    /// convidado; o convidado só a si.
    func removerMembro(cicloId: Int, userId: String) async throws
}

nonisolated extension NetworkManager: ViagemCompartilhadaAPI {}
