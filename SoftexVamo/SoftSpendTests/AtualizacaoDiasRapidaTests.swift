import Testing
import Foundation
import SwiftData
@testable import SoftSpend

@MainActor
private final class RegistroDeFetches {
    private(set) var tipos: [String] = []

    func registrar(_ tipo: String) {
        tipos.append(tipo)
    }

    var total: Int { tipos.count }
}

// Em série com as outras suítes do usuário global: ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// A abertura/atualização de uma viagem grande não pode fazer um fetch por dia
/// ou por gasto no MainActor. A página de 100 dias com 300 gastos também traz
/// duplicatas antigas para garantir que a deduplicação continua valendo.
@MainActor
struct AtualizacaoDiasRapidaTests {
    let container: ModelContainer
    let ctx: ModelContext
    let userId: String

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    func clientIdDia(_ indice: Int) -> String { "dia-\(indice)" }
    func clientIdGasto(_ dia: Int, _ gasto: Int) -> String { "gasto-\(dia)-\(gasto)" }
    func backendIdDia(_ indice: Int) -> Int { 1_000 + indice }
    func backendIdGasto(_ dia: Int, _ gasto: Int) -> Int { 10_000 + dia * 3 + gasto }

    func diaDoServidor(_ indice: Int, inicio: Date) -> DiaSoftex {
        let gastos = (0..<3).map { indiceGasto in
            let gasto = GastosDia(
                clientId: clientIdGasto(indice, indiceGasto),
                valor: 10,
                titulo: "Gasto \(indice)-\(indiceGasto)",
                categoria: .ALIMENTACAO,
                backendId: backendIdGasto(indice, indiceGasto)
            )
            gasto.syncStatus = .synced
            return gasto
        }
        let data = Calendar.current.date(byAdding: .day, value: indice, to: inicio)!
        let dia = DiaSoftex(
            clientId: clientIdDia(indice),
            data: data,
            saldo: 100,
            gastos: gastos
        )
        dia.backendId = backendIdDia(indice)
        dia.syncStatus = .synced
        return dia
    }

    /// Monta localmente a mesma viagem que o servidor devolve, com duas
    /// duplicatas antigas: um dia com o mesmo `clientId` do dia 0 e um gasto
    /// com o mesmo `backendId` do primeiro gasto.
    func montarViagemLocal(inicio: Date) throws -> CicloSoftex {
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 10_000, gasto_total: 3_000,
            periodo: "01/09 - 09/12", diaria: 100, titulo: "Viagem grande", dias: []
        )
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)

        var primeiroDia: DiaSoftex?
        for indice in 0..<100 {
            let data = Calendar.current.date(byAdding: .day, value: indice, to: inicio)!
            let dia = DiaSoftex(clientId: clientIdDia(indice), data: data, saldo: 100)
            dia.backendId = backendIdDia(indice)
            dia.syncStatus = .synced
            ctx.insert(dia)
            dia.ciclo = ciclo
            if indice == 0 { primeiroDia = dia }

            for indiceGasto in 0..<3 {
                let gasto = GastosDia(
                    clientId: clientIdGasto(indice, indiceGasto),
                    valor: 10,
                    titulo: "Gasto \(indice)-\(indiceGasto)",
                    categoria: .ALIMENTACAO,
                    dia: dia,
                    backendId: backendIdGasto(indice, indiceGasto)
                )
                gasto.syncStatus = .synced
                gasto.criadoEm = Date(timeIntervalSinceNow: -3_600)
                ctx.insert(gasto)
            }
        }

        let diaDuplicado = DiaSoftex(clientId: clientIdDia(0), data: inicio, saldo: 100)
        diaDuplicado.syncStatus = .synced
        ctx.insert(diaDuplicado)
        diaDuplicado.ciclo = ciclo

        let diaDoGasto = try #require(primeiroDia)
        let gastoDuplicado = GastosDia(
            clientId: "gasto-duplicado",
            valor: 10,
            titulo: "Gasto 0-0",
            categoria: .ALIMENTACAO,
            dia: diaDoGasto,
            backendId: backendIdGasto(0, 0)
        )
        gastoDuplicado.syncStatus = .synced
        gastoDuplicado.criadoEm = .now
        ctx.insert(gastoDuplicado)

        try ctx.save()
        return ciclo
    }

    /// O teto conta as leituras de toda a atualização: a carga local inicial,
    /// um fetch em lote de dias e um de gastos, a leitura de viagens feita ao
    /// salvar e a recarga local da página. A página vazia que confirma o fim
    /// (100 é também o tamanho da página) não pode repetir esse custo.
    @Test func paginaCom100DiasE300GastosFazAte5FetchesEMantemDedup() async throws {
        let inicio = Calendar.current.startOfDay(for: .now)
        let ciclo = try montarViagemLocal(inicio: inicio)
        let pagina = (0..<100).map { diaDoServidor($0, inicio: inicio) }
        let registro = RegistroDeFetches()
        var buscasRede = 0
        let vm = CiclosViewModel(
            estaConectado: { false },
            registrarFetch: { tipo in registro.registrar(tipo) }
        )
        vm.modelContext = ctx
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo

        await vm.carregarDiasDoServidor(cicloId: 7) { skip, _ in
            buscasRede += 1
            return skip == 0 ? pagina : []
        }

        #expect(buscasRede == 2)
        #expect(registro.total <= 5)

        let dias = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(dias.count == 100)
        #expect(gastos.count == 300)
        #expect(Set(gastos.compactMap(\.backendId)).count == 300)
        #expect(gastos.filter { $0.backendId == backendIdGasto(0, 0) }.count == 1)
    }
}
}
