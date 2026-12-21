import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Backoff com sorteio (P1 de `docs/tratamento-erros-rede.md`): a espera
/// exponencial recebe um acréscimo de 0 a 20% por falha e o teto de 1 h é
/// aplicado depois desse acréscimo. O relógio e o sorteio são injetados para
/// a tabela ser exata — inclusive com o `agora` do sync diferente da hora em
/// que a falha é marcada.
@MainActor
struct BackoffComSorteioTests {
    let container: ModelContainer
    let api = FakeSyncAPI()
    let userId = "usuario-teste"

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
    }

    /// Uma viagem nova que nunca sobe: cada sync tenta só o `postCiclo` e
    /// falha, sem filhos nem outros pedidos atrapalhando a contagem.
    func criarCicloOffline() throws {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Cuiabá, MT", dias: []
        )
        ctx.insert(ciclo)
        try ctx.save()
    }

    func lerCiclo() throws -> CicloSoftex {
        let ciclos = try ModelContext(container).fetch(FetchDescriptor<CicloSoftex>())
        return try #require(ciclos.first)
    }

    /// Roda um sync com o relógio da falha controlado. O `agora` passado ao
    /// sync é propositalmente outro: a espera da falha tem que contar do
    /// `relogio` injetado, não do início da rodada.
    func sync(agora: Date, relogio: Date, sorteio: Double, forcar: Bool) async {
        let syncActor = SyncActor(
            modelContainer: container,
            api: api,
            relogio: { relogio },
            sorteio: { sorteio }
        )
        _ = await syncActor.sync(agora: agora, sessao: ControleDeSessao().abrir(userId: userId), forcar: forcar)
    }

    /// Causa a falha número `tentativa` e devolve quanto o item vai esperar,
    /// medido a partir do relógio injetado (não do `agora` da rodada).
    func esperaDepoisDaFalha(_ tentativa: Int, sorteio: Double) async throws -> TimeInterval {
        let inicioDaRodada = Date(timeIntervalSince1970: 1_000_000)
        let relogioDaFalha = Date(timeIntervalSince1970: 2_000_000)
        await sync(
            agora: inicioDaRodada,
            relogio: relogioDaFalha,
            sorteio: sorteio,
            forcar: tentativa > 1
        )

        let ciclo = try lerCiclo()
        #expect(ciclo.syncStatus == .failed)
        #expect(ciclo.tentativas == tentativa)
        let proxima = try #require(ciclo.proximaTentativaEm)
        return proxima.timeIntervalSince(relogioDaFalha)
    }

    /// Com sorteio 0 a tabela é a exponencial exata de sempre: a primeira
    /// falha espera 120 s e, da 6ª em diante, o teto é 3600 s.
    @Test func sorteioZeroMantemAExponencialETeto() async throws {
        try criarCicloOffline()
        api.falhar(.postCiclo)
        let esperadas: [TimeInterval] = [120, 240, 480, 960, 1920, 3600]

        for (indice, esperada) in esperadas.enumerated() {
            let espera = try await esperaDepoisDaFalha(indice + 1, sorteio: 0)
            #expect(abs(espera - esperada) < 0.001)
        }
    }

    /// Com o sorteio máximo (0,2), cada espera cresce 20% e o teto continua
    /// sendo aplicado por último: a 5ª espera 2304 s; a 6ª seria 4608 s e
    /// fica em 3600 s.
    @Test func sorteioMaximoAcrescentaVintePorCentoAntesDoTeto() async throws {
        try criarCicloOffline()
        api.falhar(.postCiclo)
        let esperadas: [TimeInterval] = [144, 288, 576, 1152, 2304, 3600]

        for (indice, esperada) in esperadas.enumerated() {
            let espera = try await esperaDepoisDaFalha(indice + 1, sorteio: 0.2)
            #expect(abs(espera - esperada) < 0.001)
        }
    }
}
