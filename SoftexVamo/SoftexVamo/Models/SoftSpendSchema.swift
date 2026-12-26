//
//  SoftSpendSchema.swift
//  SoftexVamo
//
//  Schema versionado do banco local (SwiftData).
//  Spec: docs/migracao-banco-local-ios.md
//

import Foundation
import SwiftData

// MARK: - V1 (congelado)

/// V1 = o schema que a `main` gravava em `softspend_v1.sqlite` até o V2.
///
/// **Congelado**: as classes abaixo são cópias fiéis só das propriedades
/// armazenadas dos 7 modelos como estavam no V1 (sem `@Transient`, sem
/// `init(from:)`, sem regra). Não mexa nelas — qualquer diferença muda o
/// checksum, o banco dos aparelhos deixa de ser reconhecido como V1 e cai na
/// quarentena (o que não subiu fica só no backup).
///
/// O nome da entidade no banco é o nome curto da classe (`CicloSoftex`, não
/// `SoftSpendSchemaV1.CicloSoftex`), por isso as cópias aninhadas casam com as
/// tabelas que já existem. As cópias são `nonisolated` (inclusive o
/// `UserModel`, que vivo não é): isolamento não entra no schema.
nonisolated enum SoftSpendSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            CicloSoftex.self,
            DiaSoftex.self,
            GastosDia.self,
            UserModel.self,
            CartaoOpenFinance.self,
            FaturaCartao.self,
            TransacaoCartao.self,
        ]
    }

    @Model
    nonisolated final class CicloSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var userId: String
        var valor_total: Decimal
        var gasto_total: Decimal
        var periodo: String
        var diaria: Decimal
        var titulo: String

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV1.DiaSoftex.ciclo)
        var dias: [SoftSpendSchemaV1.DiaSoftex]?

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?

        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            userId: String = "",
            valor_total: Decimal,
            gasto_total: Decimal,
            periodo: String,
            diaria: Decimal,
            titulo: String,
            dias: [SoftSpendSchemaV1.DiaSoftex]? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.userId = userId
            self.valor_total = valor_total
            self.gasto_total = gasto_total
            self.periodo = periodo
            self.diaria = diaria
            self.titulo = titulo
            self.dias = dias
        }
    }

    @Model
    nonisolated final class DiaSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var ciclo: SoftSpendSchemaV1.CicloSoftex?
        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV1.GastosDia.dia)
        var gastos: [SoftSpendSchemaV1.GastosDia]
        var data: Date
        var saldo: Decimal

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            data: Date,
            saldo: Decimal,
            gastos: [SoftSpendSchemaV1.GastosDia] = []
        ) {
            self.id = id
            self.clientId = clientId
            self.data = data
            self.saldo = saldo
            self.gastos = gastos
        }
    }

    @Model
    nonisolated final class GastosDia {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var dia: SoftSpendSchemaV1.DiaSoftex?
        var valor: Decimal
        var titulo: String
        var categoria: Categoria
        var comprovanteUrl: String?
        var comprovanteDataCriptografado: Data?
        var comprovanteParaRemover: Bool = false
        var comprovanteMime: String = "image/jpeg"

        var syncStatusRaw: String = SyncStatus.pending.rawValue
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

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            valor: Decimal,
            titulo: String,
            categoria: Categoria,
            dia: SoftSpendSchemaV1.DiaSoftex? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.valor = valor
            self.titulo = titulo
            self.categoria = categoria
            self.dia = dia
        }
    }

    @Model
    nonisolated final class UserModel {
        var id: String
        var nome: String
        var username: String
        var email: String

        var syncStatus: SyncStatus = SyncStatus.synced
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now

        init(id: String, nome: String, username: String, email: String) {
            self.id = id
            self.nome = nome
            self.username = username
            self.email = email
        }
    }

    @Model
    nonisolated final class CartaoOpenFinance {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var conexaoBackendId: Int
        var accountId: String
        var institutionName: String?
        var name: String?
        var marketingName: String?
        var numberLast4: String?
        var currencyCode: String?
        var balance: Decimal?
        var creditLimit: Decimal?
        var availableCreditLimit: Decimal?
        var minimumPayment: Decimal?
        var balanceCloseDate: Date?
        var balanceDueDate: Date?
        var brand: String?
        var level: String?
        var status: String?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV1.FaturaCartao.cartao)
        var faturas: [SoftSpendSchemaV1.FaturaCartao]

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV1.TransacaoCartao.cartao)
        var transacoes: [SoftSpendSchemaV1.TransacaoCartao]

        init(backendId: Int, userId: String, conexaoBackendId: Int, accountId: String) {
            self.backendId = backendId
            self.userId = userId
            self.conexaoBackendId = conexaoBackendId
            self.accountId = accountId
            self.faturas = []
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class FaturaCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var billId: String
        var dueDate: Date?
        var closingDate: Date?
        var totalAmount: Decimal?
        var currencyCode: String?
        var minimumPaymentAmount: Decimal?
        var allowsInstallments: Bool?
        var cartao: SoftSpendSchemaV1.CartaoOpenFinance?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .nullify, inverse: \SoftSpendSchemaV1.TransacaoCartao.fatura)
        var transacoes: [SoftSpendSchemaV1.TransacaoCartao]

        init(backendId: Int, userId: String, billId: String) {
            self.backendId = backendId
            self.userId = userId
            self.billId = billId
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class TransacaoCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var transactionId: String
        var descricao: String?
        var descricaoRaw: String?
        var merchantName: String?
        var amount: Decimal?
        var amountInAccountCurrency: Decimal?
        var currencyCode: String?
        var date: Date?
        var category: String?
        var status: String?
        var type: String?
        var providerCode: String?
        var providerId: String?
        var cartao: SoftSpendSchemaV1.CartaoOpenFinance?
        var fatura: SoftSpendSchemaV1.FaturaCartao?
        var matchBackendId: Int?
        var matchGastoBackendId: Int?
        var matchStatusRaw: String?
        var matchScore: Int?
        var matchConfirmedByUser: Bool = false
        var matchMethod: String?
        var atualizadoEm: Date = Date.now

        init(backendId: Int, userId: String, transactionId: String) {
            self.backendId = backendId
            self.userId = userId
            self.transactionId = transactionId
        }
    }
}

// MARK: - V2 (congelado)

/// V2 = o schema da viagem em outra moeda (06/12/2026). Mudança em relação ao
/// V1 (só aditiva, stage `.lightweight`):
///
/// - `CicloSoftex.moeda: String = "BRL"` — viagens antigas viram BRL.
/// - `GastosDia.moedaOriginal: String?`, `valorOriginal: Decimal?` e
///   `cotacao: Decimal?` — `nil` nos gastos antigos.
///
/// **Congelado** desde o V3, como o V1: cópias fiéis só das propriedades
/// armazenadas dos 7 modelos como estavam no V2, nome de entidade curto (o do
/// banco), `nonisolated`. Não mexa nelas — qualquer diferença muda o checksum
/// e o banco dos aparelhos no V2 cai na quarentena.
nonisolated enum SoftSpendSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            CicloSoftex.self,
            DiaSoftex.self,
            GastosDia.self,
            UserModel.self,
            CartaoOpenFinance.self,
            FaturaCartao.self,
            TransacaoCartao.self,
        ]
    }

    @Model
    nonisolated final class CicloSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var userId: String
        var valor_total: Decimal
        var gasto_total: Decimal
        var periodo: String
        var diaria: Decimal
        var titulo: String
        var moeda: String = "BRL"

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV2.DiaSoftex.ciclo)
        var dias: [SoftSpendSchemaV2.DiaSoftex]?

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?

        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            userId: String = "",
            valor_total: Decimal,
            gasto_total: Decimal,
            periodo: String,
            diaria: Decimal,
            titulo: String,
            dias: [SoftSpendSchemaV2.DiaSoftex]? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.userId = userId
            self.valor_total = valor_total
            self.gasto_total = gasto_total
            self.periodo = periodo
            self.diaria = diaria
            self.titulo = titulo
            self.dias = dias
        }
    }

    @Model
    nonisolated final class DiaSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var ciclo: SoftSpendSchemaV2.CicloSoftex?
        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV2.GastosDia.dia)
        var gastos: [SoftSpendSchemaV2.GastosDia]
        var data: Date
        var saldo: Decimal

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            data: Date,
            saldo: Decimal,
            gastos: [SoftSpendSchemaV2.GastosDia] = []
        ) {
            self.id = id
            self.clientId = clientId
            self.data = data
            self.saldo = saldo
            self.gastos = gastos
        }
    }

    @Model
    nonisolated final class GastosDia {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var dia: SoftSpendSchemaV2.DiaSoftex?
        var valor: Decimal
        var moedaOriginal: String? = nil
        var valorOriginal: Decimal? = nil
        var cotacao: Decimal? = nil
        var titulo: String
        var categoria: Categoria
        var comprovanteUrl: String?
        var comprovanteDataCriptografado: Data?
        var comprovanteParaRemover: Bool = false
        var comprovanteMime: String = "image/jpeg"

        var syncStatusRaw: String = SyncStatus.pending.rawValue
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

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            valor: Decimal,
            titulo: String,
            categoria: Categoria,
            dia: SoftSpendSchemaV2.DiaSoftex? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.valor = valor
            self.titulo = titulo
            self.categoria = categoria
            self.dia = dia
        }
    }

    @Model
    nonisolated final class UserModel {
        var id: String
        var nome: String
        var username: String
        var email: String

        var syncStatus: SyncStatus = SyncStatus.synced
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now

        init(id: String, nome: String, username: String, email: String) {
            self.id = id
            self.nome = nome
            self.username = username
            self.email = email
        }
    }

    @Model
    nonisolated final class CartaoOpenFinance {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var conexaoBackendId: Int
        var accountId: String
        var institutionName: String?
        var name: String?
        var marketingName: String?
        var numberLast4: String?
        var currencyCode: String?
        var balance: Decimal?
        var creditLimit: Decimal?
        var availableCreditLimit: Decimal?
        var minimumPayment: Decimal?
        var balanceCloseDate: Date?
        var balanceDueDate: Date?
        var brand: String?
        var level: String?
        var status: String?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV2.FaturaCartao.cartao)
        var faturas: [SoftSpendSchemaV2.FaturaCartao]

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV2.TransacaoCartao.cartao)
        var transacoes: [SoftSpendSchemaV2.TransacaoCartao]

        init(backendId: Int, userId: String, conexaoBackendId: Int, accountId: String) {
            self.backendId = backendId
            self.userId = userId
            self.conexaoBackendId = conexaoBackendId
            self.accountId = accountId
            self.faturas = []
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class FaturaCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var billId: String
        var dueDate: Date?
        var closingDate: Date?
        var totalAmount: Decimal?
        var currencyCode: String?
        var minimumPaymentAmount: Decimal?
        var allowsInstallments: Bool?
        var cartao: SoftSpendSchemaV2.CartaoOpenFinance?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .nullify, inverse: \SoftSpendSchemaV2.TransacaoCartao.fatura)
        var transacoes: [SoftSpendSchemaV2.TransacaoCartao]

        init(backendId: Int, userId: String, billId: String) {
            self.backendId = backendId
            self.userId = userId
            self.billId = billId
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class TransacaoCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var transactionId: String
        var descricao: String?
        var descricaoRaw: String?
        var merchantName: String?
        var amount: Decimal?
        var amountInAccountCurrency: Decimal?
        var currencyCode: String?
        var date: Date?
        var category: String?
        var status: String?
        var type: String?
        var providerCode: String?
        var providerId: String?
        var cartao: SoftSpendSchemaV2.CartaoOpenFinance?
        var fatura: SoftSpendSchemaV2.FaturaCartao?
        var matchBackendId: Int?
        var matchGastoBackendId: Int?
        var matchStatusRaw: String?
        var matchScore: Int?
        var matchConfirmedByUser: Bool = false
        var matchMethod: String?
        var atualizadoEm: Date = Date.now

        init(backendId: Int, userId: String, transactionId: String) {
            self.backendId = backendId
            self.userId = userId
            self.transactionId = transactionId
        }
    }
}

// MARK: - V3 (congelado)

/// V3 = o dia da viagem como data de calendário (13/12/2026,
/// `docs/fuso-horario.md`). Mudança em relação ao V2 (stage `.lightweight`):
///
/// - `DiaSoftex.dataLocal: String = ""` — `"yyyy-MM-dd"`. Os dias antigos são
///   preenchidos logo depois de abrir (`BancoLocal.migrarDias` →
///   `DiaSoftex.preencherDataLocal`), sem mudar o dia que a pessoa vê.
/// - `DiaSoftex.data` (o instante antigo) continua no banco, privado na
///   classe viva, só para a migração ler.
///
/// **Congelado** desde o V4, como o V1 e o V2: cópias fiéis só das
/// propriedades armazenadas dos 7 modelos como estavam no V3, nome de
/// entidade curto (o do banco), `nonisolated`. Não mexa nelas — qualquer
/// diferença muda o checksum e o banco dos aparelhos no V3 cai na quarentena.
nonisolated enum SoftSpendSchemaV3: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            CicloSoftex.self,
            DiaSoftex.self,
            GastosDia.self,
            UserModel.self,
            CartaoOpenFinance.self,
            FaturaCartao.self,
            TransacaoCartao.self,
        ]
    }

    @Model
    nonisolated final class CicloSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var userId: String
        var valor_total: Decimal
        var gasto_total: Decimal
        var periodo: String
        var diaria: Decimal
        var titulo: String
        var moeda: String = "BRL"

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV3.DiaSoftex.ciclo)
        var dias: [SoftSpendSchemaV3.DiaSoftex]?

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?

        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            userId: String = "",
            valor_total: Decimal,
            gasto_total: Decimal,
            periodo: String,
            diaria: Decimal,
            titulo: String,
            dias: [SoftSpendSchemaV3.DiaSoftex]? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.userId = userId
            self.valor_total = valor_total
            self.gasto_total = gasto_total
            self.periodo = periodo
            self.diaria = diaria
            self.titulo = titulo
            self.dias = dias
        }
    }

    @Model
    nonisolated final class DiaSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var ciclo: SoftSpendSchemaV3.CicloSoftex?
        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV3.GastosDia.dia)
        var gastos: [SoftSpendSchemaV3.GastosDia]
        var data: Date
        var dataLocal: String = ""
        var saldo: Decimal

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            data: Date,
            dataLocal: String,
            saldo: Decimal,
            gastos: [SoftSpendSchemaV3.GastosDia] = []
        ) {
            self.id = id
            self.clientId = clientId
            self.data = data
            self.dataLocal = dataLocal
            self.saldo = saldo
            self.gastos = gastos
        }
    }

    @Model
    nonisolated final class GastosDia {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var dia: SoftSpendSchemaV3.DiaSoftex?
        var valor: Decimal
        var moedaOriginal: String? = nil
        var valorOriginal: Decimal? = nil
        var cotacao: Decimal? = nil
        var titulo: String
        var categoria: Categoria
        var comprovanteUrl: String?
        var comprovanteDataCriptografado: Data?
        var comprovanteParaRemover: Bool = false
        var comprovanteMime: String = "image/jpeg"

        var syncStatusRaw: String = SyncStatus.pending.rawValue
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

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            valor: Decimal,
            titulo: String,
            categoria: Categoria,
            dia: SoftSpendSchemaV3.DiaSoftex? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.valor = valor
            self.titulo = titulo
            self.categoria = categoria
            self.dia = dia
        }
    }

    @Model
    nonisolated final class UserModel {
        var id: String
        var nome: String
        var username: String
        var email: String

        var syncStatus: SyncStatus = SyncStatus.synced
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now

        init(id: String, nome: String, username: String, email: String) {
            self.id = id
            self.nome = nome
            self.username = username
            self.email = email
        }
    }

    @Model
    nonisolated final class CartaoOpenFinance {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var conexaoBackendId: Int
        var accountId: String
        var institutionName: String?
        var name: String?
        var marketingName: String?
        var numberLast4: String?
        var currencyCode: String?
        var balance: Decimal?
        var creditLimit: Decimal?
        var availableCreditLimit: Decimal?
        var minimumPayment: Decimal?
        var balanceCloseDate: Date?
        var balanceDueDate: Date?
        var brand: String?
        var level: String?
        var status: String?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV3.FaturaCartao.cartao)
        var faturas: [SoftSpendSchemaV3.FaturaCartao]

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV3.TransacaoCartao.cartao)
        var transacoes: [SoftSpendSchemaV3.TransacaoCartao]

        init(backendId: Int, userId: String, conexaoBackendId: Int, accountId: String) {
            self.backendId = backendId
            self.userId = userId
            self.conexaoBackendId = conexaoBackendId
            self.accountId = accountId
            self.faturas = []
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class FaturaCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var billId: String
        var dueDate: Date?
        var closingDate: Date?
        var totalAmount: Decimal?
        var currencyCode: String?
        var minimumPaymentAmount: Decimal?
        var allowsInstallments: Bool?
        var cartao: SoftSpendSchemaV3.CartaoOpenFinance?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .nullify, inverse: \SoftSpendSchemaV3.TransacaoCartao.fatura)
        var transacoes: [SoftSpendSchemaV3.TransacaoCartao]

        init(backendId: Int, userId: String, billId: String) {
            self.backendId = backendId
            self.userId = userId
            self.billId = billId
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class TransacaoCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var transactionId: String
        var descricao: String?
        var descricaoRaw: String?
        var merchantName: String?
        var amount: Decimal?
        var amountInAccountCurrency: Decimal?
        var currencyCode: String?
        var date: Date?
        var category: String?
        var status: String?
        var type: String?
        var providerCode: String?
        var providerId: String?
        var cartao: SoftSpendSchemaV3.CartaoOpenFinance?
        var fatura: SoftSpendSchemaV3.FaturaCartao?
        var matchBackendId: Int?
        var matchGastoBackendId: Int?
        var matchStatusRaw: String?
        var matchScore: Int?
        var matchConfirmedByUser: Bool = false
        var matchMethod: String?
        var atualizadoEm: Date = Date.now

        init(backendId: Int, userId: String, transactionId: String) {
            self.backendId = backendId
            self.userId = userId
            self.transactionId = transactionId
        }
    }
}

// MARK: - V4 (congelado)

/// V4 = a divisão da viagem (18/12/2026). Mudança em relação ao V3 (só
/// aditiva, stage `.lightweight`):
///
/// - `CicloSoftex.participantesJSON: String?` — o JSON de
///   `ciclos.participantes` do servidor; `nil` nas viagens antigas.
/// - `GastosDia.divisaoJSON: String?` — o JSON de `gastos.divisao`; `nil`
///   nos gastos antigos.
///
/// **Congelado** desde o V5, como o V1, o V2 e o V3: cópias fiéis só das
/// propriedades armazenadas dos 7 modelos como estavam no V4, nome de
/// entidade curto (o do banco), `nonisolated`. Não mexa nelas — qualquer
/// diferença muda o checksum e o banco dos aparelhos no V4 cai na quarentena.
nonisolated enum SoftSpendSchemaV4: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            CicloSoftex.self,
            DiaSoftex.self,
            GastosDia.self,
            UserModel.self,
            CartaoOpenFinance.self,
            FaturaCartao.self,
            TransacaoCartao.self,
        ]
    }

    @Model
    nonisolated final class CicloSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var userId: String
        var valor_total: Decimal
        var gasto_total: Decimal
        var periodo: String
        var diaria: Decimal
        var titulo: String
        var moeda: String = "BRL"
        var participantesJSON: String? = nil

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV4.DiaSoftex.ciclo)
        var dias: [SoftSpendSchemaV4.DiaSoftex]?

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?

        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            userId: String = "",
            valor_total: Decimal,
            gasto_total: Decimal,
            periodo: String,
            diaria: Decimal,
            titulo: String,
            dias: [SoftSpendSchemaV4.DiaSoftex]? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.userId = userId
            self.valor_total = valor_total
            self.gasto_total = gasto_total
            self.periodo = periodo
            self.diaria = diaria
            self.titulo = titulo
            self.dias = dias
        }
    }

    @Model
    nonisolated final class DiaSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var ciclo: SoftSpendSchemaV4.CicloSoftex?
        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV4.GastosDia.dia)
        var gastos: [SoftSpendSchemaV4.GastosDia]
        var data: Date
        var dataLocal: String = ""
        var saldo: Decimal

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            data: Date,
            dataLocal: String,
            saldo: Decimal,
            gastos: [SoftSpendSchemaV4.GastosDia] = []
        ) {
            self.id = id
            self.clientId = clientId
            self.data = data
            self.dataLocal = dataLocal
            self.saldo = saldo
            self.gastos = gastos
        }
    }

    @Model
    nonisolated final class GastosDia {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var dia: SoftSpendSchemaV4.DiaSoftex?
        var valor: Decimal
        var moedaOriginal: String? = nil
        var valorOriginal: Decimal? = nil
        var cotacao: Decimal? = nil
        var divisaoJSON: String? = nil
        var titulo: String
        var categoria: Categoria
        var comprovanteUrl: String?
        var comprovanteDataCriptografado: Data?
        var comprovanteParaRemover: Bool = false
        var comprovanteMime: String = "image/jpeg"

        var syncStatusRaw: String = SyncStatus.pending.rawValue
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

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            valor: Decimal,
            titulo: String,
            categoria: Categoria,
            dia: SoftSpendSchemaV4.DiaSoftex? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.valor = valor
            self.titulo = titulo
            self.categoria = categoria
            self.dia = dia
        }
    }

    @Model
    nonisolated final class UserModel {
        var id: String
        var nome: String
        var username: String
        var email: String

        var syncStatus: SyncStatus = SyncStatus.synced
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now

        init(id: String, nome: String, username: String, email: String) {
            self.id = id
            self.nome = nome
            self.username = username
            self.email = email
        }
    }

    @Model
    nonisolated final class CartaoOpenFinance {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var conexaoBackendId: Int
        var accountId: String
        var institutionName: String?
        var name: String?
        var marketingName: String?
        var numberLast4: String?
        var currencyCode: String?
        var balance: Decimal?
        var creditLimit: Decimal?
        var availableCreditLimit: Decimal?
        var minimumPayment: Decimal?
        var balanceCloseDate: Date?
        var balanceDueDate: Date?
        var brand: String?
        var level: String?
        var status: String?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV4.FaturaCartao.cartao)
        var faturas: [SoftSpendSchemaV4.FaturaCartao]

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV4.TransacaoCartao.cartao)
        var transacoes: [SoftSpendSchemaV4.TransacaoCartao]

        init(backendId: Int, userId: String, conexaoBackendId: Int, accountId: String) {
            self.backendId = backendId
            self.userId = userId
            self.conexaoBackendId = conexaoBackendId
            self.accountId = accountId
            self.faturas = []
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class FaturaCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var billId: String
        var dueDate: Date?
        var closingDate: Date?
        var totalAmount: Decimal?
        var currencyCode: String?
        var minimumPaymentAmount: Decimal?
        var allowsInstallments: Bool?
        var cartao: SoftSpendSchemaV4.CartaoOpenFinance?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .nullify, inverse: \SoftSpendSchemaV4.TransacaoCartao.fatura)
        var transacoes: [SoftSpendSchemaV4.TransacaoCartao]

        init(backendId: Int, userId: String, billId: String) {
            self.backendId = backendId
            self.userId = userId
            self.billId = billId
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class TransacaoCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var transactionId: String
        var descricao: String?
        var descricaoRaw: String?
        var merchantName: String?
        var amount: Decimal?
        var amountInAccountCurrency: Decimal?
        var currencyCode: String?
        var date: Date?
        var category: String?
        var status: String?
        var type: String?
        var providerCode: String?
        var providerId: String?
        var cartao: SoftSpendSchemaV4.CartaoOpenFinance?
        var fatura: SoftSpendSchemaV4.FaturaCartao?
        var matchBackendId: Int?
        var matchGastoBackendId: Int?
        var matchStatusRaw: String?
        var matchScore: Int?
        var matchConfirmedByUser: Bool = false
        var matchMethod: String?
        var atualizadoEm: Date = Date.now

        init(backendId: Int, userId: String, transactionId: String) {
            self.backendId = backendId
            self.userId = userId
            self.transactionId = transactionId
        }
    }
}

// MARK: - V5 (congelado)

/// V5 = quem pagou o gasto (`docs/quem-pagou.md` do servidor). Mudança em
/// relação ao V4 (só aditiva, stage `.lightweight`):
///
/// - `GastosDia.pagoPor: String?` — `PROPRIO`, `EMPRESA` ou `ADIANTAMENTO`
///   (`QuemPagou`); `nil` = "não informado", inclusive nos gastos antigos.
/// - `GastosDia.pagoPorMexido: Bool = false` — a pessoa mexeu na marca e o
///   `PUT` ainda não a levou; `false` nos gastos antigos.
///
/// **Congelado** desde o V6, como os anteriores: cópias fiéis só das
/// propriedades armazenadas dos 7 modelos como estavam no V5, nome de
/// entidade curto (o do banco), `nonisolated`. Não mexa nelas — qualquer
/// diferença muda o checksum e o banco dos aparelhos no V5 cai na quarentena.
nonisolated enum SoftSpendSchemaV5: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(5, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            CicloSoftex.self,
            DiaSoftex.self,
            GastosDia.self,
            UserModel.self,
            CartaoOpenFinance.self,
            FaturaCartao.self,
            TransacaoCartao.self,
        ]
    }

    @Model
    nonisolated final class CicloSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var userId: String
        var valor_total: Decimal
        var gasto_total: Decimal
        var periodo: String
        var diaria: Decimal
        var titulo: String
        var moeda: String = "BRL"
        var participantesJSON: String? = nil

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV5.DiaSoftex.ciclo)
        var dias: [SoftSpendSchemaV5.DiaSoftex]?

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?

        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            userId: String = "",
            valor_total: Decimal,
            gasto_total: Decimal,
            periodo: String,
            diaria: Decimal,
            titulo: String,
            dias: [SoftSpendSchemaV5.DiaSoftex]? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.userId = userId
            self.valor_total = valor_total
            self.gasto_total = gasto_total
            self.periodo = periodo
            self.diaria = diaria
            self.titulo = titulo
            self.dias = dias
        }
    }

    @Model
    nonisolated final class DiaSoftex {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var ciclo: SoftSpendSchemaV5.CicloSoftex?
        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV5.GastosDia.dia)
        var gastos: [SoftSpendSchemaV5.GastosDia]
        var data: Date
        var dataLocal: String = ""
        var saldo: Decimal

        var syncStatusRaw: String = SyncStatus.pending.rawValue
        var syncError: String?
        var tentativas: Int = 0
        var proximaTentativaEm: Date?
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now
        var deletadoEm: Date?

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            data: Date,
            dataLocal: String,
            saldo: Decimal,
            gastos: [SoftSpendSchemaV5.GastosDia] = []
        ) {
            self.id = id
            self.clientId = clientId
            self.data = data
            self.dataLocal = dataLocal
            self.saldo = saldo
            self.gastos = gastos
        }
    }

    @Model
    nonisolated final class GastosDia {
        @Attribute(.unique) var id: UUID

        var clientId: String
        var backendId: Int?
        var dia: SoftSpendSchemaV5.DiaSoftex?
        var valor: Decimal
        var moedaOriginal: String? = nil
        var valorOriginal: Decimal? = nil
        var cotacao: Decimal? = nil
        var divisaoJSON: String? = nil
        var pagoPor: String? = nil
        var pagoPorMexido: Bool = false
        var titulo: String
        var categoria: Categoria
        var comprovanteUrl: String?
        var comprovanteDataCriptografado: Data?
        var comprovanteParaRemover: Bool = false
        var comprovanteMime: String = "image/jpeg"

        var syncStatusRaw: String = SyncStatus.pending.rawValue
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

        init(
            id: UUID = UUID(),
            clientId: String = UUID().uuidString,
            valor: Decimal,
            titulo: String,
            categoria: Categoria,
            dia: SoftSpendSchemaV5.DiaSoftex? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.valor = valor
            self.titulo = titulo
            self.categoria = categoria
            self.dia = dia
        }
    }

    @Model
    nonisolated final class UserModel {
        var id: String
        var nome: String
        var username: String
        var email: String

        var syncStatus: SyncStatus = SyncStatus.synced
        var criadoEm: Date = Date.now
        var atualizadoEm: Date = Date.now

        init(id: String, nome: String, username: String, email: String) {
            self.id = id
            self.nome = nome
            self.username = username
            self.email = email
        }
    }

    @Model
    nonisolated final class CartaoOpenFinance {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var conexaoBackendId: Int
        var accountId: String
        var institutionName: String?
        var name: String?
        var marketingName: String?
        var numberLast4: String?
        var currencyCode: String?
        var balance: Decimal?
        var creditLimit: Decimal?
        var availableCreditLimit: Decimal?
        var minimumPayment: Decimal?
        var balanceCloseDate: Date?
        var balanceDueDate: Date?
        var brand: String?
        var level: String?
        var status: String?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV5.FaturaCartao.cartao)
        var faturas: [SoftSpendSchemaV5.FaturaCartao]

        @Relationship(deleteRule: .cascade, inverse: \SoftSpendSchemaV5.TransacaoCartao.cartao)
        var transacoes: [SoftSpendSchemaV5.TransacaoCartao]

        init(backendId: Int, userId: String, conexaoBackendId: Int, accountId: String) {
            self.backendId = backendId
            self.userId = userId
            self.conexaoBackendId = conexaoBackendId
            self.accountId = accountId
            self.faturas = []
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class FaturaCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var billId: String
        var dueDate: Date?
        var closingDate: Date?
        var totalAmount: Decimal?
        var currencyCode: String?
        var minimumPaymentAmount: Decimal?
        var allowsInstallments: Bool?
        var cartao: SoftSpendSchemaV5.CartaoOpenFinance?
        var atualizadoEm: Date = Date.now

        @Relationship(deleteRule: .nullify, inverse: \SoftSpendSchemaV5.TransacaoCartao.fatura)
        var transacoes: [SoftSpendSchemaV5.TransacaoCartao]

        init(backendId: Int, userId: String, billId: String) {
            self.backendId = backendId
            self.userId = userId
            self.billId = billId
            self.transacoes = []
        }
    }

    @Model
    nonisolated final class TransacaoCartao {
        @Attribute(.unique) var backendId: Int
        var userId: String
        var transactionId: String
        var descricao: String?
        var descricaoRaw: String?
        var merchantName: String?
        var amount: Decimal?
        var amountInAccountCurrency: Decimal?
        var currencyCode: String?
        var date: Date?
        var category: String?
        var status: String?
        var type: String?
        var providerCode: String?
        var providerId: String?
        var cartao: SoftSpendSchemaV5.CartaoOpenFinance?
        var fatura: SoftSpendSchemaV5.FaturaCartao?
        var matchBackendId: Int?
        var matchGastoBackendId: Int?
        var matchStatusRaw: String?
        var matchScore: Int?
        var matchConfirmedByUser: Bool = false
        var matchMethod: String?
        var atualizadoEm: Date = Date.now

        init(backendId: Int, userId: String, transactionId: String) {
            self.backendId = backendId
            self.userId = userId
            self.transactionId = transactionId
        }
    }
}

// MARK: - V6 (atual)

/// V6 = as classes vivas. Mudança em relação ao V5 (só aditiva, stage
/// `.lightweight`): a viagem compartilhada (`docs/viagem-compartilhada.md` do
/// servidor).
///
/// - `CicloSoftex.papel: String = "dono"` — `dono` ou `convidado`, de quem
///   está logado; as viagens antigas são todas do dono.
/// - `CicloSoftex.membrosJSON: String?` — o JSON de `membros` (quem está na
///   viagem compartilhada), só leitura; `nil` nas viagens antigas. Campo
///   próprio: nunca o `participantesJSON`, que é o grupo "Dividir com
///   amigos" do aparelho.
/// - `GastosDia.lancadoPor: String?` — id da conta que lançou o gasto
///   (`lancado_por`); `nil` nos gastos antigos (vale como do dono).
///
/// A próxima mudança de modelo repete o passo: congelar o V6 em cópias
/// aninhadas aqui, criar o V7 apontando para as classes vivas e um stage
/// V6 → V7 (docs/migracao-banco-local-ios.md §5).
nonisolated enum SoftSpendSchemaV6: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(6, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            CicloSoftex.self,
            DiaSoftex.self,
            GastosDia.self,
            UserModel.self,
            CartaoOpenFinance.self,
            FaturaCartao.self,
            TransacaoCartao.self,
        ]
    }
}

/// Plano de migração do banco local: V1 → V2 → V3 → V4 → V5 → V6, todos leves
/// (só campos novos com default ou opcionais). O preenchimento do dia do V3
/// roda logo depois de abrir (`BancoLocal.migrarDias`).
nonisolated enum SoftSpendMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [
            SoftSpendSchemaV1.self, SoftSpendSchemaV2.self, SoftSpendSchemaV3.self,
            SoftSpendSchemaV4.self, SoftSpendSchemaV5.self, SoftSpendSchemaV6.self,
        ]
    }

    static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: SoftSpendSchemaV1.self, toVersion: SoftSpendSchemaV2.self),
            .lightweight(fromVersion: SoftSpendSchemaV2.self, toVersion: SoftSpendSchemaV3.self),
            .lightweight(fromVersion: SoftSpendSchemaV3.self, toVersion: SoftSpendSchemaV4.self),
            .lightweight(fromVersion: SoftSpendSchemaV4.self, toVersion: SoftSpendSchemaV5.self),
            .lightweight(fromVersion: SoftSpendSchemaV5.self, toVersion: SoftSpendSchemaV6.self),
        ]
    }
}
