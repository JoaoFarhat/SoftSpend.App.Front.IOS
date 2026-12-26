import Testing
import Foundation
@testable import SoftSpend

/// Limpeza dos avisos de diária na Central ao sair da conta, com a central
/// em memória do `LembreteFimDoDiaAgendaTests`.
@MainActor
struct AvisoDiariaLimpezaTests {
    private let cicloId = UUID(uuidString: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")!

    @Test func limpezaTiraAvisosPendentesEEntreguesEMantemLembretePendente() async {
        let central = CentralDeLembretesFalsa()
        let aviso80 = "80-\(cicloId.uuidString)-2026-07-21"
        let avisoPassou = "passou-2026-07-21"
        let lembrete = "lembrete-\(cicloId.uuidString)-2026-07-21"
        central.outros = [aviso80, avisoPassou]
        central.lembretes[lembrete] = PedidoDeLembrete(
            id: lembrete, quando: DateComponents(), titulo: "lembrete", corpo: "corpo")
        central.entregues = [
            "80-\(cicloId.uuidString)-2026-07-20",
            "passou-2026-07-20",
        ]

        await AvisoDiaria.removerDaCentral(central: central).value

        #expect(central.outros.isEmpty)
        #expect(Set(central.lembretes.keys) == [lembrete])
        #expect(central.entregues.isEmpty)
        #expect(central.remocoes == 1)
        #expect(central.limpezasDeEntregues == 2)
    }

    @Test func limpezaComCentralVaziaNaoQuebra() async {
        let central = CentralDeLembretesFalsa()

        await AvisoDiaria.removerDaCentral(central: central).value

        #expect(central.todos.isEmpty)
        #expect(central.entregues.isEmpty)
    }
}
