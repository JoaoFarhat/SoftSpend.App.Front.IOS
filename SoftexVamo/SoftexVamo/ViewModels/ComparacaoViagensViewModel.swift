//
//  ComparacaoViagensViewModel.swift
//  SoftSpend
//
//  Modelo da tela "Comparar viagens": monta os números prontos para a view,
//  sem rede. O carregamento recebe a busca ao banco por
//  parâmetro — a tela passa `CiclosLocais.vivosOuErro` dentro do `.task`.
//

import Foundation
import Combine
import SwiftUI

/// Uma categoria da viagem com a parte inteira que a tela mostra.
nonisolated struct CategoriaDaComparacao: Identifiable, Equatable, Sendable {
    let categoria: Categoria
    let valor: Decimal
    let porcentagem: Int

    var id: Categoria { categoria }
}

/// Segmento de uma barra empilhada do gráfico. O `valor` segue em `Decimal`;
/// a conversão para o tipo do gráfico acontece só no desenho.
nonisolated struct SegmentoComparacao: Identifiable, Equatable, Sendable {
    let viagemId: UUID
    /// Chave única da barra (o id da viagem), para duas cidades com o mesmo
    /// nome não virarem uma só posição no eixo.
    let chaveViagem: String
    let categoria: Categoria
    let valor: Decimal

    var id: String { "\(chaveViagem)-\(categoria.rawValue)" }

    /// Só para o Swift Charts; nenhuma conta de dinheiro é feita com ele.
    var valorGrafico: Double {
        NSDecimalNumber(decimal: valor).doubleValue
    }
}

/// Uma viagem pronta para a tabela, para o gráfico e para o VoiceOver.
nonisolated struct ViagemNaComparacao: Identifiable, Equatable, Sendable {
    let id: UUID
    let titulo: String
    let tituloCurto: String
    let chaveGrafico: String
    let dias: Int
    let gastoTotal: Decimal
    let mediaPorDia: Decimal
    let diasAcimaDaDiaria: Int
    /// Na ordem fixa de `Categoria.allCases`, para as pilhas terem a mesma ordem.
    let segmentos: [SegmentoComparacao]
    /// Em ordem decrescente de valor, para o texto de porcentagens.
    let categorias: [CategoriaDaComparacao]

    var textoDias: String {
        dias == 1 ? "1 dia" : "\(dias) dias"
    }

    var textoDiasAcima: String {
        switch diasAcimaDaDiaria {
        case 0: return "Nenhum dia acima da diária"
        case 1: return "1 dia acima da diária"
        default: return "\(diasAcimaDaDiaria) dias acima da diária"
        }
    }

    /// "Alimentação 42% · Transporte 30%". As partes já vêm do arredondamento
    /// de maior resto e somam 100 quando há gasto positivo.
    var textoPorcentagens: String {
        categorias.map { "\($0.categoria.localizedName) \($0.porcentagem)%" }
            .joined(separator: " · ")
    }

    /// O mesmo texto dos dias acima já na forma usada no meio da frase.
    var textoDiasAcimaEmMinuscula: String {
        textoDiasAcima.lowercased()
    }

    /// A frase única lida pelo VoiceOver: total e média sempre entram, como na
    /// especificação da tela.
    var descricaoAcessivel: String {
        let acima = textoDiasAcimaEmMinuscula
        var texto = "\(tituloCurto), \(textoDias), total \(formatarBRL(gastoTotal)), média \(formatarBRL(mediaPorDia)) por dia, \(acima)."
        if let maior = categorias.first {
            texto += " Maior categoria: \(maior.categoria.localizedName), \(maior.porcentagem)%."
        }
        return texto
    }
}

/// O que a tela precisa depois da leitura local: as viagens comparáveis e o
/// aviso das que ficaram de fora por estarem incompletas neste aparelho.
nonisolated struct ModeloComparacaoViagens: Equatable, Sendable {
    let viagens: [ViagemNaComparacao]
    let incompletas: Int

    /// Comparação é entre pelo menos duas viagens; com 0 ou 1 a tela mostra o
    /// estado vazio da especificação.
    var comparavel: Bool { viagens.count >= 2 }

    var segmentos: [SegmentoComparacao] {
        viagens.flatMap(\.segmentos)
    }

    var avisoIncompletas: String? {
        guard incompletas > 0 else { return nil }
        if incompletas == 1 {
            return "1 viagem ficou de fora porque os dados dela ainda não estão completos neste iPhone."
        }
        return "\(incompletas) viagens ficaram de fora porque os dados delas ainda não estão completos neste iPhone."
    }

    func viagem(id: UUID?) -> ViagemNaComparacao? {
        guard let id else { return nil }
        return viagens.first { $0.id == id }
    }

    func rotulo(paraChave chave: String) -> String? {
        viagens.first { $0.chaveGrafico == chave }?.tituloCurto
    }

    func chave(noIndice indice: Int) -> String? {
        guard viagens.indices.contains(indice) else { return nil }
        return viagens[indice].chaveGrafico
    }

    func id(paraChave chave: String) -> UUID? {
        viagens.first { $0.chaveGrafico == chave }?.id
    }

    /// Índice da barra tocada no gráfico. `x` já está dentro da área do
    /// gráfico; fora dela (ou com largura inválida) não há seleção.
    static func indiceDaBarra(x: CGFloat, largura: CGFloat, quantidade: Int) -> Int? {
        guard x >= 0, x < largura, largura > 0, quantidade > 0 else { return nil }
        return min(Int(x / largura * CGFloat(quantidade)), quantidade - 1)
    }

    /// Nos tamanhos de letra de acessibilidade, os pares título/total e
    /// dias/média deixam de ficar lado a lado e sobem um por linha.
    static func empilharLinha(_ tamanho: DynamicTypeSize) -> Bool {
        tamanho.isAccessibilitySize
    }

    /// Aplica primeiro a regra de dados completos e só depois o
    /// `ComparacaoViagens.comparar`: uma viagem encerrada cuja soma dos gastos
    /// vivos não bate com o `gasto_total` fica fora, com aviso, em vez de
    /// mostrar uma média calculada sobre uma leitura incompleta.
    static func montar(_ ciclos: [CicloSoftex], hoje: Date,
                       calendario: Calendar) -> ModeloComparacaoViagens {
        var completas: [CicloSoftex] = []
        var incompletas = 0
        for ciclo in ciclos {
            if ComparacaoViagens.viagemIncompletaParaComparacao(ciclo, hoje: hoje, calendario: calendario) {
                incompletas += 1
            } else {
                completas.append(ciclo)
            }
        }

        let comparadas = ComparacaoViagens.comparar(completas, hoje: hoje, calendario: calendario)
        let viagens = comparadas.map { comparada -> ViagemNaComparacao in
            let chave = comparada.cicloId.uuidString
            let segmentos = Categoria.allCases.compactMap { categoria -> SegmentoComparacao? in
                guard let valor = comparada.porCategoria[categoria], valor > 0 else { return nil }
                return SegmentoComparacao(viagemId: comparada.cicloId, chaveViagem: chave,
                                          categoria: categoria, valor: valor)
            }
            let nome = nomeCidade(comparada.titulo)
            return ViagemNaComparacao(
                id: comparada.cicloId,
                titulo: comparada.titulo,
                tituloCurto: nome.isEmpty ? comparada.titulo : nome,
                chaveGrafico: chave,
                dias: comparada.dias,
                gastoTotal: comparada.gastoTotal,
                mediaPorDia: comparada.mediaPorDia,
                diasAcimaDaDiaria: comparada.diasAcimaDaDiaria,
                segmentos: segmentos,
                categorias: porcentagens(comparada.porCategoria)
            )
        }
        return ModeloComparacaoViagens(viagens: viagens, incompletas: incompletas)
    }

    /// Percentuais inteiros pelo método do maior resto: primeiro o chão de
    /// cada parte; os pontos que faltam vão para os maiores restos, com
    /// desempate determinístico pelo valor e pela ordem das categorias. Só
    /// categorias com valor positivo entram e o divisor é a soma delas — um
    /// estorno negativo não infla as partes além de 100. A soma final é 100.
    static func porcentagens(_ porCategoria: [Categoria: Decimal]) -> [CategoriaDaComparacao] {
        let total = porCategoria.values.filter { $0 > 0 }.reduce(0, +)
        guard total > 0 else { return [] }
        var brutas: [(categoria: Categoria, valor: Decimal, base: Int, resto: Decimal)] = []
        for categoria in Categoria.allCases {
            guard let valor = porCategoria[categoria], valor > 0 else { continue }
            let exata = valor * 100 / total
            var exataMutavel = exata
            var inteiro = Decimal()
            NSDecimalRound(&inteiro, &exataMutavel, 0, .down)
            let base = NSDecimalNumber(decimal: inteiro).intValue
            brutas.append((categoria, valor, base, exata - inteiro))
        }
        guard !brutas.isEmpty else { return [] }

        let faltam = 100 - brutas.reduce(0) { $0 + $1.base }
        var extras: [Categoria: Int] = [:]
        if faltam > 0 {
            let porMaiorResto = brutas.sorted { a, b in
                if a.resto != b.resto { return a.resto > b.resto }
                if a.valor != b.valor { return a.valor > b.valor }
                return ordem(a.categoria) < ordem(b.categoria)
            }
            for indice in 0..<faltam {
                let categoria = porMaiorResto[indice % porMaiorResto.count].categoria
                extras[categoria, default: 0] += 1
            }
        }

        return brutas.map { item in
            CategoriaDaComparacao(categoria: item.categoria, valor: item.valor,
                                  porcentagem: item.base + (extras[item.categoria] ?? 0))
        }
        .sorted { a, b in
            if a.valor != b.valor { return a.valor > b.valor }
            if a.porcentagem != b.porcentagem { return a.porcentagem > b.porcentagem }
            return ordem(a.categoria) < ordem(b.categoria)
        }
    }

    private static func ordem(_ categoria: Categoria) -> Int {
        Categoria.allCases.firstIndex(of: categoria) ?? Int.max
    }
}

/// Estado da tela, separado para os testes compararem o erro sem depender da view.
nonisolated enum EstadoComparacaoViagens: Equatable {
    case carregando
    case erro(String)
    case pronto(ModeloComparacaoViagens)
}

@MainActor
final class ComparacaoViagensViewModel: ObservableObject {
    static let mensagemErroLeitura = FrasesDeErroLocal.leitura

    @Published private(set) var estado: EstadoComparacaoViagens = .carregando
    @Published private(set) var selecionada: UUID?

    /// Lê as viagens com a busca recebida. A chamada é síncrona porque o
    /// `ModelContext` pertence ao MainActor; a tela a faz dentro de `.task`,
    /// nunca no `body` nem a partir de `allCiclos`.
    func carregar(hoje: Date, calendario: Calendar,
                  buscarCiclos: () throws -> [CicloSoftex]) {
        do {
            let modelo = ModeloComparacaoViagens.montar(try buscarCiclos(), hoje: hoje,
                                                        calendario: calendario)
            if let selecionada, !modelo.viagens.contains(where: { $0.id == selecionada }) {
                self.selecionada = nil
            }
            estado = .pronto(modelo)
        } catch {
            selecionada = nil
            estado = .erro(Self.mensagemErroLeitura)
        }
    }

    /// Barra ou linha tocada: a primeira vez destaca; repetir tira o destaque.
    func alternarSelecao(_ id: UUID) {
        selecionada = selecionada == id ? nil : id
    }

    func opacidade(para id: UUID) -> Double {
        guard let selecionada else { return 1 }
        return selecionada == id ? 1 : 0.4
    }

}
