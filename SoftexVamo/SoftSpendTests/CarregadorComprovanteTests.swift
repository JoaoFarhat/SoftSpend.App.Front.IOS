import Testing
import Foundation
import UIKit
@testable import SoftSpend

/// A tela de detalhe pode ser re-renderizada por qualquer mudança de estado;
/// as chamadas repetidas ao carregador simulam esses renders. A nota só pode
/// passar por `lerComprovante` na primeira.
struct CarregadorComprovanteTests {
    @Test func lerComprovanteRodaUmaVezPorAberturaMesmoComVariasRenderizacoes() async throws {
        let chave = ArmazemDeChaveFalso.chaveAleatoria()
        let cifrador = ComprovanteCrypto(armazem: ArmazemDeChaveFalso(chave: chave))
        let nota = try jpegDeTeste()
        let cifrada = try cifrador.criptografar(nota)

        let armazem = ArmazemDeChaveFalso(chave: chave)
        let crypto = ComprovanteCrypto(armazem: armazem)
        let carregador = CarregadorComprovante()
        let id = UUID()
        var leituras: [LeituraComprovanteLocal] = []

        for _ in 0..<6 {
            leituras.append(await carregador.carregar(
                id: id,
                dadosCriptografados: cifrada,
                crypto: crypto
            ))
        }

        // Cada `lerComprovante` consulta a chave uma vez; se a imagem fosse
        // decifrada de novo a cada render, `buscas` acompanharia as 6 chamadas.
        #expect(armazem.buscas == 1)
        #expect(leituras.count == 6)
        #expect(leituras.allSatisfy { $0.situacao == .legivel })
        #expect(leituras.allSatisfy { $0.imagem != nil })
    }

    /// Anexar/descartar durante a leitura muda a geração: a resposta velha
    /// não sobrescreve o resultado que `guardar` já gravou.
    @Test func guardarDuranteLeituraEmVooValeMaisQueARespostaVelha() async throws {
        let chave = ArmazemDeChaveFalso.chaveAleatoria()
        let cifrador = ComprovanteCrypto(armazem: ArmazemDeChaveFalso(chave: chave))
        let cifrada = try cifrador.criptografar(jpegDeTeste())
        let armazem = ArmazemDeChaveFalso(chave: chave)
        let trava = armazem.segurarProximaBusca()
        defer { trava.liberar() }
        let crypto = ComprovanteCrypto(armazem: armazem)
        let carregador = CarregadorComprovante()
        let id = UUID()

        let leituraEmVoo = Task {
            await carregador.carregar(id: id, dadosCriptografados: cifrada, crypto: crypto)
        }
        try #require(await trava.aguardarChegada())
        let guardada = LeituraComprovanteLocal(situacao: .semNota, imagem: nil)
        await carregador.guardar(guardada, id: id)
        trava.liberar()

        let depoisDaDisputa = await leituraEmVoo.value
        let relida = await carregador.carregar(id: id, dadosCriptografados: cifrada, crypto: crypto)
        #expect(depoisDaDisputa.situacao == .semNota)
        #expect(relida.situacao == .semNota)
    }

    @Test func chaveIndisponivelNaoViraNotaIlegivel() async throws {
        let chave = ArmazemDeChaveFalso.chaveAleatoria()
        let cifrador = ComprovanteCrypto(armazem: ArmazemDeChaveFalso(chave: chave))
        let cifrada = try cifrador.criptografar(Data("nota".utf8))
        let armazem = ArmazemDeChaveFalso(chave: chave)
        armazem.indisponivel = true

        let leitura = await CarregadorComprovante().carregar(
            id: UUID(),
            dadosCriptografados: cifrada,
            crypto: ComprovanteCrypto(armazem: armazem)
        )

        #expect(leitura.situacao == .chaveIndisponivel)
        #expect(leitura.imagem == nil)
    }

    private func jpegDeTeste() throws -> Data {
        let formato = UIGraphicsImageRendererFormat()
        formato.scale = 1
        let tamanho = CGSize(width: 8, height: 8)
        let imagem = UIGraphicsImageRenderer(size: tamanho, format: formato).image { contexto in
            UIColor.white.setFill()
            contexto.cgContext.fill(CGRect(origin: .zero, size: tamanho))
        }
        return try #require(imagem.jpegData(compressionQuality: 0.9))
    }
}
