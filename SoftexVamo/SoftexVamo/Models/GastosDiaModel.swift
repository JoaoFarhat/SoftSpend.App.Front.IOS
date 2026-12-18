//
//  GastosDiaModel.swift
//  SoftexVamo
//
//  Created by Joao Victor on 14/08/26.
//

import SwiftData
import Foundation
import os

@Model
nonisolated final class GastosDia {
    private static let logger = Logger(subsystem: "br.com.softspend", category: "GastosDiaModel")

    @Attribute(.unique) var id: UUID
    
    var clientId: String
    var backendId: Int?
    @Transient
    var diaId: Int? {
        return dia?.backendId
    }
    var dia: DiaSoftex?
    var valor: Decimal

    /// Gasto feito em outra moeda (campos do `SoftSpendSchemaV2`; `nil` nos
    /// gastos do V1 e nos feitos em reais): a moeda (ISO 4217), o valor
    /// nessa moeda e a cotação usada para chegar ao `valor`.
    var moedaOriginal: String? = nil
    var valorOriginal: Decimal? = nil
    var cotacao: Decimal? = nil

    var titulo: String
    var categoria: Categoria
    var comprovanteUrl: String?
    var comprovanteDataCriptografado: Data?

    @Transient
    var comprovanteData: Data? {
        do {
            return try lerComprovante()
        } catch {
            GastosDia.logger.error("ComprovanteCrypto: nota fiscal indisponível: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Abre a nota guardada no aparelho.
    ///
    /// - `nil`: não há nota, ou os bytes não abrem com a chave atual (logado).
    /// - lança `ComprovanteCryptoError.keyNotAvailable`: a chave não está
    ///   acessível agora (ex.: iPhone trancado). A nota pode estar boa e deve
    ///   ser tentada de novo, sem falha nem "Descartar nota".
    /// - lança `ComprovanteCryptoError.invalidKeySize`: a chave guardada tem
    ///   tamanho errado; não volta sozinha (o sync marca falha).
    func lerComprovante(crypto: ComprovanteCrypto = .shared) throws -> Data? {
        try Self.lerComprovante(
            dadosCriptografados: comprovanteDataCriptografado,
            crypto: crypto
        )
    }

    /// Mesma leitura sem o `@Model`: quem vai sair da thread principal carrega
    /// só os bytes cifrados, em vez de atravessar actors com o objeto do SwiftData.
    static func lerComprovante(
        dadosCriptografados: Data?,
        crypto: ComprovanteCrypto = .shared
    ) throws -> Data? {
        guard let dadosCriptografados else { return nil }
        do {
            return try crypto.descriptografar(dadosCriptografados)
        } catch let erro as ComprovanteCryptoError where erro == .keyNotAvailable || erro == .invalidKeySize {
            throw erro
        } catch {
            GastosDia.logger.error("ComprovanteCrypto: falha ao descriptografar comprovante: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Grava a nota cifrada no aparelho.
    ///
    /// Lança `ComprovanteCryptoError` quando a chave não está acessível: quem
    /// chama avisa a tela em vez de a nota anexada sumir sem aviso (o setter
    /// antigo de `comprovanteData` apagava a nota guardada e só logava).
    func gravarComprovante(_ dados: Data, crypto: ComprovanteCrypto = .shared) throws {
        comprovanteDataCriptografado = try crypto.criptografar(dados)
    }

    /// Tira a nota guardada no aparelho (remover não passa pela cifra).
    func removerComprovante() {
        comprovanteDataCriptografado = nil
    }

    var comprovanteParaRemover: Bool = false

    /// MIME do comprovante pendente de upload.
    ///
    /// Precisa ser persistido porque o backend valida os magic bytes: enviar um
    /// PDF declarado como `image/jpeg` volta 400. Tem default para a migração
    /// leve do SwiftData nos registros que já existem.
    var comprovanteMime: String = "image/jpeg"

    @Transient
    var comprovanteEhPdf: Bool {
        comprovanteMime == "application/pdf" || (comprovanteUrl?.contains(".pdf") ?? false)
    }

    
    var syncStatusRaw: String = SyncStatus.pending.rawValue
    @Transient
    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }
    var syncError: String?
    var tentativas: Int = 0
    var proximaTentativaEm: Date?
    var criadoEm: Date = Date.now
    var atualizadoEm: Date = Date.now
    var deletadoEm: Date?

    var openFinanceStatusRaw: String = OpenFinanceMatchStatus.pendente.rawValue
    var openFinanceMatchBackendId: Int?
    var openFinanceTransactionBackendId: Int?
    var openFinanceProviderTransactionId: String?
    var openFinanceTransactionDescription: String?
    var openFinanceTransactionAmount: Decimal?
    var openFinanceTransactionDate: Date?
    var openFinanceMatchScore: Int?
    var openFinanceMatchConfirmed: Bool = false

    @Transient
    var openFinanceStatus: OpenFinanceMatchStatus {
        get { OpenFinanceMatchStatus(rawValue: openFinanceStatusRaw) ?? .pendente }
        set { openFinanceStatusRaw = newValue.rawValue }
    }
    
    init(
        id: UUID = UUID(),
        clientId: String = UUID().uuidString,
        valor: Decimal,
        titulo: String,
        categoria: Categoria,
        dia: DiaSoftex? = nil,
        backendId: Int? = nil,
        comprovanteUrl: String? = nil,
        comprovanteMime: String = "image/jpeg",
        comprovanteParaRemover: Bool = false
    ) {
        self.id = id
        self.clientId = clientId
        self.valor = valor
        self.titulo = titulo
        self.categoria = categoria
        self.dia = dia
        self.backendId = backendId
        self.comprovanteUrl = comprovanteUrl
        self.comprovanteDataCriptografado = nil
        self.comprovanteMime = comprovanteMime
        self.comprovanteParaRemover = comprovanteParaRemover

        self.tentativas = 0
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }

    convenience init(from dto: GastosDiaResponse) {
        self.init(
            clientId: dto.clientId ?? UUID().uuidString,
            valor: dto.valor,
            titulo: dto.titulo,
            categoria: dto.categoria,
            backendId: dto.id,
            comprovanteUrl: dto.comprovante_url
        )
        self.moedaOriginal = dto.moeda_original
        self.valorOriginal = dto.valor_original
        self.cotacao = dto.cotacao
        self.syncStatus = .synced
        aplicarOpenFinanceStatus(dto.openFinanceStatus, match: dto.openFinanceMatch)
    }

    func aplicarOpenFinanceStatus(_ status: String?, match: ExpenseTransactionMatchResponse?) {
        openFinanceStatusRaw = status ?? OpenFinanceMatchStatus.pendente.rawValue
        openFinanceMatchBackendId = match?.id
        openFinanceTransactionBackendId = match?.cartaoTransacaoId
        openFinanceProviderTransactionId = match?.providerTransactionId
        openFinanceTransactionDescription = match?.transactionDescription
        openFinanceTransactionAmount = match?.transactionAmount
        openFinanceTransactionDate = match?.transactionDate
        openFinanceMatchScore = match?.score
        openFinanceMatchConfirmed = match?.confirmedByUser ?? false
    }

    func limparOpenFinanceMatch() {
        aplicarOpenFinanceStatus(OpenFinanceMatchStatus.pendente.rawValue, match: nil)
    }

    func copiarOpenFinance(de outro: GastosDia) {
        openFinanceStatusRaw = outro.openFinanceStatusRaw
        openFinanceMatchBackendId = outro.openFinanceMatchBackendId
        openFinanceTransactionBackendId = outro.openFinanceTransactionBackendId
        openFinanceProviderTransactionId = outro.openFinanceProviderTransactionId
        openFinanceTransactionDescription = outro.openFinanceTransactionDescription
        openFinanceTransactionAmount = outro.openFinanceTransactionAmount
        openFinanceTransactionDate = outro.openFinanceTransactionDate
        openFinanceMatchScore = outro.openFinanceMatchScore
        openFinanceMatchConfirmed = outro.openFinanceMatchConfirmed
    }
    
    @Transient
    var temComprovante: Bool {
        comprovanteUrl != nil
    }
    
    func toDTO() -> GastosDiaResponse {
        GastosDiaResponse(
            id: backendId,
            clientId: clientId,
            dia_id: diaId,
            valor: valor,
            titulo: titulo,
            categoria: categoria,
            comprovante_url: comprovanteUrl,
            openFinanceStatus: openFinanceStatusRaw,
            openFinanceMatch: openFinanceMatchBackendId.map {
                ExpenseTransactionMatchResponse(
                    id: $0,
                    gastoId: backendId ?? 0,
                    cartaoTransacaoId: openFinanceTransactionBackendId ?? 0,
                    providerTransactionId: openFinanceProviderTransactionId,
                    transactionDescription: openFinanceTransactionDescription,
                    transactionAmount: openFinanceTransactionAmount,
                    transactionDate: openFinanceTransactionDate,
                    status: openFinanceStatusRaw,
                    score: openFinanceMatchScore ?? 0,
                    method: "RULES",
                    confirmedByUser: openFinanceMatchConfirmed,
                    matchedAt: Date.now
                )
            },
            moeda_original: moedaOriginal,
            valor_original: valorOriginal,
            cotacao: cotacao
        )
    }
    
    static let examples = [
        GastosDia(valor: 20, titulo: "Almoco", categoria: .ALIMENTACAO),
        GastosDia(valor: 30, titulo: "Jantar", categoria: .ALIMENTACAO),
        GastosDia(valor: 10, titulo: "Uber", categoria: .TRANSPORTE)
    ]
    
    static let example = GastosDia(valor: 12, titulo: "Uber", categoria: .TRANSPORTE)
}

/// O que a edição de um gasto faz com a moeda dele (`CiclosViewModel.editGasto`).
nonisolated enum MoedaDoGasto: Equatable, Sendable {
    /// Não informado: fica a moeda, o valor original e a cotação que o gasto
    /// já tem (e o `PUT` os reenvia).
    case manter
    /// Gasto em reais: limpa os três (o `PUT` manda `null` nas três chaves).
    case reais
    /// Gasto em outra moeda (ISO 4217), com o valor nela e a cotação usada.
    case definir(moeda: String, valor: Decimal, cotacao: Decimal)

    func aplicar(em gasto: GastosDia) {
        switch self {
        case .manter:
            return
        case .reais:
            gasto.moedaOriginal = nil
            gasto.valorOriginal = nil
            gasto.cotacao = nil
        case let .definir(moeda, valor, cotacao):
            gasto.moedaOriginal = moeda
            gasto.valorOriginal = valor
            gasto.cotacao = cotacao
        }
    }
}

nonisolated struct GastoExtraidoResponse: Codable, Sendable {
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
}
