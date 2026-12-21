import Foundation
import ImageIO
import UIKit

nonisolated enum ArquivoEscolhido {
    enum LeituraLimitada {
        case dados(Data)
        case acimaDoLimite
        case ilegivel
    }

    static let ladoMaximoDecodificado = 4096

    static func tamanho(em url: URL) -> Int? {
        guard let valores = try? url.resourceValues(forKeys: [.fileSizeKey]) else { return nil }
        return valores.fileSize
    }

    static func lerRespeitandoTeto(_ url: URL, limite: Int) -> LeituraLimitada {
        if let tamanhoNoDisco = tamanho(em: url), tamanhoNoDisco > limite {
            return .acimaDoLimite
        }
        guard let dados = lerLimitado(url, limite: limite) else { return .ilegivel }
        guard dados.count <= limite else { return .acimaDoLimite }
        return .dados(dados)
    }

    static func lerLimitado(_ url: URL, limite: Int) -> Data? {
        do {
            let arquivo = try FileHandle(forReadingFrom: url)
            defer { try? arquivo.close() }
            return try lerLimitado(arquivo, limite: limite)
        } catch {
            return nil
        }
    }

    static func lerLimitado(_ arquivo: FileHandle, limite: Int) throws -> Data {
        let teto = limite + 1
        var dados = Data()
        while dados.count < teto {
            let faltam = teto - dados.count
            let bloco = try arquivo.read(upToCount: min(64 * 1024, faltam)) ?? Data()
            if bloco.isEmpty { break }
            dados.append(bloco)
        }
        return dados
    }

    static func imagemDecodificada(_ dados: Data, ladoMaximo: Int = ladoMaximoDecodificado) -> UIImage? {
        let opcoesFonte: [String: Any] = [kCGImageSourceShouldCache as String: false]
        let opcoes: [String: Any] = [
            kCGImageSourceThumbnailMaxPixelSize as String: ladoMaximo,
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceShouldCacheImmediately as String: true,
        ]
        guard let fonte = CGImageSourceCreateWithData(dados as CFData, opcoesFonte as CFDictionary),
              let imagem = CGImageSourceCreateThumbnailAtIndex(fonte, 0, opcoes as CFDictionary)
        else { return nil }
        return UIImage(cgImage: imagem)
    }
}
