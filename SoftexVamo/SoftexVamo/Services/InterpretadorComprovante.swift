

import Foundation

struct GastoLocalExtraido {
    var titulo: String?
    var valor: Decimal?
    var categoria: Categoria?

    var temAlgoUtil: Bool {
        titulo != nil || valor != nil
    }
}

enum InterpretadorComprovante {

    private struct CandidatoTotal {
        var valor: Decimal
        var nivel: Int
    }

    private struct DinheiroTroco {
        var dinheiro: Decimal
        var esperado: Decimal
    }

    /// Nível 1 da hierarquia do total (mais forte). O texto é comparado por
    /// palavra inteira; `r$` vira `rs` antes de quebrar em palavras.
    private static let rotulosNivel1 = [
        "total a pagar", "valor a pagar", "valor total", "total geral",
        "total da compra", "total r$", "total rs"
    ]

    /// Nível 3: rótulos fracos, válidos só fora do bloco de pagamento em
    /// dinheiro (nele, "valor pago" costuma ser o dinheiro entregue).
    private static let rotulosNivel3 = [
        "valor pago", "vlr pago", "valor r$", "venda", "compra"
    ]

    /// Linhas que não são fonte de valor, nem por rótulo nem no fallback. A
    /// comparação é por palavra inteira; plurais explícitos cobrem as formas
    /// comuns sem voltar a casar pedaço de palavra.
    private static let termosDescartadosDeValor: [[String]] = [
        ["subtotal"], ["sub", "total"],
        ["desconto"], ["descontos"],
        ["acrescimo"], ["acrescimos"],
        ["taxa"], ["taxas"],
        ["gorjeta"], ["gorjetas"],
        ["servico"], ["servicos"],
        ["troco"], ["trocos"],
        ["dinheiro"],
        ["recebido"], ["recebida"],
        ["tributo"], ["tributos"],
        ["imposto"], ["impostos"],
        ["itens"], ["qtd"],
        ["cnpj"], ["cpf"],
        ["protocolo"], ["protocolos"],
        ["chave"],
        ["lei", "12", "741"]
    ]

    static let palavrasPorCategoria: [Categoria: [String]] = [
        .ALIMENTACAO: ["restaurante", "lanchonete", "mercado", "supermercado",
                       "padaria", "ifood", "rappi", "acougue", "hortifruti",
                       "pizza", "burger", "lanche", "cafe", "cafeteria",
                       "pizzaria", "hipermercado", "mercadinho", "minimercado",
                       "churrascaria", "hamburgueria", "sorveteria", "doceria"],
        .TRANSPORTE: ["uber", "taxi", "posto", "combustivel", "gasolina",
                      "etanol", "diesel", "ipiranga", "shell", "petrobras",
                      "estacionamento", "pedagio", "metro", "onibus",
                      "autoposto"],
        .LAZER: ["cinema", "cinemark", "teatro", "show", "netflix", "spotify",
                 "parque", "boate", "ingresso"],
        .COMPRAS: ["farmacia", "drogaria", "drogasil", "magazine", "americanas",
                   "renner", "riachuelo", "amazon", "mercado livre",
                   "mercadolivre", "livraria", "perfumaria"]
    ]

    static func interpretar(linhas: [String]) -> GastoLocalExtraido {
        guard !linhas.isEmpty else { return GastoLocalExtraido() }

        return GastoLocalExtraido(
            titulo: encontrarTitulo(em: linhas),
            valor: encontrarValor(em: linhas),
            categoria: inferirCategoria(de: linhas)
        )
    }

    /// Escolhe o total da nota sem chutar: primeiro os rótulos fortes, depois
    /// "total" e só então os rótulos fracos. Se nada disso aparece, o fallback
    /// é o valor que se repete em linhas confiáveis — nunca o maior valor.
    static func encontrarValor(em linhas: [String]) -> Decimal? {
        let descartadas = linhas.map { linhaDescartadaComoFonteDeValor($0) }
        let inicioPagamento = inicioDoBlocoDePagamentoComDinheiroOuTroco(em: linhas)
        var candidatos: [CandidatoTotal] = []

        for (indice, linha) in linhas.enumerated() {
            guard !descartadas[indice],
                  let nivel = nivelDoRotulo(em: linha)
            else { continue }

            // No bloco "forma de pagamento" com dinheiro/troco, "valor pago"
            // é o dinheiro entregue, não o total da compra.
            if nivel == 3, let inicioPagamento, indice >= inicioPagamento {
                continue
            }

            guard let valor = valorDoRotulo(
                naLinha: indice, de: linhas, descartadas: descartadas, nivel: nivel
            )
            else { continue }

            candidatos.append(CandidatoTotal(valor: valor, nivel: nivel))
        }

        var escolhido: CandidatoTotal?
        for nivel in 1...3 {
            if let ultimoDoNivel = candidatos.filter({ $0.nivel == nivel }).last {
                escolhido = ultimoDoNivel
                break
            }
        }

        if let dinheiroTroco = dinheiroMenosTroco(em: linhas) {
            // A conta dinheiro − troco é mais forte que a hierarquia: se algum
            // rótulo chega nesse valor, ele é o total com mais confiança.
            if candidatos.contains(where: { mesmoValor($0.valor, dinheiroTroco.esperado) }) {
                return dinheiroTroco.esperado
            }

            // Se o rótulo escolhido era o dinheiro entregue e a diferença
            // aparece em outra linha confiável, ela é o total.
            if let escolhido,
               mesmoValor(escolhido.valor, dinheiroTroco.dinheiro),
               valorApareceEmLinhaValida(dinheiroTroco.esperado, em: linhas, descartadas: descartadas) {
                return dinheiroTroco.esperado
            }
        }

        if let escolhido { return escolhido.valor }

        return valorRepetido(em: linhas, descartadas: descartadas)
    }

    /// O rótulo usa o último valor da própria linha (o mais à direita). Sem
    /// valor nela, os níveis 1 e 2 procuram até duas linhas depois; o nível 3
    /// é fraco demais para isso — "Obrigado pela compra" não pode herdar o
    /// valor de um item das linhas seguintes.
    private static func valorDoRotulo(
        naLinha indice: Int, de linhas: [String], descartadas: [Bool], nivel: Int
    ) -> Decimal? {
        if let valor = valoresMonetarios(em: linhas[indice]).last {
            return valor
        }
        guard nivel < 3 else { return nil }

        for distancia in 1...2 {
            let outraLinha = indice + distancia
            guard outraLinha < linhas.count else { break }
            guard !descartadas[outraLinha] else { continue }

            if let valor = valoresMonetarios(em: linhas[outraLinha]).last {
                return valor
            }
        }

        return nil
    }

    /// 1: rótulos fortes; 2: "total" como palavra; 3: rótulos fracos.
    private static func nivelDoRotulo(em linha: String) -> Int? {
        let termos = termosNormalizados(de: linha)

        if rotulosNivel1.contains(where: { contemRotulo($0, em: termos) }) {
            return 1
        }
        if termos.contains("total") {
            return 2
        }
        if rotulosNivel3.contains(where: { contemRotulo($0, em: termos) }) {
            return 3
        }

        return nil
    }

    private static func contemRotulo(_ rotulo: String, em termos: [String]) -> Bool {
        contemSequencia(termosNormalizados(de: rotulo), em: termos)
    }

    /// Palavras normalizadas para as regras de valor. Além de tirar acento e
    /// caixa, `R$` vira `rs` para casar os rótulos "total r$"/"valor r$" como
    /// palavras inteiras.
    private static func termosNormalizados(de texto: String) -> [String] {
        let normalizado = normalizar(texto)
            .replacingOccurrences(of: "r$", with: " rs ")
        return palavrasDo(normalizado)
    }

    private static func linhaDescartadaComoFonteDeValor(_ linha: String) -> Bool {
        let termos = termosNormalizados(de: linha)

        // `aproximad*` cobre "aproximado/a/os/as"; "aprox." é a abreviatura
        // comum das notas ("valor aprox. dos tributos").
        if termos.contains(where: { $0.hasPrefix("aproximad") }) || termos.contains("aprox") {
            return true
        }

        return termosDescartadosDeValor.contains { contemSequencia($0, em: termos) }
    }

    /// Início de um bloco "forma(s) de pagamento" que tenha dinheiro ou troco.
    /// Rótulos fracos a partir daí são ambíguos: em NFC-e, "valor pago" nesse
    /// bloco costuma ser o dinheiro entregue.
    private static func inicioDoBlocoDePagamentoComDinheiroOuTroco(em linhas: [String]) -> Int? {
        for (indice, linha) in linhas.enumerated() {
            guard contemFormaDePagamento(em: linha) else { continue }

            for indiceRestante in indice..<linhas.count {
                let termos = termosNormalizados(de: linhas[indiceRestante])
                if termos.contains("dinheiro") || termos.contains("troco") || termos.contains("trocos") {
                    return indice
                }
            }
        }

        return nil
    }

    private static func contemFormaDePagamento(em linha: String) -> Bool {
        let termos = termosNormalizados(de: linha)
        return contemSequencia(["forma", "de", "pagamento"], em: termos)
            || contemSequencia(["formas", "de", "pagamento"], em: termos)
    }

    /// Lê dinheiro entregue e troco mesmo sendo linhas descartadas como fonte
    /// de valor. Sem uma linha "dinheiro", "valor pago"/"vlr pago" com troco
    /// cumpre esse papel (layout comum de NFC-e).
    private static func dinheiroMenosTroco(em linhas: [String]) -> DinheiroTroco? {
        var dinheiro: Decimal?
        var troco: Decimal?

        for linha in linhas {
            let termos = termosNormalizados(de: linha)
            guard let valor = valoresMonetarios(em: linha).last else { continue }

            if termos.contains("dinheiro") {
                dinheiro = valor
            }
            if termos.contains("troco") || termos.contains("trocos") {
                troco = valor
            }
        }

        guard let troco else { return nil }

        if dinheiro == nil {
            for linha in linhas {
                let termos = termosNormalizados(de: linha)
                guard contemRotulo("valor pago", em: termos) || contemRotulo("vlr pago", em: termos),
                      let valor = valoresMonetarios(em: linha).last
                else { continue }

                dinheiro = valor
            }
        }

        guard let dinheiro else { return nil }
        let esperado = dinheiro - troco
        guard esperado > 0 else { return nil }

        return DinheiroTroco(dinheiro: dinheiro, esperado: esperado)
    }

    private static func valorApareceEmLinhaValida(_ valor: Decimal, em linhas: [String], descartadas: [Bool]) -> Bool {
        for (indice, linha) in linhas.enumerated() {
            guard !descartadas[indice] else { continue }
            if valoresMonetarios(em: linha).contains(where: { mesmoValor($0, valor) }) {
                return true
            }
        }

        return false
    }

    /// Fallback sem rótulo: o total costuma aparecer também na forma de
    /// pagamento. Contamos uma vez por linha (um valor repetido dentro da
    /// mesma linha de item não é corroboração) e desempatamos pelo mais abaixo
    /// na nota. Sem repetição, preferimos campo vazio a chutar o maior valor.
    private static func valorRepetido(em linhas: [String], descartadas: [Bool]) -> Decimal? {
        var contagens: [Decimal: Int] = [:]
        var ultimasPosicoes: [Decimal: (linha: Int, posicao: Int)] = [:]

        for (indice, linha) in linhas.enumerated() {
            guard !descartadas[indice] else { continue }

            var vistosNaLinha: [Decimal] = []
            for (posicao, valor) in valoresMonetarios(em: linha).enumerated() {
                if !vistosNaLinha.contains(where: { mesmoValor($0, valor) }) {
                    contagens[valor, default: 0] += 1
                    vistosNaLinha.append(valor)
                }
                ultimasPosicoes[valor] = (linha: indice, posicao: posicao)
            }
        }

        let repetidos = contagens.filter { $0.value > 1 }
        guard let maiorRepeticao = repetidos.map({ $0.value }).max() else { return nil }

        var melhor: (valor: Decimal, linha: Int, posicao: Int)?
        for (valor, contagem) in repetidos where contagem == maiorRepeticao {
            guard let posicao = ultimasPosicoes[valor] else { continue }
            let candidato = (valor: valor, linha: posicao.linha, posicao: posicao.posicao)

            guard let atual = melhor else {
                melhor = candidato
                continue
            }

            let maisAbaixo = posicao.linha > atual.linha
            let mesmaLinha = posicao.linha == atual.linha
            let maisADireita = posicao.posicao > atual.posicao
            if maisAbaixo || (mesmaLinha && maisADireita) {
                melhor = candidato
            }
        }

        return melhor?.valor
    }

    private static func mesmoValor(_ a: Decimal, _ b: Decimal) -> Bool {
        var esquerda = a
        var direita = b
        return NSDecimalCompare(&esquerda, &direita) == .orderedSame
    }

    static func encontrarTitulo(em linhas: [String]) -> String? {
        // Palavra inteira: "rua" não derruba "Restaurante" nem "nota" derruba
        // "Notável". Só URL e abreviatura com ponto seguem casando por pedaço.
        let ruidoPalavra = ["cnpj", "cpf", "cupom", "fiscal", "nota", "extrato",
                            "rua", "avenida", "inscricao"]
        let ruidoPedaco = ["www", "http", "av."]

        for linha in linhas.prefix(8) {
            let limpa = linha.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizada = normalizar(limpa)
            let palavras = palavrasDo(normalizada)

            guard limpa.count >= 4,
                  limpa.contains(where: { $0.isLetter }),
                  ruidoPedaco.allSatisfy({ !normalizada.contains($0) }),
                  ruidoPalavra.allSatisfy({ !palavras.contains($0) }),
                  // Ignora linhas majoritariamente numericas (data, CNPJ, cupom).
                  limpa.filter({ $0.isNumber }).count * 2 < limpa.count
            else { continue }

            return String(formatarTitulo(limpa).prefix(40))
        }

        return nil
    }

    static func inferirCategoria(de linhas: [String]) -> Categoria? {
        let palavras = palavrasDo(normalizar(linhas.joined(separator: " ")))

        // Expressões de várias palavras casam como sequência de palavras e vêm
        // antes das palavras simples de todas as categorias — sem isso
        // "mercado livre" virava Alimentação pelo "mercado".
        for categoria in Categoria.allCases {
            guard let chaves = palavrasPorCategoria[categoria] else { continue }
            for chave in chaves {
                let termos = palavrasDo(normalizar(chave))
                guard termos.count > 1, contemSequencia(termos, em: palavras)
                else { continue }
                return categoria
            }
        }

        // Palavra simples só casa palavra inteira, ou com "s" no fim:
        // "pizza" casa "pizzas", mas "posto" não casa "impostos" nem
        // "uber" casa "uberlandia".
        for categoria in Categoria.allCases {
            guard let chaves = palavrasPorCategoria[categoria] else { continue }
            for chave in chaves where !chave.contains(" ") {
                if palavras.contains(where: { $0 == chave || $0 == chave + "s" }) {
                    return categoria
                }
            }
        }

        return nil
    }

    /// Quebra o texto normalizado em palavras: tudo que não é letra ou número
    /// separa ("MERCADOLIVRE*LOJA" → ["mercadolivre", "loja"]).
    static func palavrasDo(_ texto: String) -> [String] {
        texto.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func contemSequencia(_ termos: [String], em palavras: [String]) -> Bool {
        guard !termos.isEmpty, termos.count <= palavras.count else { return false }
        return (0...(palavras.count - termos.count)).contains { inicio in
            Array(palavras[inicio..<(inicio + termos.count)]) == termos
        }
    }

    static func valoresMonetarios(em linha: String) -> [Decimal] {
        // O valor não pode estar colado a outro dígito nem a ".", "," ou "/"
        // seguido de dígito — senão o CNPJ "12.345.678/0001-90" soltava
        // "12,34" e "5,67". O ponto final de frase ("R$ 12,50.") segue aceito.
        let padrao = #"(?<![\d.,/])(?:\d{1,3}(?:\.\d{3})+,\d{2}|\d+,\d{2}|\d+\.\d{2})(?!\d|[.,/]\d)"#

        guard let regex = try? NSRegularExpression(pattern: padrao) else { return [] }

        let range = NSRange(linha.startIndex..., in: linha)
        return regex.matches(in: linha, range: range).compactMap { match in
            guard let faixa = Range(match.range, in: linha) else { return nil }

            var texto = String(linha[faixa])

            if texto.contains(",") {
                texto = texto.replacingOccurrences(of: ".", with: "")
                texto = texto.replacingOccurrences(of: ",", with: ".")
            }

            guard let valor = Decimal(string: texto), valor > 0 else { return nil }
            return valor
        }
    }

    static func formatarTitulo(_ texto: String) -> String {
        guard texto == texto.uppercased() else { return texto }

        return texto
            .split(separator: " ")
            .map { $0.capitalized }
            .joined(separator: " ")
    }

    static func normalizar(_ texto: String) -> String {
        texto.folding(options: [.diacriticInsensitive, .caseInsensitive],
                      locale: Locale(identifier: "pt_BR"))
    }
}
