import Testing
import Foundation
@testable import SoftSpend

/// Rótulos do VoiceOver da fila "sem viagem": cada botão diz qual compra
/// recebe a ação, para a pessoa não confundir uma compra com outra.
@MainActor
struct ComprasSemViagemAcessibilidadeTests {
    private func novaCompra(valor: Decimal, cartao: String?) -> CompraAguardandoViagem {
        CompraAguardandoViagem(id: UUID(), userId: "u1", valor: valor,
                               estabelecimento: "Spoleto", cartao: cartao,
                               categoria: .ALIMENTACAO, recebidaEm: .now)
    }

    private func destinoRecife() -> DestinoCompraSemViagem {
        let ciclo = CicloSoftex(userId: "u1", valor_total: 700, gasto_total: 0,
                                periodo: "21/07 - 23/07", diaria: 100, titulo: "Recife")
        let dia = DiaSoftex(dia: DiaCivil(ano: 2026, mes: 7, dia: 21)!, saldo: 100)
        return (ciclo: ciclo, dia: dia)
    }

    @Test func rotulosComCartaoDizemCompraViagemEDia() {
        let compra = novaCompra(valor: Decimal(string: "43.10")!, cartao: "Nubank")
        let destino = destinoRecife()

        #expect(ComprasSemViagemView.rotuloDescartar(compra) == "Descartar Spoleto, R$ 43,10")
        #expect(ComprasSemViagemView.rotuloLancar(compra, destino: destino) == "Lançar Spoleto, R$ 43,10 em Recife, 21/07")
    }

    @Test func rotulosSemCartaoFormatamMilhar() {
        let compra = novaCompra(valor: Decimal(string: "1234.56")!, cartao: nil)
        let destino = destinoRecife()

        #expect(ComprasSemViagemView.rotuloDescartar(compra) == "Descartar Spoleto, R$ 1.234,56")
        #expect(ComprasSemViagemView.rotuloLancar(compra, destino: destino) == "Lançar Spoleto, R$ 1.234,56 em Recife, 21/07")
    }
}
