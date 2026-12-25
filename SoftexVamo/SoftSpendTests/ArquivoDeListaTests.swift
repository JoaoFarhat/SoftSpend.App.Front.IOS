import Testing
import Foundation
@testable import SoftSpend

/// Regras compartilhadas dos arquivos JSON pequenos fora do SwiftData
/// (`Services/ArquivoDeLista.swift`): pasta temporária por teste.
@MainActor
struct ArquivoDeListaTests {
    nonisolated struct ItemDeTeste: Codable, Equatable, Sendable {
        var id: UUID
        var numero: Int
    }

    let pasta: URL
    let arquivo: URL
    let lista: ArquivoDeLista<ItemDeTeste>

    init() throws {
        pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("arquivo-de-lista-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        arquivo = pasta.appendingPathComponent("lista.json")
        lista = ArquivoDeLista<ItemDeTeste>(arquivo: arquivo, nomeNoLog: "Lista de teste")
    }

    private func ler() throws -> [ItemDeTeste] {
        return try lista.comTrava {
            try lista.lerTrancado()
        }
    }

    private func gravar(_ itens: [ItemDeTeste]) throws {
        try lista.comTrava {
            try lista.gravar(itens)
        }
    }

    /// Arquivo ausente lê como lista vazia e a leitura não cria arquivo.
    @Test func arquivoAusenteLeComoVazioSemCriarArquivo() throws {
        #expect(try ler().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: arquivo.path))
    }

    /// JSON corrompido vai para `.corrompido-*` com o conteúdo preservado e
    /// lê como lista vazia; a próxima gravação cria um arquivo novo.
    @Test func jsonCorrompidoVaiParaQuarentenaELeComoVazio() throws {
        try Data("lixo não-json".utf8).write(to: arquivo)

        #expect(try ler().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: arquivo.path))

        let copias = try FileManager.default.contentsOfDirectory(
            at: pasta,
            includingPropertiesForKeys: nil
        ).filter {
            $0.lastPathComponent.hasPrefix("\(arquivo.lastPathComponent).corrompido-")
        }
        try #require(copias.count == 1)
        #expect(try String(contentsOf: copias[0], encoding: .utf8) == "lixo não-json")

        let item = ItemDeTeste(id: UUID(), numero: 42)
        try gravar([item])
        #expect(try ler() == [item])
    }

    /// Arquivo que existe mas não lê (permissão) lança em vez de virar lista
    /// vazia — assim nenhum chamador grava `[]` por cima dos itens guardados.
    /// Voltada a permissão, o arquivo continua byte a byte como estava.
    @Test func arquivoQueExisteMasNaoLeLancaSemGravarPorCima() throws {
        let item = ItemDeTeste(id: UUID(), numero: 42)
        try gravar([item])
        let antes = try Data(contentsOf: arquivo)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: arquivo.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: arquivo.path)
        }

        #expect(throws: (any Error).self) {
            _ = try ler()
        }

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: arquivo.path)
        #expect(try Data(contentsOf: arquivo) == antes)
        #expect(try ler() == [item])
    }
}
