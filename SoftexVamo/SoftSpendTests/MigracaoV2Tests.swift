import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Primeira versão nova do banco local (docs/migracao-banco-local-ios.md §5):
/// um banco gravado só com o `SoftSpendSchemaV1` congelado abre com o schema
/// atual e o `SoftSpendMigrationPlan` sem perder o que ainda não subiu, e as
/// cópias congeladas do V1 são fiéis às do V2 (fora os campos da moeda). O
/// V2 → V3 está em `MigracaoV3Tests`.
@MainActor
struct MigracaoV2Tests {
    /// Banco num diretório temporário próprio, com o mesmo nome de arquivo do app.
    private func pastaTemporaria() throws -> URL {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("migracao-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        return pasta
    }

    /// Cria o banco só com o V1, grava 1 ciclo, 1 dia e 1 gasto `pending` e
    /// fecha (o container e o contexto saem de escopo dentro do pool).
    private func gravarComV1(em url: URL, cicloClientId: String, diaClientId: String,
                             gastoClientId: String, valor: Decimal) throws {
        try autoreleasepool {
            let schema = Schema(versionedSchema: SoftSpendSchemaV1.self)
            let config = ModelConfiguration("migracao-v1", schema: schema, url: url,
                                            allowsSave: true, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let ctx = ModelContext(container)

            let ciclo = SoftSpendSchemaV1.CicloSoftex(
                clientId: cicloClientId, userId: "u1", valor_total: 700, gasto_total: valor,
                periodo: "13/11 - 19/11", diaria: 100, titulo: "Lisboa")
            ctx.insert(ciclo)
            let dia = SoftSpendSchemaV1.DiaSoftex(clientId: diaClientId, data: .now, saldo: 100 - valor)
            dia.ciclo = ciclo
            ctx.insert(dia)
            let gasto = SoftSpendSchemaV1.GastosDia(clientId: gastoClientId, valor: valor,
                                                    titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
            ctx.insert(gasto)
            try ctx.save()
        }
    }

    /// O caminho real de um aparelho ainda no V1: abre com o schema atual
    /// (V1 → V2 → V3 → V4) e a migração do dia, como o `BancoLocal` faz.
    @Test func bancoV1AbreNoAtualSemPerderPendentes() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("softspend_v1.sqlite")

        let cicloClientId = UUID().uuidString
        let diaClientId = UUID().uuidString
        let gastoClientId = UUID().uuidString
        let valor = Decimal(string: "42.37")!

        try gravarComV1(em: url, cicloClientId: cicloClientId, diaClientId: diaClientId,
                        gastoClientId: gastoClientId, valor: valor)

        let schema = Schema(versionedSchema: SoftSpendSchemaV6.self)
        let config = ModelConfiguration("migracao-v2", schema: schema, url: url,
                                        allowsSave: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self,
                                           configurations: [config])
        BancoLocal.migrarDias(container, fusoDoAparelho: TimeZone.current)
        let ctx = ModelContext(container)

        let ciclos = try ctx.fetch(FetchDescriptor<CicloSoftex>())
        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        try #require(ciclos.count == 1)
        try #require(dias.count == 1)
        try #require(gastos.count == 1)

        let ciclo = ciclos[0], dia = dias[0], gasto = gastos[0]

        #expect(ciclo.clientId == cicloClientId)
        #expect(ciclo.syncStatusRaw == SyncStatus.pending.rawValue)
        #expect(ciclo.gasto_total == valor)
        #expect(ciclo.moeda == "BRL")

        #expect(dia.clientId == diaClientId)
        #expect(dia.syncStatusRaw == SyncStatus.pending.rawValue)
        #expect(dia.ciclo?.clientId == cicloClientId)
        #expect(!dia.dataLocal.isEmpty)

        #expect(gasto.clientId == gastoClientId)
        #expect(gasto.valor == valor)
        #expect(gasto.syncStatusRaw == SyncStatus.pending.rawValue)
        #expect(gasto.dia?.clientId == diaClientId)
        #expect(gasto.cotacao == nil)
        #expect(gasto.moedaOriginal == nil)
        #expect(gasto.valorOriginal == nil)

        // O banco migrado continua gravável.
        gasto.moedaOriginal = "EUR"
        gasto.valorOriginal = 7
        gasto.cotacao = Decimal(string: "6.0529")!
        try ctx.save()
        let relido = try ModelContext(container).fetch(FetchDescriptor<GastosDia>())
        #expect(relido.first?.moedaOriginal == "EUR")
        #expect(relido.first?.cotacao == Decimal(string: "6.0529")!)
        #expect(relido.first?.divisaoJSON == nil)
    }

    @Test func instalacaoNovaAbreDiretoNoAtual() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("softspend_v1.sqlite")

        let schema = Schema(versionedSchema: SoftSpendSchemaV6.self)
        let config = ModelConfiguration("migracao-nova", schema: schema, url: url,
                                        allowsSave: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self,
                                           configurations: [config])
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: "u1", valor_total: 100, gasto_total: 0,
                                periodo: "01/12 - 02/12", diaria: 50, titulo: "Recife")
        ctx.insert(ciclo)
        try ctx.save()
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first?.moeda == "BRL")
    }

    @Test func planoTemV1AV6EmOrdem() {
        let versoes = SoftSpendMigrationPlan.schemas.map { $0.versionIdentifier }
        #expect(versoes == [Schema.Version(1, 0, 0), Schema.Version(2, 0, 0),
                            Schema.Version(3, 0, 0), Schema.Version(4, 0, 0),
                            Schema.Version(5, 0, 0), Schema.Version(6, 0, 0)])
        #expect(SoftSpendMigrationPlan.stages.count == 5)
    }

    /// As cópias aninhadas guardam as entidades com o nome curto (o do banco),
    /// não `SoftSpendSchemaV1.CicloSoftex`.
    @Test func entidadesDoV1TemONomeDoBanco() {
        let nomes = Set(Schema(versionedSchema: SoftSpendSchemaV1.self).entities.map(\.name))
        #expect(nomes == [
            "CicloSoftex", "DiaSoftex", "GastosDia", "UserModel",
            "CartaoOpenFinance", "FaturaCartao", "TransacaoCartao",
        ])
    }

    /// Cada campo armazenado do V1 congelado é igual ao da classe viva (tipo,
    /// opcional, único; relação com destino, regra de apagar e inverso), e o
    /// V2 só acrescenta os campos da moeda. Pega cópia infiel: um campo a
    /// menos, tipo trocado ou `.unique` esquecido no V1 mudaria o checksum e
    /// mandaria o banco dos aparelhos para a quarentena.
    @Test func v1CongeladoEFielAsClassesVivas() throws {
        let v1 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV1.self).entities.map { ($0.name, campos(de: $0)) })
        let v2 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV2.self).entities.map { ($0.name, campos(de: $0)) })

        let novosNoV2: [String: Set<String>] = [
            "CicloSoftex": ["moeda"],
            "GastosDia": ["moedaOriginal", "valorOriginal", "cotacao"],
        ]

        #expect(Set(v1.keys) == Set(v2.keys))
        for (entidade, camposV1) in v1 {
            let camposV2 = try #require(v2[entidade])
            let novos = novosNoV2[entidade] ?? []
            #expect(Set(camposV2.keys).subtracting(camposV1.keys) == novos, "campos novos em \(entidade)")
            #expect(Set(camposV1.keys).subtracting(camposV2.keys).isEmpty, "campo sumiu em \(entidade)")
            for (nome, descricao) in camposV1 {
                #expect(camposV2[nome] == descricao, "\(entidade).\(nome)")
            }
        }
    }

    private func campos(de entidade: Schema.Entity) -> [String: String] {
        var campos: [String: String] = [:]
        for atributo in entidade.attributes {
            campos[atributo.name] = "atributo \(atributo.valueType) opcional=\(atributo.isOptional) unico=\(atributo.isUnique)"
        }
        for relacao in entidade.relationships {
            campos[relacao.name] = "relação \(relacao.destination) \(relacao.deleteRule) "
                + "inverso=\(relacao.inverseName ?? "-") paraUm=\(relacao.isToOneRelationship) opcional=\(relacao.isOptional)"
        }
        return campos
    }
}
