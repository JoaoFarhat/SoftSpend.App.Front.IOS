import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// V2 → V3 do banco local (`docs/fuso-horario.md` §5): o dia passa a ser data
/// de calendário (`DiaSoftex.dataLocal`, `"yyyy-MM-dd"`). Um banco gravado com
/// o `SoftSpendSchemaV2` congelado abre no V3 sem perder nada, e o
/// preenchimento (`BancoLocal.migrarDias`) não muda o dia que a pessoa vê nem
/// o estado de envio. Mesmos vetores do `MigracaoTest` do Android.
@MainActor
struct MigracaoV3Tests {
    private func pastaTemporaria() throws -> URL {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("migracao-v3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        return pasta
    }

    private func instante(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    /// Os três jeitos como o dia 21/07 pode estar gravado no V2: a meia-noite
    /// de São Paulo (03:00Z), a de Paris (22:00Z do dia 20) e a de UTC.
    private static let antigos = ["2026-07-21T03:00:00Z", "2026-07-20T22:00:00Z", "2026-07-21T00:00:00Z"]

    /// Grava com o V2 congelado: 1 viagem, os 3 dias (o primeiro já enviado,
    /// com `backendId`) e 1 gasto pendente no segundo; fecha o banco.
    private func gravarComV2(em url: URL, gastoClientId: String) throws {
        try autoreleasepool {
            let schema = Schema(versionedSchema: SoftSpendSchemaV2.self)
            let config = ModelConfiguration("migracao-v2", schema: schema, url: url,
                                            allowsSave: true, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let ctx = ModelContext(container)

            let ciclo = SoftSpendSchemaV2.CicloSoftex(
                userId: "u1", valor_total: 300, gasto_total: 42,
                periodo: "21/07 - 21/07", diaria: 100, titulo: "Lisboa")
            ctx.insert(ciclo)
            var dias: [SoftSpendSchemaV2.DiaSoftex] = []
            for (i, iso) in Self.antigos.enumerated() {
                let dia = SoftSpendSchemaV2.DiaSoftex(clientId: "dia-\(i)", data: try instante(iso), saldo: 100)
                dia.ciclo = ciclo
                ctx.insert(dia)
                dias.append(dia)
            }
            dias[0].backendId = 7
            dias[0].syncStatusRaw = SyncStatus.synced.rawValue
            let gasto = SoftSpendSchemaV2.GastosDia(clientId: gastoClientId, valor: 42,
                                                    titulo: "Almoço", categoria: .ALIMENTACAO, dia: dias[1])
            ctx.insert(gasto)
            try ctx.save()
        }
    }

    /// Abre com o schema atual (o V3 está congelado desde o V4): o banco do V2
    /// passa por V2 → V3 → V4 → V5 → V6, como no aparelho.
    private func abrirNoV3(_ url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: SoftSpendSchemaV6.self)
        let config = ModelConfiguration("migracao-v3", schema: schema, url: url,
                                        allowsSave: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self,
                                  configurations: [config])
    }

    /// Com o aparelho em São Paulo, em Paris ou em Honolulu, os três dias
    /// gravados viram 21/07; o gasto e o estado de envio ficam como estavam.
    @Test(arguments: ["America/Sao_Paulo", "Europe/Paris", "Pacific/Honolulu"])
    func bancoV2AbreNoV3PreservandoODia(fuso: String) throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("softspend_v1.sqlite")
        let gastoClientId = UUID().uuidString
        try gravarComV2(em: url, gastoClientId: gastoClientId)

        let container = try abrirNoV3(url)
        BancoLocal.migrarDias(container, fusoDoAparelho: TimeZone(identifier: fuso)!)

        let ctx = ModelContext(container)
        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>(sortBy: [SortDescriptor(\.clientId)]))
        try #require(dias.count == 3)
        for dia in dias {
            #expect(dia.dataLocal == "2026-07-21", "\(dia.clientId) em \(fuso)")
            #expect(dia.diaCivil == DiaCivil.de("2026-07-21"))
            #expect(dia.ciclo?.titulo == "Lisboa")
        }
        // Dia enviado não volta a pendente; o pendente continua pendente.
        #expect(dias[0].syncStatus == .synced)
        #expect(dias[0].backendId == 7)
        #expect(dias[1].syncStatus == .pending)

        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        try #require(gastos.count == 1)
        #expect(gastos[0].clientId == gastoClientId)
        #expect(gastos[0].valor == 42)
        #expect(gastos[0].syncStatus == .pending)
        #expect(gastos[0].dia?.clientId == "dia-1")
        #expect(try ctx.fetch(FetchDescriptor<CicloSoftex>()).first?.gasto_total == 42)
    }

    /// Rodar a migração de novo (toda abertura roda) não acha nada a fazer e
    /// não muda os dias.
    @Test func migracaoEhIdempotente() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("softspend_v1.sqlite")
        try gravarComV2(em: url, gastoClientId: UUID().uuidString)

        let container = try abrirNoV3(url)
        let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
        #expect(try DiaSoftex.preencherDataLocal(em: ModelContext(container), fusoDoAparelho: saoPaulo) == 3)
        let toquio = TimeZone(identifier: "Asia/Tokyo")!
        #expect(try DiaSoftex.preencherDataLocal(em: ModelContext(container), fusoDoAparelho: toquio) == 0)
        let dias = try ModelContext(container).fetch(FetchDescriptor<DiaSoftex>())
        #expect(dias.allSatisfy { $0.dataLocal == "2026-07-21" })
    }

    /// Dia novo já nasce com a data de calendário: nada para a migração.
    @Test func diaNovoNasceComDataLocal() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let container = try abrirNoV3(pasta.appendingPathComponent("softspend_v1.sqlite"))
        let ctx = ModelContext(container)
        ctx.insert(DiaSoftex(dia: DiaCivil.de("2026-07-21"), saldo: 100))
        try ctx.save()
        #expect(try DiaSoftex.preencherDataLocal(em: ModelContext(container),
                                                 fusoDoAparelho: TimeZone(identifier: "UTC")!) == 0)
        #expect(try ModelContext(container).fetch(FetchDescriptor<DiaSoftex>()).first?.dataLocal == "2026-07-21")
    }

    @Test func entidadesDoV2TemONomeDoBanco() {
        let nomes = Set(Schema(versionedSchema: SoftSpendSchemaV2.self).entities.map(\.name))
        #expect(nomes == [
            "CicloSoftex", "DiaSoftex", "GastosDia", "UserModel",
            "CartaoOpenFinance", "FaturaCartao", "TransacaoCartao",
        ])
    }

    /// O V2 congelado é igual ao V3 campo a campo, e o V3 só acrescenta
    /// `DiaSoftex.dataLocal`. Pega cópia infiel do V2 (mandaria o banco dos
    /// aparelhos no V2 para a quarentena). O V3 contra as classes vivas está
    /// em `MigracaoV4Tests`.
    @Test func v2CongeladoEFielAsClassesVivas() throws {
        let v2 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV2.self).entities.map { ($0.name, campos(de: $0)) })
        let v3 = Dictionary(uniqueKeysWithValues:
            Schema(versionedSchema: SoftSpendSchemaV3.self).entities.map { ($0.name, campos(de: $0)) })

        let novosNoV3: [String: Set<String>] = ["DiaSoftex": ["dataLocal"]]

        #expect(Set(v2.keys) == Set(v3.keys))
        for (entidade, camposV2) in v2 {
            let camposV3 = try #require(v3[entidade])
            let novos = novosNoV3[entidade] ?? []
            #expect(Set(camposV3.keys).subtracting(camposV2.keys) == novos, "campos novos em \(entidade)")
            #expect(Set(camposV2.keys).subtracting(camposV3.keys).isEmpty, "campo sumiu em \(entidade)")
            for (nome, descricao) in camposV2 {
                #expect(camposV3[nome] == descricao, "\(entidade).\(nome)")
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
