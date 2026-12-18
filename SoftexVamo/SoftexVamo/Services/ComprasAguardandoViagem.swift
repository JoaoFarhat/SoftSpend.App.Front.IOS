//
//  ComprasAguardandoViagem.swift
//  SoftexVamo
//
//  Fila "sem viagem" das compras do Apple Pay (§1.5 de
//  docs/cartao-sem-open-finance.md).
//

import Foundation
import os

/// Compra do Apple Pay que chegou sem viagem aberta. Fica na fila até o usuário
/// lançar numa viagem ou descartar; nunca sai sozinha por tempo.
nonisolated struct CompraAguardandoViagem: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var userId: String
    var valor: Decimal
    var estabelecimento: String
    var cartao: String?
    var categoria: Categoria
    var recebidaEm: Date
}

/// A fila é um arquivo JSON em `Application Support/compras-apple-pay.json`,
/// com escrita atômica — fora do SwiftData de propósito: mudar um `@Model`
/// exigiria congelar o schema V1 e criar o V2 com migração, custo e risco
/// grandes para uma lista pequena e passageira.
///
/// O arquivo usa a proteção padrão do iOS (disponível depois do primeiro
/// desbloqueio), para a ação "Registrar gasto" rodar com o aparelho trancado.
/// Arquivo ausente lê como lista vazia, sem derrubar o app. Arquivo corrompido
/// é movido para `compras-apple-pay.json.corrompido-<data>-<uuid>` e lê como
/// lista vazia — sobrescrever direto perderia os itens de todos os usuários. Arquivo
/// que existe mas não lê (permissão, I/O) faz `contem`/`adicionar` lançarem e
/// `remover` devolver `false`: ler como vazio deixaria a próxima gravação
/// apagar a fila inteira.
///
/// Toda leitura e gravação passa por `trava`: `adicionar`/`remover` leem e
/// regravam o arquivo inteiro e, sem serializar, ação e folha mexendo juntas
/// na fila perderiam itens.
final class ComprasAguardandoViagem {
    /// Teto de itens por usuário; passando, a mais antiga sai.
    static let tetoPorUsuario = 50

    static let shared = ComprasAguardandoViagem()

    private static let logger = Logger(subsystem: "br.com.softspend", category: "ComprasAguardandoViagem")

    /// Serializa ler+regravar o arquivo inteiro.
    private let trava = NSLock()

    let arquivo: URL

    init(arquivo: URL? = nil) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.arquivo = arquivo ?? dir.appendingPathComponent("compras-apple-pay.json")
    }

    /// Itens do usuário. Os de outros usuários ficam no arquivo, intocados e
    /// escondidos — tudo filtra por `userId`.
    func ler(userId: String) -> [CompraAguardandoViagem] {
        todas().filter { $0.userId == userId }
    }

    func todas() -> [CompraAguardandoViagem] {
        trava.lock()
        defer { trava.unlock() }
        do {
            return try todasTrancado()
        } catch {
            Self.logger.error("Não leu a fila: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// O `id` ainda está na fila? Conferido antes do "Lançar" gravar: a lista
    /// da folha é uma cópia e um toque duplo lançaria a mesma compra duas vezes.
    /// Arquivo ausente e JSON corrompido (que vai para a quarentena) devolvem
    /// `false`; arquivo que existe mas não lê **lança** — `false` faria o
    /// `lancar` virar no-op calado, como se a compra já tivesse saído da fila.
    func contem(id: UUID) throws -> Bool {
        trava.lock()
        defer { trava.unlock() }
        let lista = try todasTrancado()
        return lista.contains { $0.id == id }
    }

    /// Guarda a compra e **lança** quando a gravação falha — `registrar`
    /// responde erro ("lance no app") em vez de "guardado" com a compra perdida.
    func adicionar(_ compra: CompraAguardandoViagem) throws {
        trava.lock()
        defer { trava.unlock() }
        var lista = try todasTrancado()
        lista.append(compra)

        let doUsuario = lista.filter { $0.userId == compra.userId }
        let excedente = doUsuario.count - Self.tetoPorUsuario
        if excedente > 0 {
            let maisAntigas = Set(doUsuario
                .sorted { $0.recebidaEm < $1.recebidaEm }
                .prefix(excedente)
                .map(\.id))
            lista.removeAll { maisAntigas.contains($0.id) }
        }

        try gravar(lista)
    }

    /// Tira o item da fila e devolve `true` quando o arquivo foi regravado.
    /// Falha na leitura ou na gravação sai no log, devolve `false` e deixa o
    /// item — o usuário pode tentar de novo; nunca some compra sem querer (nem
    /// grava uma lista "vazia" por cima de um arquivo ilegível).
    @discardableResult
    func remover(id: UUID) -> Bool {
        trava.lock()
        defer { trava.unlock() }
        var lista: [CompraAguardandoViagem]
        do {
            lista = try todasTrancado()
        } catch {
            Self.logger.error("Não leu a fila para remover: \(error.localizedDescription, privacy: .public)")
            return false
        }
        lista.removeAll { $0.id == id }
        do {
            try gravar(lista)
            return true
        } catch {
            Self.logger.error("Não gravou a fila depois de remover: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Tira da fila todos os itens do usuário — excluir a conta apaga os
    /// dados locais dela (docs/publicacao.md §2, "Exclusão de conta"). Os de
    /// outros usuários ficam. **Lança** se a leitura ou a gravação falha —
    /// nunca grava por cima de um arquivo ilegível, e o `AuthService` mantém
    /// o marcador da limpeza para tentar de novo na próxima abertura.
    func removerTodos(userId: String) throws {
        trava.lock()
        defer { trava.unlock() }
        let lista: [CompraAguardandoViagem]
        do {
            lista = try todasTrancado()
        } catch {
            Self.logger.error("Não leu a fila para remover todos: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        let restantes = lista.filter { $0.userId != userId }
        guard restantes.count != lista.count else { return }
        do {
            try gravar(restantes)
        } catch {
            Self.logger.error("Não gravou a fila depois de remover todos: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    // MARK: - Arquivo (sempre chamado sob `trava`)

    /// Lê o arquivo. Ausente lê como lista vazia. Corrompido (JSON que não
    /// decodifica) é movido para `….corrompido-<data>-<uuid>` — guarda os itens dos
    /// outros usuários em vez de sobrescrever — e lê como lista vazia.
    /// Arquivo que existe mas não lê (permissão, I/O) **lança**: tratar como
    /// vazio deixaria `adicionar`/`remover` regravarem `[]` por cima e a fila
    /// inteira se perderia.
    private func todasTrancado() throws -> [CompraAguardandoViagem] {
        let dados: Data
        do {
            dados = try Data(contentsOf: arquivo)
        } catch {
            guard FileManager.default.fileExists(atPath: arquivo.path) else {
                return []
            }
            throw error
        }
        guard let lista = try? JSONDecoder().decode([CompraAguardandoViagem].self, from: dados) else {
            try quarentenar()
            return []
        }
        return lista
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
            Self.logger.error("Fila corrompida movida para \(copia.lastPathComponent, privacy: .public)")
        } catch {
            Self.logger.error("Fila corrompida; não deu para mover: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        QuarentenaArquivo.podar(de: arquivo)
    }

    private func gravar(_ lista: [CompraAguardandoViagem]) throws {
        let dados = try JSONEncoder().encode(lista)
        try dados.write(to: arquivo, options: .atomic)
    }
}
