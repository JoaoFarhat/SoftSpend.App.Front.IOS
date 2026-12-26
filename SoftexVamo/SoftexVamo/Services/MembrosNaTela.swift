//
//  MembrosNaTela.swift
//  SoftSpend
//
//  Viagem compartilhada nas telas: a lista "Quem está na viagem", o que o
//  menu da viagem mostra para o dono e para o convidado, a linha "Lançado
//  por" do gasto e o "Compartilhada · N pessoas" do cartão da lista. Só
//  regras puras sobre os `membros` que já vêm na viagem (nenhuma consulta
//  extra); a rede do "Remover" e do "Sair" fica no
//  `ParticipantesDaViagemViewModel`.
//
//  Viagem só do dono (sem convidados, ou `membros` ainda não carregado)
//  não ganha item novo no menu nem selo no cartão. A explicação "Só você
//  está nesta viagem." só aparece na sessão da tela em que o dono removeu
//  o último convidado.
//

import Foundation

nonisolated enum MembrosNaTela {
    // MARK: Frases

    static let tituloLista = "Quem está na viagem"
    static let rotuloDono = "Dono"
    static let rotuloConvidado = "Convidado"
    /// "Remover" e "Sair" não têm fila: sem internet ficam desligados.
    static let fraseSemConexao = "Precisa de conexão."
    static let fraseDonoNaoSai = "Quem criou a viagem não pode sair dela."
    static let mensagemSair = "Você deixa de ver esta viagem. Os gastos que você lançou ficam nela."
    static let mensagemRemover = "Os gastos que a pessoa lançou ficam nela."
    /// O dono removeu o último convidado na tela "Quem está na viagem".
    static let fraseSoVoce = "Só você está nesta viagem."
    /// Nome que o servidor mandou vazio (não deveria acontecer).
    static let nomeSemUsername = "Pessoa da viagem"

    static func tituloRemover(_ nome: String) -> String {
        "Remover \(nome) da viagem?"
    }

    /// Ainda há alteração da viagem que não subiu: sair a perde.
    static func mensagemPendenciasAoSair(_ n: Int) -> String {
        n == 1
            ? "1 alteração desta viagem ainda não foi enviada e se perde ao sair."
            : "\(n) alterações desta viagem ainda não foram enviadas e se perdem ao sair."
    }

    // MARK: Compartilhada ou não

    /// A viagem tem pelo menos um convidado na lista carregada. `nil` (não
    /// carregado) ou só o dono: viagem como sempre foi.
    static func compartilhada(_ membros: [MembroDaViagem]?) -> Bool {
        (membros ?? []).contains { $0.papelNaViagem == .convidado }
    }

    /// Dono + convidados; `nil` quando a viagem não é compartilhada.
    static func pessoas(_ membros: [MembroDaViagem]?) -> Int? {
        guard compartilhada(membros) else { return nil }
        return 1 + (membros ?? []).filter { $0.papelNaViagem == .convidado }.count
    }

    /// "Compartilhada · 3 pessoas" no cartão da lista de viagens.
    static func textoDoCartao(pessoas: Int?) -> String? {
        pessoas.map { "Compartilhada · \($0) pessoas" }
    }

    // MARK: Lista "Quem está na viagem"

    /// Uma linha da lista. Só nome de usuário e papel: o `MembroDaViagem`
    /// não tem e-mail (o servidor nunca o manda).
    nonisolated struct Linha: Identifiable, Equatable, Sendable {
        let id: String
        let nome: String
        /// "Dono" ou "Convidado".
        let papel: String
        /// É a conta logada (a tela marca "você").
        let ehVoce: Bool
        /// O dono vê "Remover" em cada convidado.
        let podeRemover: Bool
    }

    /// O que a tela "Quem está na viagem" mostra.
    nonisolated struct Lista: Equatable, Sendable {
        let linhas: [Linha]
        /// Explicação quando só resta o dono; `nil` com convidado ou sem
        /// membros carregados.
        let aviso: String?
    }

    /// Dono primeiro, depois os convidados por ordem de entrada (`entrou_em`;
    /// sem data, depois dos que têm; empate na ordem em que vieram).
    static func ordenar(_ membros: [MembroDaViagem]) -> [MembroDaViagem] {
        membros.enumerated().sorted { a, b in
            let donoA = a.element.papelNaViagem == .dono
            let donoB = b.element.papelNaViagem == .dono
            if donoA != donoB { return donoA }
            switch (a.element.entrouEm, b.element.entrouEm) {
            case let (x?, y?) where x != y: return x < y
            case (.some, .none): return true
            case (.none, .some): return false
            default: return a.offset < b.offset
            }
        }
        .map(\.element)
    }

    /// As linhas da lista; vazia quando a viagem não é compartilhada.
    /// `papelDeQuemVe` é o papel da conta logada nesta viagem.
    static func linhas(membros: [MembroDaViagem]?, papelDeQuemVe: PapelNaViagem,
                       userIdLogado: String?) -> [Linha] {
        guard compartilhada(membros), let membros else { return [] }
        return ordenar(membros).map {
            linha(de: $0, papelDeQuemVe: papelDeQuemVe, userIdLogado: userIdLogado)
        }
    }

    /// A lista da tela "Quem está na viagem". Com convidado, é a mesma de
    /// `linhas` e não tem aviso. `ficouSozinho` é só da sessão da tela em que
    /// o dono removeu o último convidado: sem ele, `[dono]` é uma viagem
    /// própria como outra qualquer e não ganha explicação.
    static func lista(membros: [MembroDaViagem]?, papelDeQuemVe: PapelNaViagem,
                      userIdLogado: String?, ficouSozinho: Bool = false) -> Lista {
        let normais = linhas(membros: membros, papelDeQuemVe: papelDeQuemVe, userIdLogado: userIdLogado)
        guard normais.isEmpty else { return Lista(linhas: normais, aviso: nil) }
        guard ficouSozinho, papelDeQuemVe == .dono, let membros, membros.count == 1,
              let dono = membros.first, dono.papelNaViagem == .dono else {
            return Lista(linhas: [], aviso: nil)
        }
        return Lista(
            linhas: [linha(de: dono, papelDeQuemVe: papelDeQuemVe, userIdLogado: userIdLogado)],
            aviso: fraseSoVoce
        )
    }

    private static func linha(de membro: MembroDaViagem, papelDeQuemVe: PapelNaViagem,
                              userIdLogado: String?) -> Linha {
        let convidado = membro.papelNaViagem == .convidado
        let ehVoce = membro.id == userIdLogado
        return Linha(
            id: membro.id,
            nome: nome(membro),
            papel: convidado ? rotuloConvidado : rotuloDono,
            ehVoce: ehVoce,
            podeRemover: papelDeQuemVe == .dono && convidado && !ehVoce
        )
    }

    static func nome(_ membro: MembroDaViagem) -> String {
        let aparado = membro.username.trimmingCharacters(in: .whitespacesAndNewlines)
        return aparado.isEmpty ? nomeSemUsername : aparado
    }

    // MARK: "Lançado por"

    /// "Lançado por Ana" ou "Lançado por você" no detalhe do gasto. `nil`
    /// (nada na tela) sem `lancadoPor` (gasto antigo ou conta apagada), com
    /// uma conta que não está mais nos membros (saiu da viagem) e em viagem
    /// que não é compartilhada — a viagem só do dono continua igual.
    static func textoLancadoPor(lancadoPor: String?, membros: [MembroDaViagem]?,
                                userIdLogado: String?) -> String? {
        guard let id = lancadoPor, !id.isEmpty, compartilhada(membros) else { return nil }
        if id == userIdLogado { return "Lançado por você" }
        guard let membro = membros?.first(where: { $0.id == id }) else { return nil }
        return "Lançado por \(nome(membro))"
    }
}

// MARK: - Menu da viagem

/// O que o menu "Ações da viagem" mostra, pelo papel da conta logada.
/// Criar e apagar dia não têm botão próprio no iPhone: os dias saem das
/// datas da viagem, então somem junto com o "Editar viagem".
nonisolated struct AcoesDaViagem: Equatable, Sendable {
    /// "Editar viagem" e "Excluir viagem" (e, com eles, criar/apagar dias):
    /// só o dono.
    let editarEApagar: Bool
    /// "Sair da viagem": só o convidado. O dono nunca vê (o servidor recusa
    /// com `owner_cannot_leave`).
    let sair: Bool
    /// "Quem está na viagem": só em viagem com convidado.
    let quemEsta: Bool

    init(papel: PapelNaViagem, membros: [MembroDaViagem]?) {
        editarEApagar = papel == .dono
        sair = papel == .convidado
        quemEsta = MembrosNaTela.compartilhada(membros)
    }

    init(_ ciclo: CicloSoftex) {
        self.init(papel: ciclo.papelNaViagem, membros: ciclo.membros)
    }

    /// "Remover" e "Sair" só com internet (não entram na fila de envio).
    static func ligada(conectado: Bool) -> Bool { conectado }

    /// O texto embaixo do botão desligado; `nil` com internet.
    static func motivoDesligada(conectado: Bool) -> String? {
        conectado ? nil : MembrosNaTela.fraseSemConexao
    }
}
