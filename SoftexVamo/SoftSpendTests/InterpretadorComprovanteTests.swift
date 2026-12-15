import Testing
import Foundation
@testable import SoftSpend

/// Leitura do comprovante sem IA (`ComprovanteOCRLocal` e o atalho do Apple
/// Pay): a categoria casa por palavra inteira (ou sequência de palavras) e o
/// valor não pode ser um pedaço de um número maior, como o CNPJ.
struct InterpretadorComprovanteTests {

    private func d(_ texto: String) -> Decimal { Decimal(string: texto)! }

    private var calendario: Calendar {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendario
    }

    private var hoje: Date {
        calendario.date(from: DateComponents(year: 2026, month: 8, day: 10, hour: 15))!
    }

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

    @Test(arguments: [
        "ALAMEDA DAS FLORES, 10",
        "TRAVESSA DO COMERCIO, 20",
        "PRACA CENTRAL, 30",
        "RODOVIA BR-101, KM 4",
        "ESTRADA DO CAMPO, 50",
        "BAIRRO CENTRO",
        "CEP 78000-000"
    ])
    func tituloPulaEnderecoAcimaDoCnpj(endereco: String) {
        #expect(InterpretadorComprovante.encontrarTitulo(em: [
            "PADARIA REAL",
            endereco,
            "CNPJ 00.000.000/0001-00"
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

    @Test func dataAceitaSeparadoresAnoCurtoEHoraColada() {
        let casos: [(String, DiaMesAno)] = [
            ("EMISSAO 20/07/2026 14:32:11", DiaMesAno(ano: 2026, mes: 7, dia: 20)),
            ("EMISSAO 20/07/2026T14:32:11", DiaMesAno(ano: 2026, mes: 7, dia: 20)),
            ("EMISSAO 21-07-2026 08:15", DiaMesAno(ano: 2026, mes: 7, dia: 21)),
            ("EMISSAO 22.07.2026", DiaMesAno(ano: 2026, mes: 7, dia: 22)),
            ("EMISSAO 23/07/26 19:20", DiaMesAno(ano: 2026, mes: 7, dia: 23))
        ]

        for (linha, esperado) in casos {
            #expect(InterpretadorComprovante.encontrarData(
                em: [linha], calendario: calendario, hoje: hoje
            ) == esperado)
        }
    }

    @Test func dataComAnoCurtoSoValeComBarra() {
        #expect(InterpretadorComprovante.encontrarData(
            em: ["EMISSAO 23-07-26"], calendario: calendario, hoje: hoje
        ) == nil)
        #expect(InterpretadorComprovante.encontrarData(
            em: ["EMISSAO 23.07.26"], calendario: calendario, hoje: hoje
        ) == nil)
    }

    @Test func dataRecusaDiaOuMesInexistente() {
        for linha in ["31/02/2026", "00/08/2026", "10/13/2026", "29/02/2026", "21/07-2026"] {
            #expect(InterpretadorComprovante.encontrarData(
                em: [linha], calendario: calendario, hoje: hoje
            ) == nil)
        }

        #expect(InterpretadorComprovante.encontrarData(
            em: ["29/02/2024"], calendario: calendario, hoje: hoje
        ) == DiaMesAno(ano: 2024, mes: 2, dia: 29))
    }

    @Test func dataDepoisDeAmanhaEhDescartada() {
        #expect(InterpretadorComprovante.encontrarData(
            em: ["11/08/2026"], calendario: calendario, hoje: hoje
        ) == DiaMesAno(ano: 2026, mes: 8, dia: 11))
        #expect(InterpretadorComprovante.encontrarData(
            em: ["12/08/2026"], calendario: calendario, hoje: hoje
        ) == nil)
    }

    @Test func dataComMaisDeCincoAnosEhDescartada() {
        #expect(InterpretadorComprovante.encontrarData(
            em: ["10/08/2021"], calendario: calendario, hoje: hoje
        ) == DiaMesAno(ano: 2021, mes: 8, dia: 10))
        #expect(InterpretadorComprovante.encontrarData(
            em: ["09/08/2021"], calendario: calendario, hoje: hoje
        ) == nil)
    }

    @Test func dataDeValidadeVencimentoOuFabricacaoEhDescartada() {
        for rotulo in ["VALIDADE", "VAL.", "VENCIMENTO", "VENC.", "FABRICACAO", "FAB."] {
            #expect(InterpretadorComprovante.encontrarData(
                em: ["\(rotulo) 09/08/2026"], calendario: calendario, hoje: hoje
            ) == nil)
        }
    }

    @Test func dataPrefereEmissaoDataOuAutorizacao() {
        #expect(InterpretadorComprovante.encontrarData(
            em: ["CUPOM 15/07/2026", "EMISSAO 20/07/2026"],
            calendario: calendario,
            hoje: hoje
        ) == DiaMesAno(ano: 2026, mes: 7, dia: 20))
        #expect(InterpretadorComprovante.encontrarData(
            em: ["CUPOM 15/07/2026", "DATA 21/07/2026"],
            calendario: calendario,
            hoje: hoje
        ) == DiaMesAno(ano: 2026, mes: 7, dia: 21))
        #expect(InterpretadorComprovante.encontrarData(
            em: ["CUPOM 15/07/2026", "AUTORIZACAO 22/07/2026"],
            calendario: calendario,
            hoje: hoje
        ) == DiaMesAno(ano: 2026, mes: 7, dia: 22))
    }

    @Test func dataSemLinhaPreferidaUsaAPrimeiraValida() {
        #expect(InterpretadorComprovante.encontrarData(
            em: ["CUPOM 15/07/2026", "CARIMBO 16/07/2026"],
            calendario: calendario,
            hoje: hoje
        ) == DiaMesAno(ano: 2026, mes: 7, dia: 15))
    }

    @Test func dataSozinhaNaoContaComoLeituraUtil() {
        let extraido = InterpretadorComprovante.interpretar(
            linhas: ["EMISSAO 20/07/2026"], calendario: calendario, hoje: hoje
        )

        #expect(extraido.data == DiaMesAno(ano: 2026, mes: 7, dia: 20))
        #expect(!extraido.temAlgoUtil)
    }

    @Test func tituloVemDaLinhaComCaraDeNomeMaisProximaAcimaDoCnpj() {
        let titulo = InterpretadorComprovante.encontrarTitulo(em: [
            "DANFE NFC-E",
            "DOCUMENTO AUXILIAR",
            "VIA DO CONSUMIDOR",
            "MERCADO BOM DIA LTDA",
            "RUA DAS FLORES, 10",
            "IE 123456",
            "CNPJ 00.000.000/0001-00"
        ])

        #expect(titulo == "Mercado Bom Dia")
    }

    @Test func cnpjDepoisDasDozePrimeirasLinhasNaoMudaABusca() {
        var linhas = ["PADARIA REAL"]
        linhas += Array(repeating: "123456", count: 10)
        linhas += ["LOJA FALSA", "CNPJ 00.000.000/0001-00"]

        #expect(InterpretadorComprovante.encontrarTitulo(em: linhas) == "Padaria Real")
    }

    @Test func cnpjNaPrimeiraLinhaCaiNaBuscaAntiga() {
        #expect(InterpretadorComprovante.encontrarTitulo(em: [
            "CNPJ 00.000.000/0001-00",
            "PADARIA REAL"
        ]) == "Padaria Real")
    }

    @Test func semNomeAcimaDoCnpjCaiNaBuscaAntiga() {
        #expect(InterpretadorComprovante.encontrarTitulo(em: [
            "DANFE NFC-E",
            "DOCUMENTO AUXILIAR",
            "CNPJ 00.000.000/0001-00",
            "PADARIA REAL"
        ]) == "Padaria Real")
    }

    @Test func tituloDescartaRuidosDeNFCe() {
        for ruido in [
            "DANFE", "NFC", "NFCE", "NF-E", "DOCUMENTO", "AUXILIAR",
            "CONSUMIDOR", "VIA", "ELETRONICA", "ELETRONICO", "CUPOM",
            "FISCAL", "SAT", "CNPJ", "CPF", "IE", "IM"
        ] {
            #expect(InterpretadorComprovante.encontrarTitulo(em: [
                "LINHA \(ruido)", "PADARIA REAL"
            ]) == "Padaria Real")
        }
    }

    @Test func sufixoSocietarioSaiDoFimDoTitulo() {
        for sufixo in ["LTDA", "S/A", "S.A.", "SA", "ME", "EPP", "EIRELI", "SS"] {
            #expect(InterpretadorComprovante.encontrarTitulo(em: [
                "MERCADO CENTRAL \(sufixo)"
            ]) == "Mercado Central")
        }
    }

    @Test func sufixoSocietarioNoMeioDoTituloFica() {
        #expect(InterpretadorComprovante.encontrarTitulo(em: [
            "MERCADO LTDA CENTRO"
        ]) == "Mercado Ltda Centro")
    }
}
