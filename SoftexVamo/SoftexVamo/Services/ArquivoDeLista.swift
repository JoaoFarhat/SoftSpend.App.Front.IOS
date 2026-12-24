//
//  ArquivoDeLista.swift
//  SoftexVamo
//
//  Regras de arquivo das listas JSON pequenas fora do SwiftData (a fila de
//  compras e a lista de cartões do Apple Pay).
//

import Foundation
import os

/// Lista JSON pequena guardada num arquivo, com as regras compartilhadas da
/// fila "sem viagem" e dos cartões do Apple Pay:
///
/// - arquivo ausente lê como lista vazia, sem derrubar o app;
/// - JSON que não decodifica é movido para
///   `<arquivo>.corrompido-<data>-<uuid>` (`QuarentenaArquivo`) e lê como
///   lista vazia — sobrescrever direto perderia os itens de todos os usuários.
///   Se o move falha, lança: o arquivo ruim não pode ficar para ser
///   sobrescrito na próxima gravação;
/// - arquivo que existe mas não lê (permissão, I/O) **lança**: ler como vazio
///   deixaria a próxima gravação apagar a lista inteira;
/// - gravação é atômica;
/// - ler+regravar é serializado pela trava exposta em `comTrava`.
///
/// `lerTrancado` e `gravar` **não** pegam a trava de propósito: quem chama
/// precisa usar `comTrava` em volta da sequência inteira, para uma leitura
/// seguida de gravação não correr com outra. O log nunca leva valor, nome de
/// loja ou de cartão — só o `nomeNoLog` fixo da lista, o nome do arquivo de
/// quarentena e o erro do sistema.
nonisolated final class ArquivoDeLista<Item: Codable> {
    /// Arquivo JSON da lista.
    let arquivo: URL

    /// Nome fixo da lista nas mensagens de log ("Fila", "Lista de cartões").
    private let nomeNoLog: String

    /// Serializa ler+regravar o arquivo inteiro.
    private let trava = NSLock()

    private let logger = Logger(subsystem: "br.com.softspend", category: "ArquivoDeLista")

    init(arquivo: URL, nomeNoLog: String) {
        self.arquivo = arquivo
        self.nomeNoLog = nomeNoLog
    }

    /// Roda `corpo` sob a trava do arquivo. Toda sequência que lê e regrava a
    /// lista precisa passar por aqui; sem serializar, duas ações mexendo ao
    /// mesmo tempo perderiam itens.
    @discardableResult
    func comTrava<T>(_ corpo: () throws -> T) rethrows -> T {
        trava.lock()
        defer { trava.unlock() }
        return try corpo()
    }

    /// Lê o arquivo, já chamado sob `comTrava`. Ausente lê como lista vazia.
    /// Corrompido (JSON que não decodifica) é movido para
    /// `….corrompido-<data>-<uuid>` — guarda os itens dos outros usuários em
    /// vez de sobrescrever — e lê como lista vazia. Arquivo que existe mas não
    /// lê (permissão, I/O) **lança**: tratar como vazio deixaria a próxima
    /// gravação apagar a lista inteira.
    func lerTrancado() throws -> [Item] {
        let dados: Data
        do {
            dados = try Data(contentsOf: arquivo)
        } catch {
            guard FileManager.default.fileExists(atPath: arquivo.path) else {
                return []
            }
            throw error
        }
        guard let lista = try? JSONDecoder().decode([Item].self, from: dados) else {
            try quarentenar()
            return []
        }
        return lista
    }

    /// Regrava a lista inteira com escrita atômica, já chamado sob `comTrava`.
    func gravar(_ lista: [Item]) throws {
        let dados = try JSONEncoder().encode(lista)
        try dados.write(to: arquivo, options: .atomic)
    }

    /// Move o arquivo ilegível para
    /// `<nome>.corrompido-<yyyyMMdd-HHmmss>-<uuid>` (`QuarentenaArquivo` —
    /// nome único mesmo no mesmo segundo) e poda as cópias além das mais
    /// novas. Se o move falha, lança — o arquivo ruim não pode ficar para
    /// ser sobrescrito na próxima gravação.
    private func quarentenar() throws {
        let copia = QuarentenaArquivo.destino(para: arquivo, em: .now)
        do {
            try FileManager.default.moveItem(at: arquivo, to: copia)
            logger.error("\(self.nomeNoLog, privacy: .public) corrompida movida para \(copia.lastPathComponent, privacy: .public)")
        } catch {
            logger.error("\(self.nomeNoLog, privacy: .public) corrompida; não deu para mover: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        QuarentenaArquivo.podar(de: arquivo)
    }
}
