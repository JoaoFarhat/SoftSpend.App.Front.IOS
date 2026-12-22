//
//  ViagemCompartilhada.swift
//  SoftSpend
//
//  Os tipos da viagem compartilhada (`docs/viagem-compartilhada.md` do
//  servidor): o papel de quem está logado, os membros da viagem, o convite e
//  os avisos que o sync deixa para a tela. Só dados e regras puras; a rede
//  está no `NetworkManager` e o sync no `SyncActor`.
//
//  Não confundir os **membros** (contas que entraram na viagem pelo
//  convite, só leitura, vindos do servidor) com os **participantes** (o
//  grupo "Dividir com amigos" que a pessoa monta no aparelho,
//  `CicloSoftex.participantesJSON`). São campos separados e um nunca mexe
//  no outro.
//

import Foundation

/// O papel de quem está logado numa viagem.
nonisolated enum PapelNaViagem: String, Codable, Equatable, Sendable {
    /// Criou a viagem: pode tudo.
    case dono
    /// Entrou pelo convite: vê a viagem e os dias, lança, edita e apaga
    /// qualquer gasto; não edita nem apaga a viagem e não cria nem apaga dia.
    case convidado

    /// Texto que veio do servidor ou do banco. Vazio, ausente ou valor que
    /// esta versão não conhece vira `dono` — o comportamento de antes da
    /// viagem compartilhada (o servidor ainda recusa com 403 o que só o dono
    /// pode, e o sync desfaz a alteração).
    init(texto: String?) {
        self = texto.flatMap(PapelNaViagem.init(rawValue:)) ?? .dono
    }
}

/// Uma conta da viagem compartilhada, como o servidor manda em `membros`:
/// o dono primeiro, depois os convidados por ordem de entrada. Nunca traz
/// e-mail.
nonisolated struct MembroDaViagem: Codable, Equatable, Sendable {
    let id: String
    let username: String
    /// `"dono"` ou `"convidado"` (texto cru; leia pelo `papelNaViagem`).
    let papel: String
    /// `entrou_em` como veio (ISO 8601 com fuso); `nil` para o dono.
    let entrouEmTexto: String?

    enum CodingKeys: String, CodingKey {
        case id, username, papel
        case entrouEmTexto = "entrou_em"
    }

    init(id: String, username: String, papel: String, entrouEmTexto: String? = nil) {
        self.id = id
        self.username = username
        self.papel = papel
        self.entrouEmTexto = entrouEmTexto
    }

    var papelNaViagem: PapelNaViagem { PapelNaViagem(texto: papel) }

    /// Quando entrou; `nil` para o dono ou data ilegível.
    var entrouEm: Date? { entrouEmTexto.flatMap(DatasDaAPI.ler) }
}

/// Resposta do `POST /ciclos/{id}/convites`: o código (8 letras, só existe
/// nesta resposta) e até quando ele vale.
nonisolated struct ConviteResponse: Decodable, Equatable, Sendable {
    let codigo: String
    /// `nil` se a data veio ilegível (o código continua valendo).
    let expiraEm: Date?

    enum CodingKeys: String, CodingKey {
        case codigo
        case expiraEm = "expira_em"
    }

    init(codigo: String, expiraEm: Date?) {
        self.codigo = codigo
        self.expiraEm = expiraEm
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codigo = try c.decode(String.self, forKey: .codigo)
        expiraEm = (try? c.decodeIfPresent(String.self, forKey: .expiraEm))?.flatMap(DatasDaAPI.ler)
    }
}

/// Corpo do `POST /convites/aceitar`.
nonisolated struct AceitarConviteRequest: Codable, Equatable, Sendable {
    let codigo: String
}

// MARK: - Avisos que o sync deixa para a tela

/// Uma frase que o sync deixou para a tela mostrar uma vez, com o título da
/// viagem a que ela se refere.
nonisolated struct AvisoDaViagem: Codable, Equatable, Sendable {
    let titulo: String
    let texto: String

    /// O convidado tentou algo que só o dono pode (o servidor respondeu 403,
    /// ou o próprio app barrou antes de enviar). A alteração foi desfeita.
    static let fraseSoODono = "Só quem criou a viagem pode fazer isso."

    /// A pessoa saiu ou foi removida da viagem compartilhada.
    static let fraseNaoParticipaMais = "Você não participa mais desta viagem."

    static func soODono(titulo: String) -> AvisoDaViagem {
        AvisoDaViagem(titulo: titulo, texto: fraseSoODono)
    }

    /// "Você não participa mais desta viagem." e, se havia gastos lançados
    /// aqui que ainda não tinham subido (e saíram junto com a viagem), a
    /// contagem deles.
    static func naoParticipaMais(titulo: String, gastosNaoEnviados: Int) -> AvisoDaViagem {
        let texto: String
        switch gastosNaoEnviados {
        case ..<1:
            texto = fraseNaoParticipaMais
        case 1:
            texto = fraseNaoParticipaMais + " 1 gasto lançado aqui ainda não tinha sido enviado e saiu junto."
        default:
            texto = fraseNaoParticipaMais
                + " \(gastosNaoEnviados) gastos lançados aqui ainda não tinham sido enviados e saíram junto."
        }
        return AvisoDaViagem(titulo: titulo, texto: texto)
    }
}

/// Onde os avisos ficam até a tela os mostrar (uma vez: `tirar` os apaga).
nonisolated protocol CaixaDeAvisosDaViagem: Sendable {
    func guardar(_ aviso: AvisoDaViagem, userId: String)
    func tirar(userId: String) -> [AvisoDaViagem]
}

/// Caixa do app: `UserDefaults`, por conta, para o aviso sobreviver ao app
/// fechado entre o sync e a próxima tela. Só título da viagem e a frase;
/// nada de valor nem de gasto.
nonisolated final class AvisosDaViagem: CaixaDeAvisosDaViagem, @unchecked Sendable {
    static let shared = AvisosDaViagem(defaults: .standard)

    static let chave = "avisosViagemCompartilhada"
    /// Teto por conta: avisos repetidos de muitas viagens não crescem sem fim.
    static let maximoPorConta = 20

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private func lerTudo() -> [String: [AvisoDaViagem]] {
        guard let dados = defaults.data(forKey: Self.chave),
              let lido = try? JSONDecoder().decode([String: [AvisoDaViagem]].self, from: dados) else {
            return [:]
        }
        return lido
    }

    private func gravarTudo(_ tudo: [String: [AvisoDaViagem]]) {
        if tudo.isEmpty {
            defaults.removeObject(forKey: Self.chave)
        } else if let dados = try? JSONEncoder().encode(tudo) {
            defaults.set(dados, forKey: Self.chave)
        }
    }

    func guardar(_ aviso: AvisoDaViagem, userId: String) {
        guard !userId.isEmpty else { return }
        lock.withLock {
            var tudo = lerTudo()
            var daConta = tudo[userId] ?? []
            // O mesmo aviso da mesma viagem não se repete na fila.
            guard !daConta.contains(aviso) else { return }
            daConta.append(aviso)
            tudo[userId] = Array(daConta.suffix(Self.maximoPorConta))
            gravarTudo(tudo)
        }
    }

    func tirar(userId: String) -> [AvisoDaViagem] {
        lock.withLock {
            var tudo = lerTudo()
            let daConta = tudo.removeValue(forKey: userId) ?? []
            gravarTudo(tudo)
            return daConta
        }
    }
}

/// O convidado tentou editar ou apagar a viagem (ação só do dono). Lançado
/// pelo `CiclosViewModel` antes de mexer no banco.
nonisolated struct SoODonoPodeFazerIsso: LocalizedError, Equatable, Sendable {
    var errorDescription: String? { AvisoDaViagem.fraseSoODono }
}
