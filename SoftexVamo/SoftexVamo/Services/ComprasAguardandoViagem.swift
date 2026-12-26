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
/// Essas regras de arquivo — leitura, quarentena, gravação atômica e a trava
/// de ler+regravar — ficam no `ArquivoDeLista`, compartilhado com a lista de
/// cartões do Apple Pay. Toda sequência de leitura e gravação passa por
/// `comTrava`: `adicionar`/`remover` leem e regravam o arquivo inteiro e, sem
/// serializar, ação e folha mexendo juntas na fila perderiam itens.
final class ComprasAguardandoViagem {
    /// Teto de itens por usuário; passando, a mais antiga sai.
    static let tetoPorUsuario = 50

    static let shared = ComprasAguardandoViagem()

    private static let logger = Logger(subsystem: "br.com.softspend", category: "ComprasAguardandoViagem")

    private let armazenamento: ArquivoDeLista<CompraAguardandoViagem>

    let arquivo: URL

    init(arquivo: URL? = nil) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let arquivoFinal = arquivo ?? dir.appendingPathComponent("compras-apple-pay.json")
        self.arquivo = arquivoFinal
        armazenamento = ArquivoDeLista<CompraAguardandoViagem>(arquivo: arquivoFinal, nomeNoLog: "Fila")
    }

    /// Itens do usuário. Os de outros usuários ficam no arquivo, intocados e
    /// escondidos — tudo filtra por `userId`.
    func ler(userId: String) -> [CompraAguardandoViagem] {
        todas().filter { $0.userId == userId }
    }

    func todas() -> [CompraAguardandoViagem] {
        return armazenamento.comTrava {
            do {
                return try armazenamento.lerTrancado()
            } catch {
                Self.logger.error("Não leu a fila: \(error.localizedDescription, privacy: .public)")
                return []
            }
        }
    }

    /// O `id` ainda está na fila? Conferido antes do "Lançar" gravar: a lista
    /// da folha é uma cópia e um toque duplo lançaria a mesma compra duas vezes.
    /// Arquivo ausente e JSON corrompido (que vai para a quarentena) devolvem
    /// `false`; arquivo que existe mas não lê **lança** — `false` faria o
    /// `lancar` virar no-op calado, como se a compra já tivesse saído da fila.
    func contem(id: UUID) throws -> Bool {
        return try armazenamento.comTrava {
            let lista = try armazenamento.lerTrancado()
            return lista.contains { $0.id == id }
        }
    }

    /// Guarda a compra e **lança** quando a gravação falha — `registrar`
    /// responde erro ("lance no app") em vez de "guardado" com a compra perdida.
    func adicionar(_ compra: CompraAguardandoViagem) throws {
        try armazenamento.comTrava {
            var lista = try armazenamento.lerTrancado()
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

            try armazenamento.gravar(lista)
        }
    }

    /// Tira o item da fila e devolve `true` quando o arquivo foi regravado.
    /// Falha na leitura ou na gravação sai no log, devolve `false` e deixa o
    /// item — o usuário pode tentar de novo; nunca some compra sem querer (nem
    /// grava uma lista "vazia" por cima de um arquivo ilegível).
    @discardableResult
    func remover(id: UUID) -> Bool {
        return armazenamento.comTrava {
            var lista: [CompraAguardandoViagem]
            do {
                lista = try armazenamento.lerTrancado()
            } catch {
                Self.logger.error("Não leu a fila para remover: \(error.localizedDescription, privacy: .public)")
                return false
            }
            lista.removeAll { $0.id == id }
            do {
                try armazenamento.gravar(lista)
                return true
            } catch {
                Self.logger.error("Não gravou a fila depois de remover: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
    }

    /// Tira da fila todos os itens do usuário — excluir a conta apaga os
    /// dados locais dela (docs/publicacao.md §2, "Exclusão de conta"). Os de
    /// outros usuários ficam. **Lança** se a leitura ou a gravação falha —
    /// nunca grava por cima de um arquivo ilegível, e o `AuthService` mantém
    /// o marcador da limpeza para tentar de novo na próxima abertura.
    func removerTodos(userId: String) throws {
        try armazenamento.comTrava {
            let lista: [CompraAguardandoViagem]
            do {
                lista = try armazenamento.lerTrancado()
            } catch {
                Self.logger.error("Não leu a fila para remover todos: \(error.localizedDescription, privacy: .public)")
                throw error
            }
            let restantes = lista.filter { $0.userId != userId }
            guard restantes.count != lista.count else { return }
            do {
                try armazenamento.gravar(restantes)
            } catch {
                Self.logger.error("Não gravou a fila depois de remover todos: \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }
    }
}
