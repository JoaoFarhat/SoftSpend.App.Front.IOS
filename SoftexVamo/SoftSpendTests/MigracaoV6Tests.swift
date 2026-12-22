import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// V5 → V6 do banco local (docs/migracao-banco-local-ios.md §5): a viagem
/// compartilhada (`CicloSoftex.papel`, `CicloSoftex.membrosJSON`,
/// `GastosDia.lancadoPor`). Um banco gravado com o `SoftSpendSchemaV5`
/// congelado abre no V6 sem perder viagem, dia nem gasto (nem o que ainda não
/// subiu), os campos novos começam "dono"/`nil`, e as cópias congeladas do V5
/// são fiéis às classes vivas (fora os três campos novos). Molde do
/// `MigracaoV5Tests`.
@MainActor
struct MigracaoV6Tests {
    private func pastaTemporaria() throws -> URL {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("migracao-v6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        return pasta
    }

    private struct IdsGravados {
        let ciclo = UUID().uuidString
        let dia = UUID().uuidString
        let gastoEnviado = UUID().uuidString
        let gastoPendente = UUID().uuidString
    }

    private static let grupoJSON = #"[{"id":"ana","nome":"Ana"}]"#
    private static let divisaoJSON = #"{"entre":["eu","ana"],"modo":"igual","pago_por":"ana"}"#

    /// Grava com o V5 congelado: 1 viagem com grupo, 1 dia e 2 gastos — um já
    /// enviado e marcado "PROPRIO", outro dividido, `pending` com falha.
    private func gravarComV5(em url: URL, ids: IdsGravados) throws {
        try autoreleasepool {
            let schema = Schema(versionedSchema: SoftSpendSchemaV5.self)
            let config = ModelConfiguration("migracao-v5", schema: schema, url: url,
                                            allowsSave: true, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let ctx = ModelContext(container)

            let ciclo = SoftSpendSchemaV5.CicloSoftex(
                clientId: ids.ciclo, userId: "u1", valor_total: 700, gasto_total: 52,
                periodo: "21/07 - 22/07", diaria: 350, titulo: "Lisboa")
            ciclo.moeda = "EUR"
            ciclo.participantesJSON = Self.grupoJSON
            ciclo.backendId = 3
            ciclo.syncStatusRaw = SyncStatus.synced.rawValue
            ctx.insert(ciclo)

            let dia = SoftSpendSchemaV5.DiaSoftex(
                clientId: ids.dia, data: DiaCivil.de("2026-07-21").meiaNoiteUTC,
                dataLocal: "2026-07-21", saldo: 298)
            dia.backendId = 7
            dia.syncStatusRaw = SyncStatus.synced.rawValue
            dia.ciclo = ciclo
            ctx.insert(dia)

            let enviado = SoftSpendSchemaV5.GastosDia(clientId: ids.gastoEnviado, valor: 10,
                                                      titulo: "Café", categoria: .ALIMENTACAO, dia: dia)
            enviado.backendId = 11
            enviado.pagoPor = "PROPRIO"
            enviado.syncStatusRaw = SyncStatus.synced.rawValue
            ctx.insert(enviado)

            let pendente = SoftSpendSchemaV5.GastosDia(clientId: ids.gastoPendente, valor: 42,
                                                       titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
            pendente.divisaoJSON = Self.divisaoJSON
            pendente.pagoPor = "EMPRESA"
            pendente.pagoPorMexido = true
            pendente.tentativas = 2
            pendente.syncError = "Falha simulada"
            ctx.insert(pendente)
            try ctx.save()
        }
    }

    /// Abre com o schema atual e o plano, como o `BancoLocal`.
    private func abrirNoAtual(_ url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: SoftSpendSchemaV6.self)
        let config = ModelConfiguration("migracao-v6", schema: schema, url: url,
                                        allowsSave: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self,
                                  configurations: [config])
    }

    @Test func bancoV5AbreNoV6SemPerderNada() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("softspend_v1.sqlite")
        let ids = IdsGravados()
        try gravarComV5(em: url, ids: ids)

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
        #expect(ciclo.gasto_total == 52)

        #expect(dia.clientId == ids.dia)
        #expect(dia.diaCivil == DiaCivil.de("2026-07-21"))
        #expect(dia.backendId == 7)
        #expect(dia.ciclo?.clientId == ids.ciclo)

        #expect(enviado.backendId == 11)
        #expect(enviado.syncStatus == .synced)
        #expect(enviado.pagoPor == "PROPRIO")

        #expect(pendente.valor == 42)
        #expect(pendente.syncStatus == .pending)
        #expect(pendente.tentativas == 2)
        #expect(pendente.syncError == "Falha simulada")
        #expect(pendente.dia?.clientId == ids.dia)
        #expect(pendente.divisaoJSON == Self.divisaoJSON)
        #expect(pendente.pagoPor == "EMPRESA")
        #expect(pendente.pagoPorMexido)

        // Os campos novos: a viagem antiga é do dono, sem membros, e nenhum
        // gasto tem "lançado por".
        #expect(ciclo.papel == "dono")
        #expect(ciclo.papelNaViagem == .dono)
        #expect(!ciclo.ehConvidado)
        #expect(ciclo.membrosJSON == nil)
        for gasto in gastos {
            #expect(gasto.lancadoPor == nil)
        }

        // O banco migrado grava os campos novos.
        ciclo.papel = PapelNaViagem.convidado.rawValue
        ciclo.membrosJSON = #"[{"id":"u1","papel":"dono","username":"ana"}]"#
        pendente.lancadoPor = "u2"
        try ctx.save()
        let relido = ModelContext(container)
        let cicloRelido = try #require(try relido.fetch(FetchDescriptor<CicloSoftex>()).first)
        #expect(cicloRelido.ehConvidado)
        #expect(cicloRelido.membros?.first?.username == "ana")
        #expect(cicloRelido.participantesJSON == Self.grupoJSON)
        let gastosRelidos = try relido.fetch(FetchDescriptor<GastosDia>())
        #expect(gastosRelidos.first { $0.clientId == ids.gastoPendente }?.lancadoPor == "u2")
        #expect(gastosRelidos.first { $0.clientId == ids.gastoEnviado }?.lancadoPor == nil)
    }

    @Test func instalacaoNovaAbreDiretoNoV6() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let container = try abrirNoAtual(pasta.appendingPathComponent("softspend_v1.sqlite"))
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(valor_total: 100, gasto_total: 0, periodo: "01/07 - 01/07", diaria: 100, titulo: "Rio")
        ctx.insert(ciclo)
        let gasto = GastosDia(valor: 8, titulo: "Café", categoria: .ALIMENTACAO)
        ctx.insert(gasto)
        try ctx.save()
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first?.papel == "dono")
        #expect(try ctx.fetch(FetchDescriptor<GastosDia>()).first?.lancadoPor == nil)
    }

    @Test func entidadesDoV5TemONomeDoBanco() {
        let nomes = Set(Schema(versionedSchema: SoftSpendSchemaV5.self).entities.map(\.name))
        #expect(nomes == [
            "CicloSoftex", "DiaSoftex", "GastosDia", "UserModel",
            "CartaoOpenFinance", "FaturaCartao", "TransacaoCartao",
        ])
    }

    /// O V5 congelado é igual às classes vivas campo a campo, e o V6 só
    /// acrescenta os três campos da viagem compartilhada. Pega cópia infiel
    /// do V5 (mandaria o banco dos aparelhos no V5 para a quarentena).
    @Test func v5CongeladoEFielAsClassesVivas() throws {
        let v5 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV5.self).entities.map { ($0.name, campos(de: $0)) })
        let v6 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV6.self).entities.map { ($0.name, campos(de: $0)) })

        let novosNoV6: [String: Set<String>] = [
            "CicloSoftex": ["papel", "membrosJSON"],
            "GastosDia": ["lancadoPor"],
        ]

        #expect(Set(v5.keys) == Set(v6.keys))
        for (entidade, camposV5) in v5 {
            let camposV6 = try #require(v6[entidade])
            let novos = novosNoV6[entidade] ?? []
            #expect(Set(camposV6.keys).subtracting(camposV5.keys) == novos, "campos novos em \(entidade)")
            #expect(Set(camposV5.keys).subtracting(camposV6.keys).isEmpty, "campo sumiu em \(entidade)")
            for (nome, descricao) in camposV5 {
                #expect(camposV6[nome] == descricao, "\(entidade).\(nome)")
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
