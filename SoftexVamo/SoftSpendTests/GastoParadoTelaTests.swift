import Testing
import Foundation
import SwiftUI
import UIKit
@testable import SoftSpend

/// Caso 23 do §7 (P4, a tela): o gasto parado mostra "Não foi possível
/// enviar este gasto", sem detalhe, e os botões "Tentar de novo" e "Apagar",
/// inteiros com a letra grande, cada um com o rótulo do VoiceOver.
@MainActor
struct GastoParadoTelaTests {

    func gastoParado() -> GastosDia {
        let gasto = GastosDia(valor: 25, titulo: "Almoço", categoria: .ALIMENTACAO)
        gasto.syncStatus = .failed
        gasto.tentativas = 3
        gasto.syncError = PoliticaDeReenvio.erroParouDeEnviar
        return gasto
    }

    // MARK: Estado

    @Test func estadoDoGastoParado() {
        let estado = EstadoEnvio.de(gastoParado())
        #expect(estado == .parouDeEnviar)
        #expect(estado.rotulo == "Não foi possível enviar este gasto")
        #expect(estado.rotuloAcessivel == "Não foi possível enviar este gasto")
        #expect(estado.detalhe == nil)
        #expect(estado.simbolo == "exclamationmark.triangle")
        #expect(estado.ehFalha)
    }

    /// Falha comum continua como antes (com o motivo no detalhe).
    @Test func falhaComumNaoEhParado() {
        let gasto = gastoParado()
        gasto.syncError = "Conteúdo recusado"
        #expect(EstadoEnvio.de(gasto) == .falhou("Conteúdo recusado"))

        // Depois do "Tentar de novo" o gasto volta a "Aguardando envio".
        let recomecado = gastoParado()
        PoliticaDeReenvio.recomecar(recomecado)
        #expect(EstadoEnvio.de(recomecado) == .aguardando)
    }

    // MARK: Botões

    @Test func botoesSaoTentarDeNovoEApagar() {
        #expect(AcaoGastoParado.allCases == [.tentarDeNovo, .apagar])
        #expect(AcaoGastoParado.tentarDeNovo.titulo == "Tentar de novo")
        #expect(AcaoGastoParado.apagar.titulo == "Apagar")
        #expect(AcaoGastoParado.tentarDeNovo.rotuloAcessivel == "Tentar de novo")
        #expect(AcaoGastoParado.apagar.rotuloAcessivel == "Apagar")
    }

    @Test func letraDeAcessibilidadeEmpilhaOsBotoes() {
        #expect(!BotoesGastoParado.empilhar(.large))
        #expect(!BotoesGastoParado.empilhar(.xxxLarge))
        #expect(BotoesGastoParado.empilhar(.accessibility1))
        #expect(BotoesGastoParado.empilhar(.accessibility5))
    }

    /// Com a maior letra numa tela estreita, os dois botões cabem na largura
    /// e ganham altura para o texto inteiro dos dois (quebrando linha em vez
    /// de cortar), cada um com pelo menos 44 pt.
    @Test func botoesCabemInteirosComLetraGrande() {
        let largura: CGFloat = 320
        func tamanho(_ letra: DynamicTypeSize) -> CGSize {
            let tela = BotoesGastoParado(aoTocar: { _ in })
                .environment(\.dynamicTypeSize, letra)
            let host = UIHostingController(rootView: tela)
            return host.sizeThatFits(in: CGSize(width: largura, height: .greatestFiniteMagnitude))
        }
        let comum = tamanho(.large)
        let grande = tamanho(.accessibility5)

        #expect(grande.width <= largura + 0.5)
        #expect(grande.height > comum.height)
        #expect(grande.height >= 2 * 44)

        // A altura que os dois textos pedem nessa letra, na largura toda (o
        // mínimo possível): os botões não podem ficar mais baixos que isso.
        let fonte = UIFont.preferredFont(
            forTextStyle: .body,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        )
        let alturaDosTextos = AcaoGastoParado.allCases.reduce(CGFloat(0)) { soma, acao in
            let caixa = (acao.titulo as NSString).boundingRect(
                with: CGSize(width: largura, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: fonte],
                context: nil
            )
            return soma + ceil(caixa.height)
        }
        #expect(grande.height >= alturaDosTextos)
    }
}
