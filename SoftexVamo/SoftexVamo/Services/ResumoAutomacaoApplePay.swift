//
//  ResumoAutomacaoApplePay.swift
//  SoftexVamo
//
//  Estado da automação do Apple Pay para a tela "Apple Pay" do Perfil,
//  tirado dos cartões que já chegaram pela ação (`CartoesApplePay`).
//  Sem `@Model` novo: o cartão só entra na lista quando uma compra chega,
//  então ter algum cartão = a automação já rodou ao menos uma vez.
//

import Foundation

nonisolated struct ResumoAutomacaoApplePay: Equatable, Sendable {
    /// Já chegou alguma compra pela automação.
    let configurada: Bool
    /// Cartões ligados (os que gravam a compra).
    let cartoesLigados: Int
    /// `vistoEm` mais recente: a última compra que chegou pela ação.
    let ultimaCompra: Date?

    init(cartoes: [CartaoApplePay]) {
        configurada = !cartoes.isEmpty
        cartoesLigados = cartoes.filter(\.ligado).count
        ultimaCompra = cartoes.map(\.vistoEm).max()
    }

    var textoCartoes: String {
        switch cartoesLigados {
        case 0: return "Nenhum cartão selecionado"
        case 1: return "1 cartão selecionado"
        default: return "\(cartoesLigados) cartões selecionados"
        }
    }
}
