import Foundation
import UIKit

nonisolated enum SituacaoComprovanteLocal: Equatable, Sendable {
    /// Não há bytes guardados no aparelho (o comprovante pode existir só no servidor).
    case semNota
    /// Os bytes guardados abriram com a chave atual.
    case legivel
    /// Há bytes guardados, mas eles não abrem com a chave atual.
    case ilegivel
    /// A chave existe, mas não está acessível agora (ex.: iPhone trancado).
    case chaveIndisponivel
}

/// Resultado da leitura local da nota. `UIImage` é imutável e pode voltar ao
/// MainActor; por isso o resultado inteiro é tratado como seguro para cruzar o actor.
nonisolated struct LeituraComprovanteLocal: @unchecked Sendable {
    let situacao: SituacaoComprovanteLocal
    let imagem: UIImage?
}

/// Cache da leitura da nota na tela de detalhe: uma abertura decifra e
/// decodifica uma vez, mesmo que a view seja re-renderizada ou a tarefa da
/// cena seja recriada. O actor roda fora do MainActor.
actor CarregadorComprovante {
    private var leituras: [UUID: LeituraComprovanteLocal] = [:]
    private var emAndamento: [UUID: Task<LeituraComprovanteLocal, Never>] = [:]
    /// Substituições feitas por anexar/remover enquanto uma leitura está em
    /// voo: a resposta velha não pode sobrescrever o resultado mais novo.
    private var geracoes: [UUID: UInt64] = [:]

    func carregar(
        id: UUID,
        dadosCriptografados: Data?,
        crypto: ComprovanteCrypto = .shared
    ) async -> LeituraComprovanteLocal {
        if let leitura = leituras[id] { return leitura }
        if let tarefa = emAndamento[id] {
            let leitura = await tarefa.value
            return leituras[id] ?? leitura
        }

        let geracao = geracoes[id] ?? 0
        let tarefa = Task.detached(priority: .userInitiated) {
            Self.ler(dadosCriptografados: dadosCriptografados, crypto: crypto)
        }
        emAndamento[id] = tarefa
        let leitura = await tarefa.value
        emAndamento[id] = nil

        // Um anexo/remoção feito durante a leitura já gravou o resultado novo.
        // `geracoes[id]` é nil até o primeiro anexo/remoção: nil conta como geração 0,
        // senão a primeira leitura nunca entraria no cache.
        if (geracoes[id] ?? 0) != geracao {
            return leituras[id] ?? leitura
        }

        // Chave indisponível é passageira (iPhone trancado): não vira cache,
        // para uma abertura/recriação depois do desbloqueio tentar de novo.
        if leitura.situacao != .chaveIndisponivel {
            leituras[id] = leitura
        }
        return leitura
    }

    /// Anexar/descartar já sabe o resultado sem precisar decifrar de novo.
    func guardar(_ leitura: LeituraComprovanteLocal, id: UUID) {
        geracoes[id, default: 0] += 1
        emAndamento[id] = nil
        leituras[id] = leitura
    }

    private nonisolated static func ler(
        dadosCriptografados: Data?,
        crypto: ComprovanteCrypto
    ) -> LeituraComprovanteLocal {
        guard dadosCriptografados != nil else {
            return LeituraComprovanteLocal(situacao: .semNota, imagem: nil)
        }
        do {
            guard let dados = try GastosDia.lerComprovante(
                dadosCriptografados: dadosCriptografados,
                crypto: crypto
            ) else {
                return LeituraComprovanteLocal(situacao: .ilegivel, imagem: nil)
            }
            return LeituraComprovanteLocal(situacao: .legivel, imagem: UIImage(data: dados))
        } catch ComprovanteCryptoError.keyNotAvailable {
            return LeituraComprovanteLocal(situacao: .chaveIndisponivel, imagem: nil)
        } catch {
            return LeituraComprovanteLocal(situacao: .ilegivel, imagem: nil)
        }
    }
}
