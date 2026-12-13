//
//  ComprovanteOCRLocal.swift
//  SoftexVamo
//

import Foundation
import UIKit
import Vision

nonisolated struct LeituraLocalComprovante: Sendable {
    var extraido: GastoLocalExtraido
    var trechos: [TrechoOCR]
    var linhas: [String]
}

nonisolated enum ComprovanteOCRLocal {

    static func extrair(de image: UIImage) async -> GastoLocalExtraido {
        await lerCompleto(de: image).extraido
    }

    static func lerCompleto(de image: UIImage) async -> LeituraLocalComprovante {
        guard let trechos = await reconhecerTrechos(em: image) else {
            return LeituraLocalComprovante(extraido: GastoLocalExtraido(), trechos: [], linhas: [])
        }

        let linhas = AgrupadorDeLinhas.agrupar(trechos)
        return LeituraLocalComprovante(
            extraido: InterpretadorComprovante.interpretar(linhas: linhas),
            trechos: trechos,
            linhas: linhas
        )
    }

    private static func reconhecerTrechos(em image: UIImage) async -> [TrechoOCR]? {
        guard let cgImage = image.cgImage else { return nil }

        return await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, _ in
                let observacoes = request.results as? [VNRecognizedTextObservation] ?? []

                let trechos = observacoes.compactMap { observacao -> TrechoOCR? in
                    guard let texto = observacao.topCandidates(1).first?.string else { return nil }
                    let caixa = observacao.boundingBox

                    return TrechoOCR(
                        texto: texto,
                        x: Double(caixa.minX),
                        y: 1 - Double(caixa.maxY),
                        largura: Double(caixa.width),
                        altura: Double(caixa.height)
                    )
                }

                continuation.resume(returning: trechos)
            }

            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["pt-BR", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }

}
