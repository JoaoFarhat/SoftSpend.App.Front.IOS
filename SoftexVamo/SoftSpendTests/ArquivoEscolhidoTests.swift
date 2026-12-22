import Testing
import Foundation
import UIKit
@testable import SoftSpend

@MainActor
struct ArquivoEscolhidoTests {
    func arquivoTemporario(nome: String, tamanho: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("arquivo-\(UUID().uuidString)-\(nome)")
        try Data(count: tamanho).write(to: url)
        return url
    }

    func png(largura: Int, altura: Int) throws -> Data {
        let formato = UIGraphicsImageRendererFormat.default()
        formato.scale = 1
        let tamanho = CGSize(width: largura, height: altura)
        let imagem = UIGraphicsImageRenderer(size: tamanho, format: formato).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: tamanho))
        }
        return try #require(imagem.pngData())
    }

    @Test func pdfAcimaDoTetoDaErroDeTamanho() throws {
        let url = try arquivoTemporario(nome: "nota.pdf", tamanho: NotaFiscal.tamanhoMaximo + 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let aberto = NotaFiscal.abrir(url)

        guard case .erro(let mensagem) = aberto else {
            Issue.record("esperava o erro do PDF acima do teto")
            return
        }
        #expect(mensagem == "O PDF passa do tamanho máximo permitido.")
    }

    @Test func lerLimitadoDevolveNoMaximoLimiteMaisUmByte() throws {
        let limite = 1 * 1024 * 1024
        let url = try arquivoTemporario(nome: "nota.bin", tamanho: 3 * 1024 * 1024)
        defer { try? FileManager.default.removeItem(at: url) }

        let dados = try #require(ArquivoEscolhido.lerLimitado(url, limite: limite))

        #expect(dados.count == limite + 1)
    }

    @Test func imagemMaiorQueOTetoDecodificaComMaiorLado4096() throws {
        let dados = try png(largura: 6000, altura: 3000)

        let imagem = try #require(ArquivoEscolhido.imagemDecodificada(dados))

        #expect(imagem.size.width == 4096)
        #expect(imagem.size.height == 2048)
        #expect(imagem.size.width / imagem.size.height == 2)
    }

    @Test func imagemAbaixoDoTetoDecodificaNoTamanhoOriginal() throws {
        let dados = try png(largura: 800, altura: 600)

        let imagem = try #require(ArquivoEscolhido.imagemDecodificada(dados))

        #expect(imagem.size == CGSize(width: 800, height: 600))
    }

    @Test func csvAcimaDoTetoDaMuitoGrandeNaFatura() throws {
        let url = try arquivoTemporario(
            nome: "fatura.csv",
            tamanho: ArquivoFatura.tamanhoMaximoTexto + 1
        )
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(throws: ArquivoFatura.Erro.muitoGrande(limiteMB: 2)) {
            _ = try ArquivoFatura.abrir(url)
        }
    }
}
