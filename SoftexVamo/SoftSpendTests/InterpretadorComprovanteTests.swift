import Testing
import Foundation
@testable import SoftSpend

/// Leitura do comprovante sem IA (`ComprovanteOCRLocal` e o atalho do Apple
/// Pay): a categoria casa por palavra inteira (ou sequência de palavras) e o
/// valor não pode ser um pedaço de um número maior, como o CNPJ.
struct InterpretadorComprovanteTests {

    private func d(_ texto: String) -> Decimal { Decimal(string: texto)! }

    // MARK: Categoria — palavra inteira

    @Test func impostoNaoCasaPosto() {
        // "impostos" não é "posto": a nota de farmácia ficava em Transporte.
        let categoria = InterpretadorComprovante.inferirCategoria(de: [
            "DROGASIL", "Valor aprox. impostos R$ 1,20"
        ])
        #expect(categoria == .COMPRAS)
    }

    @Test func mercadoLivreEhCompras() {
        // A expressão "mercado livre" vale antes do "mercado" de Alimentação.
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Mercado Livre"]) == .COMPRAS)
        // Junto ou com separador também casa ("mercadolivre").
        #expect(InterpretadorComprovante.inferirCategoria(de: ["MERCADOLIVRE*LOJA"]) == .COMPRAS)
    }

    @Test func uberlandiaNaoCasaUber() {
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Farmácia Uberlândia"]) == .COMPRAS)
    }

    @Test func transporteCasaPalavraInteira() {
        #expect(InterpretadorComprovante.inferirCategoria(de: ["UBER *TRIP"]) == .TRANSPORTE)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Posto Ipiranga"]) == .TRANSPORTE)
    }

    @Test func pluralComSEhAceito() {
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Pizzas da Vila"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Cafeteria Central"]) == .ALIMENTACAO)
    }

    @Test func showroomNaoCasaShow() {
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Showroom Móveis"]) == nil)
    }

    @Test func nomesCompostosDeAlimentacaoCasam() {
        // "hipermercado" tem "mercado" dentro, mas palavra inteira não casa
        // por pedaço — cada nome composto precisa da palavra própria na lista.
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Pizzaria do Zé"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Pizzarias Reunidas"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Hipermercado Extra"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Mercadinho São Luiz"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Minimercado"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Churrascaria Gaúcha"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Hamburgueria do Centro"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Sorveteria Gelato"]) == .ALIMENTACAO)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Doceria da Ana"]) == .ALIMENTACAO)
    }

    @Test func autopostoEhTransporte() {
        #expect(InterpretadorComprovante.inferirCategoria(de: ["AUTOPOSTO SHELL"]) == .TRANSPORTE)
        #expect(InterpretadorComprovante.inferirCategoria(de: ["Auto Posto Avenida"]) == .TRANSPORTE)
    }

    // MARK: Título — ruído casa palavra inteira

    @Test func tituloComRuidoDentroDePalavraPassa() {
        // "rua" está dentro de "restaurante" e "nota" dentro de "notável":
        // só palavra inteira derruba o título.
        #expect(InterpretadorComprovante.encontrarTitulo(em: ["Restaurante Peruano"]) == "Restaurante Peruano")
        #expect(InterpretadorComprovante.encontrarTitulo(em: ["Notável Café"]) == "Notável Café")
    }

    @Test func tituloPulaEnderecoENotaFiscal() {
        #expect(InterpretadorComprovante.encontrarTitulo(em: [
            "Rua das Flores, 10", "Padaria Real"
        ]) == "Padaria Real")
        #expect(InterpretadorComprovante.encontrarTitulo(em: [
            "NOTA FISCAL", "Padaria Real"
        ]) == "Padaria Real")
    }

    // MARK: Valor — não é pedaço de número maior

    @Test func cnpjSozinhoNaoDaValor() {
        #expect(InterpretadorComprovante.encontrarValor(em: ["CNPJ 12.345.678/0001-90"]) == nil)
    }

    @Test func cnpjNaoGanhaDoValorReal() {
        // Sem rótulo de "total", o fallback procura um valor repetido — e os
        // pedaços "12,34"/"5,67" do CNPJ não podem entrar nessa disputa.
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "CNPJ 12.345.678/0001-90", "Pagamento 8,50", "8,50"
        ])
        #expect(valor == d("8.50"))
    }

    @Test func milharComRotuloTotal() {
        let valor = InterpretadorComprovante.encontrarValor(em: ["Total R$ 1.234,56"])
        #expect(valor == d("1234.56"))
    }

    @Test func pontoFinalDeFraseEhAceito() {
        #expect(InterpretadorComprovante.valoresMonetarios(em: "R$ 12,50.") == [d("12.50")])
    }

    // MARK: Valor — hierarquia e último valor da linha

    @Test func ultimoValorDaLinhaDoRotuloNaoOMaior() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "TOTAL 0,400KG X 89,90/KG 35,96"
        ])

        #expect(valor == d("35.96"))
    }

    @Test func rotuloSemValorOlhaAteDuasLinhasIgnorandoDescartada() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "TOTAL A PAGAR",
            "DESCONTO 5,00",
            "32,70"
        ])

        #expect(valor == d("32.70"))
    }

    @Test func tributosAproximadosNaoSaoTotalNemFallback() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "TOTAL DE TRIBUTOS APROXIMADOS R$ 12,30",
            "VALOR A PAGAR 58,40"
        ])

        #expect(valor == d("58.40"))
    }

    @Test func ultimaLinhaDoMesmoNivelDeRotuloVence() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "TOTAL DO ITEM 12,00",
            "TOTAL 34,00"
        ])

        #expect(valor == d("34.00"))
    }

    @Test func rotuloForteVenceRotuloFracoMesmoMaisAbaixo() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "VALOR TOTAL 41,30",
            "VALOR PAGO 50,00"
        ])

        #expect(valor == d("41.30"))
    }

    // MARK: Valor — dinheiro, troco e bloco de pagamento

    @Test func valorPagoDepoisDeFormaDePagamentoComTrocoNaoEhTotal() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "TOTAL DA COMPRA 64,20",
            "FORMA DE PAGAMENTO",
            "VALOR PAGO 80,00",
            "DINHEIRO 80,00",
            "TROCO 15,80"
        ])

        #expect(valor == d("64.20"))
    }

    @Test func valorPagoSemTrocoPodeSerTotal() {
        #expect(InterpretadorComprovante.encontrarValor(em: [
            "VALOR PAGO 54,90", "CARTAO 54,90"
        ]) == d("54.90"))
    }

    @Test func reconciliacaoPrefereRotuloIgualADinheiroMenosTroco() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "TOTAL 91,50",
            "VENDA 87,70",
            "VALOR PAGO 100,00",
            "TROCO 12,30"
        ])

        #expect(valor == d("87.70"))
    }

    @Test func reconciliacaoUsaValorSoltoQuandoRotuloEhDinheiroEntregue() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "86,80",
            "VALOR PAGO 100,00",
            "TROCO 13,20"
        ])

        #expect(valor == d("86.80"))
    }

    // MARK: Valor — fallback por repetição

    @Test func fallbackUsaValorQueMaisSeRepeteNaoOMaior() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "CAFE 0,25KG X 82,00/KG 20,50",
            "20,50",
            "CARTAO 20,50"
        ])

        #expect(valor == d("20.50"))
    }

    @Test func fallbackEmpatadoUsaValorRepetidoMaisAbaixo() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "CAFE 12,00",
            "PONTOS USADOS 12,00",
            "COMPRAS DO DIA 30,00",
            "CARTAO 30,00"
        ])

        #expect(valor == d("30.00"))
    }

    @Test func fallbackSemRepeticaoFicaVazio() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "QUEIJO 0,15KG X 83,00/KG 12,45"
        ])

        #expect(valor == nil)
    }

    @Test func compraSemValorNaLinhaNaoHerdaValorDeItem() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "OBRIGADO PELA COMPRA",
            "ARROZ 22,90",
            "FEIJAO 8,50"
        ])

        #expect(valor == nil)
    }

    @Test func linhasDescartadasNaoEntramNoFallback() {
        let valor = InterpretadorComprovante.encontrarValor(em: [
            "12,00",
            "CARTAO 12,00",
            "TAXA DE SERVICO 99,99",
            "GORJETA 88,88",
            "ACRESCIMO 77,77",
            "RECEBIDO 66,66",
            "TRIBUTOS APROXIMADOS 55,55",
            "IMPOSTOS 44,44",
            "TOTAL DE ITENS 33,33",
            "QTD 22,22",
            "PROTOCOLO 11,11",
            "CHAVE 10,10"
        ])

        #expect(valor == d("12.00"))
    }
}
