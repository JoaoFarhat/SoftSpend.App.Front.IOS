//
//  AgrupadorDeLinhas.swift
//  SoftexVamo
//

import Foundation

/// Trecho reconhecido pelo OCR, já normalizado para a origem no topo da
/// imagem (`y` cresce para baixo). É a fronteira pura entre Vision/ML Kit e a
/// montagem das linhas do comprovante.
nonisolated struct TrechoOCR: Equatable, Codable, Sendable {
    var texto: String
    var x: Double       // borda esquerda, 0...1
    var y: Double       // borda de cima, 0...1, cresce para baixo
    var largura: Double
    var altura: Double
}

/// Junta os trechos do OCR em linhas visuais. Função pura: não conhece Vision,
/// ML Kit, imagem ou aparelho, para a regra ser testada no CI e espelhada igual
/// no Android.
nonisolated enum AgrupadorDeLinhas {

    /// Compensação do arredondamento binário de `Double`: 50% exatos na fixture
    /// não podem virar 49,999999999999% e abrir uma segunda linha.
    private static let toleranciaDoLimiar = 1e-12

    static func agrupar(_ trechos: [TrechoOCR]) -> [String] {
        let limpos = trechos.compactMap { trecho -> TrechoOCR? in
            let texto = trecho.texto.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !texto.isEmpty else { return nil }

            var limpo = trecho
            limpo.texto = texto
            return limpo
        }

        let ordenados = limpos.sorted {
            if centroY($0) != centroY($1) { return centroY($0) < centroY($1) }
            if $0.x != $1.x { return $0.x < $1.x }
            return $0.texto < $1.texto
        }

        var linhas: [[TrechoOCR]] = []
        for trecho in ordenados {
            if let indice = indiceDaLinha(de: trecho, em: linhas) {
                linhas[indice].append(trecho)
            } else {
                linhas.append([trecho])
            }
        }

        return linhas.enumerated()
            .sorted { primeira, segunda in
                let centroPrimeira = centroMedioY(primeira.element)
                let centroSegunda = centroMedioY(segunda.element)
                if centroPrimeira != centroSegunda { return centroPrimeira < centroSegunda }
                return primeira.offset < segunda.offset
            }
            .map { par in
                par.element
                    .sorted {
                        if $0.x != $1.x { return $0.x < $1.x }
                        return $0.texto < $1.texto
                    }
                    .map(\.texto)
                    .joined(separator: " ")
            }
    }

    /// Procura a primeira linha cujo vizinho horizontal mais próximo tem
    /// sobreposição vertical de pelo menos metade da menor altura. Comparar com
    /// o vizinho — e não com uma média da linha — acompanha uma foto inclinada,
    /// em que o texto desce aos poucos da esquerda para a direita.
    private static func indiceDaLinha(de trecho: TrechoOCR, em linhas: [[TrechoOCR]]) -> Int? {
        for (indice, linha) in linhas.enumerated() {
            guard let vizinho = linha.min(by: {
                abs($0.x - trecho.x) < abs($1.x - trecho.x)
            }) else { continue }

            if sobreposicaoVertical(trecho, vizinho) >= 0.5 - toleranciaDoLimiar {
                return indice
            }
        }

        return nil
    }

    /// Fração da menor altura coberta pela interseção vertical dos trechos.
    private static func sobreposicaoVertical(_ a: TrechoOCR, _ b: TrechoOCR) -> Double {
        let menorAltura = min(a.altura, b.altura)
        guard menorAltura > 0 else { return 0 }

        let interseccao = min(a.y + a.altura, b.y + b.altura) - max(a.y, b.y)
        return max(0, interseccao) / menorAltura
    }

    private static func centroY(_ trecho: TrechoOCR) -> Double {
        trecho.y + trecho.altura / 2
    }

    private static func centroMedioY(_ linha: [TrechoOCR]) -> Double {
        linha.map { centroY($0) }.reduce(0, +) / Double(linha.count)
    }
}
