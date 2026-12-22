import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// V4 → V5 do banco local (docs/migracao-banco-local-ios.md §5): quem pagou
/// o gasto (`GastosDia.pagoPor`, `GastosDia.pagoPorMexido`). Um banco gravado
/// com o `SoftSpendSchemaV4` congelado abre no V5 sem perder nada do que
/// ainda não subiu, os campos novos começam `nil`/`false`, e as cópias
/// congeladas do V4 são fiéis às classes vivas (fora os dois campos novos).
/// Molde do `MigracaoV4Tests`.
@MainActor
struct MigracaoV5Tests {
    private func pastaTemporaria() throws -> URL {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("migracao-v5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        return pasta
    }

    private struct IdsGravados {
        let ciclo = UUID().uuidString
        let dia = UUID().uuidString
        let gastoEnviado = UUID().uuidString
        let gastoPendente = UUID().uuidString
    }

    private static let valor = Decimal(string: "42.37")!
    private static let cotacao = Decimal(string: "6.0529")!
    private static let grupoJSON = #"[{"id":"ana","nome":"Ana"}]"#
    private static let divisaoJSON = #"{"entre":["eu","ana"],"modo":"igual","pago_por":"ana"}"#

    /// Grava com o V4 congelado: 1 viagem em euros com grupo, 1 dia e 2
    /// gastos — um já enviado e um em euros, dividido, `pending` com falha.
    private func gravarComV4(em url: URL, ids: IdsGravados) throws {
        try autoreleasepool {
            let schema = Schema(versionedSchema: SoftSpendSchemaV4.self)
            let config = ModelConfiguration("migracao-v4", schema: schema, url: url,
                                            allowsSave: true, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let ctx = ModelContext(container)

            let ciclo = SoftSpendSchemaV4.CicloSoftex(
                clientId: ids.ciclo, userId: "u1", valor_total: 700, gasto_total: Self.valor + 10,
                periodo: "21/07 - 22/07", diaria: 350, titulo: "Lisboa")
            ciclo.moeda = "EUR"
            ciclo.participantesJSON = Self.grupoJSON
            ciclo.backendId = 3
            ciclo.syncStatusRaw = SyncStatus.synced.rawValue
            ctx.insert(ciclo)

            let dia = SoftSpendSchemaV4.DiaSoftex(
                clientId: ids.dia, data: DiaCivil.de("2026-07-21").meiaNoiteUTC,
                dataLocal: "2026-07-21", saldo: 350 - Self.valor - 10)
            dia.backendId = 7
            dia.syncStatusRaw = SyncStatus.synced.rawValue
            dia.ciclo = ciclo
            ctx.insert(dia)

            let enviado = SoftSpendSchemaV4.GastosDia(clientId: ids.gastoEnviado, valor: 10,
                                                      titulo: "Café", categoria: .ALIMENTACAO, dia: dia)
            enviado.backendId = 11
            enviado.syncStatusRaw = SyncStatus.synced.rawValue
            ctx.insert(enviado)

            let pendente = SoftSpendSchemaV4.GastosDia(clientId: ids.gastoPendente, valor: Self.valor,
                                                       titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
            pendente.moedaOriginal = "EUR"
            pendente.valorOriginal = 7
            pendente.cotacao = Self.cotacao
            pendente.divisaoJSON = Self.divisaoJSON
            pendente.tentativas = 2
            pendente.syncError = "Falha simulada"
            ctx.insert(pendente)
            try ctx.save()
        }
    }

    /// Abre com o schema atual e o plano, como o `BancoLocal` (o V5 está
    /// congelado desde o V6: o banco do V4 passa por V4 → V5 → V6).
    private func abrirNoAtual(_ url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: SoftSpendSchemaV6.self)
        let config = ModelConfiguration("migracao-v5", schema: schema, url: url,
                                        allowsSave: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self,
                                  configurations: [config])
    }

    @Test func bancoV4AbreNoV5SemPerderNada() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("softspend_v1.sqlite")
        let ids = IdsGravados()
        try gravarComV4(em: url, ids: ids)

        let container = try abrirNoAtual(url)
        BancoLocal.migrarDias(container, fusoDoAparelho: TimeZone(identifier: "America/Sao_Paulo")!)
        let ctx = ModelContext(container)

        let ciclos = try ctx.fetch(FetchDescriptor<CicloSoftex>())
        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        try #require(ciclos.count == 1)
        try #require(dias.count == 1)
        try #require(gastos.count == 2)
        let ciclo = ciclos[0], dia = dias[0]
        let enviado = try #require(gastos.first { $0.clientId == ids.gastoEnviado })
        let pendente = try #require(gastos.first { $0.clientId == ids.gastoPendente })

        #expect(ciclo.clientId == ids.ciclo)
        #expect(ciclo.backendId == 3)
        #expect(ciclo.syncStatus == .synced)
        #expect(ciclo.moeda == "EUR")
        #expect(ciclo.participantesJSON == Self.grupoJSON)
        #expect(ciclo.gasto_total == Self.valor + 10)

        #expect(dia.clientId == ids.dia)
        #expect(dia.diaCivil == DiaCivil.de("2026-07-21"))
        #expect(dia.backendId == 7)
        #expect(dia.ciclo?.clientId == ids.ciclo)

        #expect(enviado.backendId == 11)
        #expect(enviado.syncStatus == .synced)
        #expect(enviado.valor == 10)

        #expect(pendente.valor == Self.valor)
        #expect(pendente.syncStatus == .pending)
        #expect(pendente.tentativas == 2)
        #expect(pendente.syncError == "Falha simulada")
        #expect(pendente.dia?.clientId == ids.dia)
        #expect(pendente.moedaOriginal == "EUR")
        #expect(pendente.valorOriginal == 7)
        #expect(pendente.cotacao == Self.cotacao)
        #expect(pendente.divisaoJSON == Self.divisaoJSON)

        // Os campos novos começam "não informado" e sem mexida.
        for gasto in gastos {
            #expect(gasto.pagoPor == nil)
            #expect(gasto.quemPagou == nil)
            #expect(!gasto.pagoPorMexido)
        }

        // O banco migrado grava os campos novos.
        MudancaNoQuemPagou.definir(.proprio).aplicar(em: pendente)
        try ctx.save()
        let relido = try ModelContext(container).fetch(FetchDescriptor<GastosDia>())
        let marcado = try #require(relido.first { $0.clientId == ids.gastoPendente })
        #expect(marcado.quemPagou == .proprio)
        #expect(marcado.pagoPor == "PROPRIO")
        #expect(marcado.pagoPorMexido)
        #expect(relido.first { $0.clientId == ids.gastoEnviado }?.pagoPor == nil)
    }

    @Test func instalacaoNovaAbreDiretoNoV5() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let container = try abrirNoAtual(pasta.appendingPathComponent("softspend_v1.sqlite"))
        let ctx = ModelContext(container)
        let gasto = GastosDia(valor: 8, titulo: "Café", categoria: .ALIMENTACAO)
        ctx.insert(gasto)
        try ctx.save()
        let lido = try #require(try ctx.fetch(FetchDescriptor<GastosDia>()).first)
        #expect(lido.pagoPor == nil)
        #expect(!lido.pagoPorMexido)
    }

    @Test func entidadesDoV4TemONomeDoBanco() {
        let nomes = Set(Schema(versionedSchema: SoftSpendSchemaV4.self).entities.map(\.name))
        #expect(nomes == [
            "CicloSoftex", "DiaSoftex", "GastosDia", "UserModel",
            "CartaoOpenFinance", "FaturaCartao", "TransacaoCartao",
        ])
    }

    /// O V4 congelado é igual ao V5 campo a campo, e o V5 só acrescenta os
    /// dois campos de quem pagou. Pega cópia infiel do V4 (mandaria o banco
    /// dos aparelhos no V4 para a quarentena). O V5 contra as classes vivas
    /// está em `MigracaoV6Tests`.
    @Test func v4CongeladoEFielAsClassesVivas() throws {
        let v4 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV4.self).entities.map { ($0.name, campos(de: $0)) })
        let v5 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV5.self).entities.map { ($0.name, campos(de: $0)) })

        let novosNoV5: [String: Set<String>] = ["GastosDia": ["pagoPor", "pagoPorMexido"]]

        #expect(Set(v4.keys) == Set(v5.keys))
        for (entidade, camposV4) in v4 {
            let camposV5 = try #require(v5[entidade])
            let novos = novosNoV5[entidade] ?? []
            #expect(Set(camposV5.keys).subtracting(camposV4.keys) == novos, "campos novos em \(entidade)")
            #expect(Set(camposV4.keys).subtracting(camposV5.keys).isEmpty, "campo sumiu em \(entidade)")
            for (nome, descricao) in camposV4 {
                #expect(camposV5[nome] == descricao, "\(entidade).\(nome)")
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
