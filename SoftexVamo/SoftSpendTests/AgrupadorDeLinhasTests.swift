import Testing
import Foundation
@testable import SoftSpend

/// Montagem das linhas visuais do OCR (`docs/leitura-local-notas.md` §3):
/// rótulo e valor da mesma linha ficam juntos e na ordem da esquerda para a
/// direita, sem fundir duas linhas coladas da nota.
struct AgrupadorDeLinhasTests {

    private func trecho(
        _ texto: String,
        x: Double,
        y: Double,
        largura: Double = 0.16,
        altura: Double = 0.02
    ) -> TrechoOCR {
        TrechoOCR(texto: texto, x: x, y: y, largura: largura, altura: altura)
    }

    @Test func rotuloEValorEmOrdemTrocadaSaemNaOrdemVisual() {
        // O Vision pode devolver o valor antes do rótulo quando os centros
        // verticais diferem por poucos pontos; a linha final segue o x.
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("45,90", x: 0.78, y: 0.400),
            trecho("TOTAL", x: 0.10, y: 0.402, largura: 0.13)
        ])

        #expect(linhas == ["TOTAL 45,90"])
    }

    @Test func trechoDeOutraColunaNaMesmaAlturaEntraNaPosicaoDoX() {
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("45,90", x: 0.78, y: 0.400),
            trecho("QTD 3", x: 0.43, y: 0.401),
            trecho("TOTAL", x: 0.10, y: 0.402, largura: 0.13)
        ])

        #expect(linhas == ["TOTAL QTD 3 45,90"])
    }

    @Test func linhaInclinadaPermaneceUmaLinhaSo() {
        // A linha desce da esquerda para a direita; o último trecho está 40%
        // da altura abaixo do primeiro, como na foto levemente inclinada.
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("COMPRA", x: 0.55, y: 0.408),
            trecho("TOTAL", x: 0.10, y: 0.400, largura: 0.13),
            trecho("DA", x: 0.32, y: 0.404, largura: 0.08)
        ])

        #expect(linhas == ["TOTAL DA COMPRA"])
    }

    @Test func linhaInclinadaEncadeiaTrechosAlemDoPrimeiro() {
        // Cada trecho vizinho desce 30% da altura. O último já não se
        // sobrepõe ao primeiro em 50%, mas a cadeia da esquerda para a direita
        // ainda é uma única linha visual.
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("QUARTO", x: 0.76, y: 0.418, largura: 0.14),
            trecho("UM", x: 0.10, y: 0.400, largura: 0.08),
            trecho("TRES", x: 0.54, y: 0.412, largura: 0.10),
            trecho("DOIS", x: 0.32, y: 0.406, largura: 0.10)
        ])

        #expect(linhas == ["UM DOIS TRES QUARTO"])
    }

    @Test func duasLinhasColadasNaoSeJuntam() {
        // As caixas se sobrepõem em 45% da altura (< 50%), então são duas
        // linhas mesmo parecendo coladas na foto.
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("Cartão", x: 0.72, y: 0.411),
            trecho("45,90", x: 0.78, y: 0.400),
            trecho("PAGAMENTO", x: 0.10, y: 0.411, largura: 0.20),
            trecho("TOTAL", x: 0.10, y: 0.400, largura: 0.13)
        ])

        #expect(linhas == ["TOTAL 45,90", "PAGAMENTO Cartão"])
    }

    @Test func sobreposicaoExataDeMetadeJunta() {
        // "Pelo menos 50%" inclui o limite exato; estes decimais viram
        // 49,999999999999% em `Double` se a comparação não tolera o arredondamento.
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("45,90", x: 0.72, y: 0.215, altura: 0.03),
            trecho("TOTAL", x: 0.10, y: 0.200, largura: 0.13, altura: 0.03)
        ])

        #expect(linhas == ["TOTAL 45,90"])
    }

    @Test func listaVaziaDevolveListaVazia() {
        #expect(AgrupadorDeLinhas.agrupar([]) == [])
    }

    @Test func trechoVazioEhDescartadoSemAbrirLinha() {
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("  \n\t  ", x: 0.10, y: 0.380),
            trecho("TOTAL", x: 0.10, y: 0.400, largura: 0.13),
            trecho(" ", x: 0.40, y: 0.400),
            trecho("45,90", x: 0.78, y: 0.400)
        ])

        #expect(linhas == ["TOTAL 45,90"])
    }

    @Test func linhasSaemDeCimaParaBaixo() {
        let linhas = AgrupadorDeLinhas.agrupar([
            trecho("RODAPE", x: 0.10, y: 0.800),
            trecho("CABECALHO", x: 0.10, y: 0.100),
            trecho("MEIO", x: 0.10, y: 0.450)
        ])

        #expect(linhas == ["CABECALHO", "MEIO", "RODAPE"])
    }
}
