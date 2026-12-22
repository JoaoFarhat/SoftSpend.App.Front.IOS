import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// V3 → V4 do banco local (docs/migracao-banco-local-ios.md §5): a divisão da
/// viagem (`CicloSoftex.participantesJSON`, `GastosDia.divisaoJSON`). Um
/// banco gravado com o `SoftSpendSchemaV3` congelado abre no V4 sem perder
/// nada do que ainda não subiu, os campos novos começam `nil`, e as cópias
/// congeladas do V3 são fiéis às classes vivas (fora os dois campos novos).
/// Molde do `MigracaoV2Tests`.
@MainActor
struct MigracaoV4Tests {
    private func pastaTemporaria() throws -> URL {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("migracao-v4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        return pasta
    }

    private struct IdsGravados {
        let ciclo = UUID().uuidString
        let diaEnviado = UUID().uuidString
        let diaPendente = UUID().uuidString
        let gasto = UUID().uuidString
    }

    private static let valor = Decimal(string: "42.37")!
    private static let cotacao = Decimal(string: "6.0529")!

    /// Grava com o V3 congelado: 1 viagem em euros, 2 dias (um já enviado,
    /// com `backendId`) e 1 gasto em euros `pending` no segundo; fecha o banco.
    private func gravarComV3(em url: URL, ids: IdsGravados) throws {
        try autoreleasepool {
            let schema = Schema(versionedSchema: SoftSpendSchemaV3.self)
            let config = ModelConfiguration("migracao-v3", schema: schema, url: url,
                                            allowsSave: true, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let ctx = ModelContext(container)

            let ciclo = SoftSpendSchemaV3.CicloSoftex(
                clientId: ids.ciclo, userId: "u1", valor_total: 700, gasto_total: Self.valor,
                periodo: "21/07 - 22/07", diaria: 350, titulo: "Lisboa")
            ciclo.moeda = "EUR"
            ciclo.backendId = 3
            ciclo.syncStatusRaw = SyncStatus.synced.rawValue
            ctx.insert(ciclo)

            let enviado = SoftSpendSchemaV3.DiaSoftex(
                clientId: ids.diaEnviado, data: DiaCivil.de("2026-07-21").meiaNoiteUTC,
                dataLocal: "2026-07-21", saldo: 350)
            enviado.backendId = 7
            enviado.syncStatusRaw = SyncStatus.synced.rawValue
            enviado.ciclo = ciclo
            ctx.insert(enviado)

            let pendente = SoftSpendSchemaV3.DiaSoftex(
                clientId: ids.diaPendente, data: DiaCivil.de("2026-07-22").meiaNoiteUTC,
                dataLocal: "2026-07-22", saldo: 350 - Self.valor)
            pendente.ciclo = ciclo
            ctx.insert(pendente)

            let gasto = SoftSpendSchemaV3.GastosDia(clientId: ids.gasto, valor: Self.valor,
                                                    titulo: "Almoço", categoria: .ALIMENTACAO, dia: pendente)
            gasto.moedaOriginal = "EUR"
            gasto.valorOriginal = 7
            gasto.cotacao = Self.cotacao
            gasto.tentativas = 2
            gasto.syncError = "Falha simulada"
            ctx.insert(gasto)
            try ctx.save()
        }
    }

    /// Abre com o schema atual (o V4 está congelado desde o V5): o banco do V3
    /// passa por V3 → V4 → V5 → V6, como no aparelho.
    private func abrirNoAtual(_ url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: SoftSpendSchemaV6.self)
        let config = ModelConfiguration("migracao-v4", schema: schema, url: url,
                                        allowsSave: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self,
                                  configurations: [config])
    }

    /// O caminho real de um aparelho no V3: abre no V4 (com a migração do dia,
    /// como o `BancoLocal` faz) e tudo continua igual.
    @Test func bancoV3AbreNoV4SemPerderPendentes() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("softspend_v1.sqlite")
        let ids = IdsGravados()
        try gravarComV3(em: url, ids: ids)

        let container = try abrirNoAtual(url)
        BancoLocal.migrarDias(container, fusoDoAparelho: TimeZone(identifier: "America/Sao_Paulo")!)
        let ctx = ModelContext(container)

        let ciclos = try ctx.fetch(FetchDescriptor<CicloSoftex>())
        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>(sortBy: [SortDescriptor(\.dataLocal)]))
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        try #require(ciclos.count == 1)
        try #require(dias.count == 2)
        try #require(gastos.count == 1)
        let ciclo = ciclos[0], gasto = gastos[0]

        #expect(ciclo.clientId == ids.ciclo)
        #expect(ciclo.backendId == 3)
        #expect(ciclo.syncStatus == .synced)
        #expect(ciclo.moeda == "EUR")
        #expect(ciclo.gasto_total == Self.valor)
        #expect(ciclo.participantesJSON == nil)
        #expect(ciclo.participantes == nil)

        // O dia continua o mesmo (a migração do V3 não acha nada a fazer).
        #expect(dias[0].clientId == ids.diaEnviado)
        #expect(dias[0].diaCivil == DiaCivil.de("2026-07-21"))
        #expect(dias[0].backendId == 7)
        #expect(dias[0].syncStatus == .synced)
        #expect(dias[1].clientId == ids.diaPendente)
        #expect(dias[1].diaCivil == DiaCivil.de("2026-07-22"))
        #expect(dias[1].syncStatus == .pending)
        #expect(dias[1].saldo == 350 - Self.valor)

        #expect(gasto.clientId == ids.gasto)
        #expect(gasto.valor == Self.valor)
        #expect(gasto.syncStatus == .pending)
        #expect(gasto.tentativas == 2)
        #expect(gasto.syncError == "Falha simulada")
        #expect(gasto.dia?.clientId == ids.diaPendente)
        #expect(gasto.moedaOriginal == "EUR")
        #expect(gasto.valorOriginal == 7)
        #expect(gasto.cotacao == Self.cotacao)
        #expect(gasto.divisaoJSON == nil)
        #expect(gasto.divisao == nil)

        // O banco migrado grava os campos novos.
        ciclo.definirParticipantes([Participante(id: "ana", nome: "Ana")])
        MudancaNaDivisao.definir(DivisaoDoGasto(pagoPor: "ana", modo: .igual, entre: ["eu", "ana"]))
            .aplicar(em: gasto)
        try ctx.save()
        let relido = ModelContext(container)
        #expect(try relido.fetch(FetchDescriptor<CicloSoftex>()).first?.participantes
                == [Participante(id: "ana", nome: "Ana")])
        #expect(try relido.fetch(FetchDescriptor<GastosDia>()).first?.divisao
                == DivisaoDoGasto(pagoPor: "ana", modo: .igual, entre: ["eu", "ana"]))
    }

    @Test func instalacaoNovaAbreDiretoNoAtual() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let container = try abrirNoAtual(pasta.appendingPathComponent("softspend_v1.sqlite"))
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: "u1", valor_total: 100, gasto_total: 0,
                                periodo: "01/12 - 02/12", diaria: 50, titulo: "Recife")
        ctx.insert(ciclo)
        try ctx.save()
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first?.participantesJSON == nil)
    }

    @Test func entidadesDoV3TemONomeDoBanco() {
        let nomes = Set(Schema(versionedSchema: SoftSpendSchemaV3.self).entities.map(\.name))
        #expect(nomes == [
            "CicloSoftex", "DiaSoftex", "GastosDia", "UserModel",
            "CartaoOpenFinance", "FaturaCartao", "TransacaoCartao",
        ])
    }

    /// O V3 congelado é igual ao V4 campo a campo, e o V4 só acrescenta os
    /// dois campos da divisão. Pega cópia infiel do V3 (mandaria o banco dos
    /// aparelhos no V3 para a quarentena). O V4 contra as classes vivas está
    /// em `MigracaoV5Tests`.
    @Test func v3CongeladoEFielAsClassesVivas() throws {
        let v3 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV3.self).entities.map { ($0.name, campos(de: $0)) })
        let v4 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV4.self).entities.map { ($0.name, campos(de: $0)) })

        let novosNoV4: [String: Set<String>] = [
            "CicloSoftex": ["participantesJSON"],
            "GastosDia": ["divisaoJSON"],
        ]

        #expect(Set(v3.keys) == Set(v4.keys))
        for (entidade, camposV3) in v3 {
            let camposV4 = try #require(v4[entidade])
            let novos = novosNoV4[entidade] ?? []
            #expect(Set(camposV4.keys).subtracting(camposV3.keys) == novos, "campos novos em \(entidade)")
            #expect(Set(camposV3.keys).subtracting(camposV4.keys).isEmpty, "campo sumiu em \(entidade)")
            for (nome, descricao) in camposV3 {
                #expect(camposV4[nome] == descricao, "\(entidade).\(nome)")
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
