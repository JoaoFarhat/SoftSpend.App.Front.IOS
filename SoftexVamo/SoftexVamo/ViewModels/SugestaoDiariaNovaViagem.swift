//
//  SugestaoDiariaNovaViagem.swift
//  SoftexVamo
//

import Foundation
import CoreGraphics

/// Estado da linha "Nas suas últimas viagens: R$ 175 por dia" da Nova
/// viagem. A tela só cuida do texto e do toque; as regras ficam aqui para
/// teste: calculada uma vez, nunca preenche sozinha, some depois do "Usar"
/// e nunca aparece na edição, com leitura quebrada ou com a diária já cheia.
struct SugestaoDiariaNovaViagem: Equatable {
    /// Alvo mínimo do botão "Usar" (regra de acessibilidade da tela).
    static let alvoToqueBotaoUsar: CGFloat = 44

    /// Sugestão calculada; `nil` esconde a linha (menos de 2 viagens ou erro
    /// de leitura — a sugestão é um extra, nunca um aviso no formulário).
    private(set) var diaria: Decimal?
    /// Depois do "Usar" a linha não volta, mesmo se a pessoa apagar o campo.
    private(set) var usada = false

    /// Lê os ciclos e calcula uma vez. Erro de leitura vira ausência de
    /// sugestão (regra da tela), não erro mostrado ao usuário.
    mutating func carregar(hoje: Date, calendario: Calendar,
                           lerCiclos: () throws -> [CicloSoftex]) {
        do {
            let ciclos = try lerCiclos()
            diaria = ComparacaoViagens.sugestaoDiaria(ciclos: ciclos, hoje: hoje,
                                                       calendario: calendario)
        } catch {
            diaria = nil
        }
    }

    func visivel(criando: Bool, diariaTexto: String) -> Bool {
        criando && !usada && diaria != nil && diariaTexto.isEmpty
    }

    /// Texto da linha quando ela deve aparecer; `nil` quando não deve.
    func texto(criando: Bool, diariaTexto: String) -> String? {
        guard visivel(criando: criando, diariaTexto: diariaTexto), let diaria else { return nil }
        return "Nas suas últimas viagens: \(formatarBRLCurto(diaria)) por dia"
    }

    /// Botão "Usar": aplica pela `editarDiaria`, como se a pessoa tivesse
    /// digitado — assim mudar as datas depois recalcula o total pela diária.
    /// Só preenche campo vazio; digitação da pessoa nunca é sobrescrita.
    mutating func usar(em form: inout FormularioViagem) {
        guard let diaria, form.diariaTexto.isEmpty else { return }
        form.editarDiaria(formatarValorSemSimbolo(diaria))
        usada = true
    }
}
