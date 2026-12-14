//
//  LimpezasDeContaPendentes.swift
//  SoftexVamo
//
//  Marcador "apagar os dados de <userId> pendente" da exclusão de conta
//  (docs/exclusao-de-conta.md). Gravado ANTES do DELETE /auth/conta e só
//  tirado quando a limpeza local terminou.
//

import Foundation

/// Lembra, entre aberturas do app, quais contas excluídas ainda têm dados
/// no aparelho. Sem ele, uma limpeza que falhava (banco ocupado pelo envio,
/// arquivo travado) ou um DELETE aplicado com a resposta perdida deixavam
/// notas e fotos de uma conta que já não existe, sem ninguém para apagar.
///
/// Dois estados por `userId`:
///
/// - `aguardandoServidor`: o DELETE foi (ou vai ser) enviado e ainda não se
///   sabe se o servidor aplicou. Vira `confirmada` quando o DELETE dá certo
///   ou quando a sessão dessa conta acaba (refresh recusado, que é o que
///   acontece depois de uma exclusão aplicada com a resposta perdida); sai
///   quando o servidor recusa o DELETE com uma resposta clara (4xx) ou
///   quando a mesma conta entra de novo (o login prova que ela existe).
/// - `confirmada`: a conta não existe mais. `AuthService.retomarLimpezasPendentes`
///   tenta apagar a cada abertura e só tira o marcador quando tudo saiu.
///
/// Fica no `UserDefaults`: a gravação chega ao `cfprefsd` na hora, então o
/// marcador sobrevive ao app fechado logo depois — o que importa, porque o
/// DELETE sai em seguida. O marcador guarda só o `userId`, e sai junto com
/// os dados.
final class LimpezasDeContaPendentes {
    nonisolated enum Estado: String, Equatable, Sendable {
        case aguardandoServidor
        case confirmada
    }

    /// O marcador não ficou gravado: o DELETE não pode sair, senão uma
    /// limpeza que falhasse não seria retomada.
    nonisolated struct ErroAoGravar: Error, Equatable {}

    static let chave = "limpezas_de_conta_pendentes"

    static let shared = LimpezasDeContaPendentes()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func estado(de userId: String) -> Estado? {
        todas()[userId]
    }

    /// Todos os marcadores. Valor que não é um `Estado` conhecido é ignorado.
    func todas() -> [String: Estado] {
        guard let bruto = defaults.dictionary(forKey: Self.chave) else { return [:] }
        var resultado: [String: Estado] = [:]
        for (userId, valor) in bruto {
            if let texto = valor as? String, let estado = Estado(rawValue: texto) {
                resultado[userId] = estado
            }
        }
        return resultado
    }

    /// Contas confirmadas como excluídas, em ordem estável.
    func confirmadas() -> [String] {
        todas().filter { $0.value == .confirmada }.map(\.key).sorted()
    }

    /// Antes do DELETE. Relê o que gravou e **lança** se não ficou: quem chama
    /// não manda o DELETE sem o marcador. Uma conta já `confirmada` continua
    /// confirmada (não volta a esperar o servidor).
    func marcarAguardandoServidor(_ userId: String) throws {
        if estado(de: userId) == .confirmada { return }
        gravar(userId, .aguardandoServidor)
        guard estado(de: userId) == .aguardandoServidor else { throw ErroAoGravar() }
    }

    func marcarConfirmada(_ userId: String) {
        gravar(userId, .confirmada)
    }

    func remover(_ userId: String) {
        var atual = todas()
        guard atual.removeValue(forKey: userId) != nil else { return }
        salvar(atual)
    }

    private func gravar(_ userId: String, _ estado: Estado) {
        var atual = todas()
        atual[userId] = estado
        salvar(atual)
    }

    private func salvar(_ marcadores: [String: Estado]) {
        if marcadores.isEmpty {
            defaults.removeObject(forKey: Self.chave)
        } else {
            defaults.set(marcadores.mapValues(\.rawValue), forKey: Self.chave)
        }
    }
}
