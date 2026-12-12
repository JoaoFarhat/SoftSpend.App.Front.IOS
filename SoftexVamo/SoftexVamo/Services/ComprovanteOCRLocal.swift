//
//  ComprovanteOCRLocal.swift
//  SoftexVamo
//

import Foundation
import UIKit
import Vision

enum ComprovanteOCRLocal {

    static func extrair(de image: UIImage) async -> GastoLocalExtraido {
        guard let linhas = await reconhecerTexto(em: image) else {
            return GastoLocalExtraido()
        }

        return InterpretadorComprovante.interpretar(linhas: linhas)
    }

    private static func reconhecerTexto(em image: UIImage) async -> [String]? {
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

                continuation.resume(returning: AgrupadorDeLinhas.agrupar(trechos))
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
