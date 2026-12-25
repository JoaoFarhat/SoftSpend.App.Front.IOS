//
//  FotosDoEnvio.swift
//  SoftexVamo
//
//  Foto dos campos enviados (T2 de `docs/revisao-sync-offline-ios.md`): tirada
//  antes do `await` e comparada com a releitura do item depois dele. Se não
//  bate, o usuário mexeu no item durante o envio.
//

import Foundation

/// O que o servidor recebeu de um ciclo. Comparada com a releitura depois do `await`.
nonisolated struct FotoCiclo: Equatable {
    let titulo: String
    let valorTotal: Decimal
    let diaria: Decimal
    let periodo: String
    let moeda: String
    let participantesJSON: String?
    let deletadoEm: Date?

    init(_ ciclo: CicloSoftex) {
        titulo = ciclo.titulo
        valorTotal = ciclo.valor_total
        diaria = ciclo.diaria
        periodo = ciclo.periodo
        moeda = ciclo.moeda
        participantesJSON = ciclo.participantesJSON
        deletadoEm = ciclo.deletadoEm
    }
}

/// O que o servidor recebeu de um dia.
nonisolated struct FotoDia: Equatable {
    let dia: DiaCivil
    let cicloId: UUID?
    let deletadoEm: Date?

    init(_ dia: DiaSoftex) {
        self.dia = dia.diaCivil
        cicloId = dia.ciclo?.id
        deletadoEm = dia.deletadoEm
    }
}

/// O que o servidor recebeu de um gasto, inclusive o comprovante (bytes cifrados:
/// um anexo novo, mesmo da mesma imagem, sai com outro nonce e conta como mudança).
nonisolated struct FotoGasto: Equatable {
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
    let moedaOriginal: String?
    let valorOriginal: Decimal?
    let cotacao: Decimal?
    let divisaoJSON: String?
    /// Quem pagou e se a pessoa mexeu: marcar (ou limpar) durante o envio é
    /// mudança, e só o envio que levou a marca desliga o `pagoPorMexido`.
    let pagoPor: String?
    let pagoPorMexido: Bool
    let diaId: UUID?
    let deletadoEm: Date?
    let comprovanteDataCriptografado: Data?
    let comprovanteParaRemover: Bool

    init(_ gasto: GastosDia) {
        titulo = gasto.titulo
        valor = gasto.valor
        categoria = gasto.categoria
        moedaOriginal = gasto.moedaOriginal
        valorOriginal = gasto.valorOriginal
        cotacao = gasto.cotacao
        divisaoJSON = gasto.divisaoJSON
        pagoPor = gasto.pagoPor
        pagoPorMexido = gasto.pagoPorMexido
        diaId = gasto.dia?.id
        deletadoEm = gasto.deletadoEm
        comprovanteDataCriptografado = gasto.comprovanteDataCriptografado
        comprovanteParaRemover = gasto.comprovanteParaRemover
    }
}
