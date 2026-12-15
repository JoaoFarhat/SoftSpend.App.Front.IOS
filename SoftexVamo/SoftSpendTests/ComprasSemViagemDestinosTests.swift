import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Montagem dos destinos da folha "sem viagem" (§1.5): a busca das viagens é
/// injetada, para a falha do banco não virar lista vazia por engano.
@MainActor
struct ComprasSemViagemDestinosTests {
    let container: ModelContainer
    let ctx: ModelContext
    let cal: Calendar
    let userId = "u1"

    private enum ErroBusca: Error {
        case falhou
    }

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Cuiaba")!
        cal = c
    }

    // MARK: Apoio

    func data(_ dia: Int, hora: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: dia, hour: hora))!
    }

    @discardableResult
    func viagem(dias datas: [Date]) -> CicloSoftex {
        let ciclo = CicloSoftex(userId: userId, valor_total: 300, gasto_total: 0,
                                periodo: "10/11 - 12/11", diaria: 100, titulo: "Cuiabá, MT")
        ciclo.criadoEm = data(1)
        ctx.insert(ciclo)
        for d in datas {
            let dia = DiaSoftex(data: d, fuso: cal.timeZone, saldo: 100)
            dia.ciclo = ciclo
            ctx.insert(dia)
        }
        try? ctx.save()
        return ciclo
    }

    func compra(recebidaEm: Date) -> CompraAguardandoViagem {
        CompraAguardandoViagem(id: UUID(), userId: userId, valor: 10,
                               estabelecimento: "Padaria", cartao: nil,
                               categoria: .ALIMENTACAO, recebidaEm: recebidaEm)
    }

    // MARK: Montagem pura

    /// A busca que lança devolve o erro: nenhum destino é montado, e a folha
    /// não pode tratar a falha como "não existe viagem para a data".
    @Test func buscaQueLancaDevolveErroENenhumDestino() {
        let resultado = RegistroApplePay.destinosDaFila(
            compras: [compra(recebidaEm: data(11, hora: 15))],
            userId: userId,
            buscarCiclos: { () throws -> [CicloSoftex] in throw ErroBusca.falhou },
            calendario: cal)

        guard case .failure(let erro) = resultado else {
            Issue.record("esperava erro da busca, veio sucesso")
            return
        }
        #expect(erro is ErroBusca)
    }

    /// Com a busca boa, a montagem é a de hoje: a compra dentro da viagem tem
    /// o dia dela; a fora do intervalo não tem destino.
    @Test func buscaBoaDevolveOsDestinosDeHoje() throws {
        let ciclo = viagem(dias: [data(10), data(11), data(12)])
        let dentro = compra(recebidaEm: data(11, hora: 15))
        let fora = compra(recebidaEm: data(20, hora: 15))

        let resultado = RegistroApplePay.destinosDaFila(
            compras: [dentro, fora],
            userId: userId,
            buscarCiclos: { () throws -> [CicloSoftex] in [ciclo] },
            calendario: cal)

        guard case .success(let destinos) = resultado else {
            Issue.record("esperava destinos, veio erro")
            return
        }
        let destino = try #require(destinos[dentro.id])
        #expect(destino.ciclo === ciclo)
        #expect(destino.dia.diaCivil == DiaCivil(instante: data(11), fuso: cal.timeZone))
        #expect(destinos[fora.id] == nil)
        #expect(destinos.count == 1)
    }
}
