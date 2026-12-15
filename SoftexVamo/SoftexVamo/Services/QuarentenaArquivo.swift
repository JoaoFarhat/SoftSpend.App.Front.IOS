//
//  QuarentenaArquivo.swift
//  SoftexVamo
//
//  Nome, poda e remoção dos `.corrompido-*` das listas JSON fora do
//  SwiftData (ComprasAguardandoViagem e CartoesApplePay).
//

import Foundation

/// Regra compartilhada do nome e do teto dos `.corrompido-*`: a cópia do
/// JSON ilegível que fica guardada, recuperável, em vez de sobrescrita.
nonisolated enum QuarentenaArquivo {
    /// Quantas cópias ficam guardadas; a poda apaga as mais velhas. Um
    /// arquivo que corrompe sempre não pode encher o disco.
    static let maximoGuardadas = 5

    /// Destino único `<arquivo>.corrompido-<yyyyMMdd-HHmmss>-<uuid8>`. Só o
    /// carimbo de segundo fazia dois corrompidos no mesmo segundo darem
    /// `moveItem` num destino já existente, e o erro subia para a ação
    /// ("lance no app") sem motivo. `agora` entra por parâmetro para o
    /// teste provar a unicidade com o carimbo igual.
    static func destino(para arquivo: URL, em agora: Date) -> URL {
        arquivo.appendingPathExtension(
            "corrompido-\(carimbo.string(from: agora))-\(uuidCurto())")
    }

    /// Começo do nome de toda cópia de `arquivo` (`<nome>.corrompido-`),
    /// usado pela poda e pela exclusão de conta (`ApagarDadosLocais`).
    static func prefixoDasCopias(de arquivo: URL) -> String {
        "\(arquivo.lastPathComponent).corrompido-"
    }

    /// Apaga os `.corrompido-*` de `arquivo` além dos `maximoGuardadas`
    /// mais novos — o carimbo no nome já ordena do mais velho para o mais
    /// novo. Falha na poda não derruba a quarentena: o pior caso é sobrar
    /// cópia velha. Chamada depois do `moveItem`, sob a trava de quem usa.
    static func podar(de arquivo: URL) {
        let pasta = arquivo.deletingLastPathComponent()
        guard let nomes = try? FileManager.default.contentsOfDirectory(atPath: pasta.path)
        else { return }
        let prefixo = prefixoDasCopias(de: arquivo)
        for nome in nomes.filter({ $0.hasPrefix(prefixo) }).sorted().dropLast(maximoGuardadas) {
            try? FileManager.default.removeItem(at: pasta.appendingPathComponent(nome))
        }
    }

    /// Apaga **todas** as `.corrompido-*` de `arquivo`, sem teto — é a
    /// exclusão de conta (`ApagarDadosLocais`): a cópia guarda os itens de
    /// quem tinha dado no arquivo, inclusive da conta excluída. Ao contrário
    /// da `podar`, **lança** quando ler a pasta ou apagar uma cópia falha:
    /// sobrar cópia aqui é dado da conta ficando no aparelho. Uma cópia que
    /// não sai não impede as próximas; o primeiro erro sobe no fim.
    /// Pasta que não existe não tem o que apagar e não lança.
    static func apagarTodas(
        de arquivo: URL,
        removerItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        try apagarItens(em: arquivo.deletingLastPathComponent(),
                        comPrefixo: prefixoDasCopias(de: arquivo),
                        removerItem: removerItem)
    }

    /// Apaga os itens de `pasta` cujo nome começa com `prefixo` (arquivo ou
    /// pasta inteira). Pasta ausente não lança; falha ao listar lança. Uma
    /// remoção que falha não impede as próximas — todas são tentadas e o
    /// primeiro erro é lançado no fim. Usada também pelo
    /// `BancoLocal.apagarBackups` (pastas `softspend-backup-*` da quarentena
    /// do banco).
    static func apagarItens(
        em pasta: URL,
        comPrefixo prefixo: String,
        removerItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        let nomes: [String]
        do {
            nomes = try FileManager.default.contentsOfDirectory(atPath: pasta.path)
        } catch {
            guard FileManager.default.fileExists(atPath: pasta.path) else { return }
            throw error
        }
        var primeiroErro: Error?
        for nome in nomes.filter({ $0.hasPrefix(prefixo) }) {
            do {
                try removerItem(pasta.appendingPathComponent(nome))
            } catch {
                if primeiroErro == nil { primeiroErro = error }
            }
        }
        if let primeiroErro { throw primeiroErro }
    }

    /// Carimbo fixo em UTC, não no fuso do aparelho: a poda ordena as cópias
    /// pelo nome, e um carimbo no fuso local sai de ordem quando o usuário
    /// viaja — a cópia mais nova podia parecer velha e ser apagada. `internal`
    /// (não `private`) para o teste conferir o fuso e a saída.
    static let carimbo: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private static func uuidCurto() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
    }
}
