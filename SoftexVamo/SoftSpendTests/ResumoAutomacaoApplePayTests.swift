import Foundation
import Testing
@testable import SoftSpend

struct ResumoAutomacaoApplePayTests {
    private func cartao(_ nome: String, ligado: Bool, em segundos: TimeInterval) -> CartaoApplePay {
        CartaoApplePay(userId: "u", nome: nome, ligado: ligado, vistoEm: Date(timeIntervalSince1970: segundos))
    }

    @Test func semCartoesMostraTutorial() {
        let resumo = ResumoAutomacaoApplePay(cartoes: [])
        #expect(!resumo.configurada)
        #expect(resumo.cartoesLigados == 0)
        #expect(resumo.ultimaCompra == nil)
    }

    @Test func comCartoesViraPainel() {
        let resumo = ResumoAutomacaoApplePay(cartoes: [
            cartao("Nubank", ligado: true, em: 100),
            cartao("Itaú", ligado: false, em: 300),
            cartao("Inter", ligado: true, em: 200),
        ])
        #expect(resumo.configurada)
        #expect(resumo.cartoesLigados == 2)
        #expect(resumo.ultimaCompra == Date(timeIntervalSince1970: 300))
        #expect(resumo.textoCartoes == "2 cartões selecionados")
    }

    @Test func todosDesligadosSegueConfigurada() {
        let resumo = ResumoAutomacaoApplePay(cartoes: [cartao("Nubank", ligado: false, em: 1)])
        #expect(resumo.configurada)
        #expect(resumo.textoCartoes == "Nenhum cartão selecionado")
    }
}
