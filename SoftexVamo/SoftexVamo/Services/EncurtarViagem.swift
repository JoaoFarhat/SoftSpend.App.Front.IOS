//
//  EncurtarViagem.swift
//  SoftexVamo
//

import Foundation

/// Aviso antes de encurtar a viagem: `CiclosViewModel.editCiclo` apaga os dias
/// fora das novas datas e os gastos deles. A tela conta quantos gastos estão
/// em risco e pede confirmação em vez de excluir sem aviso.
nonisolated enum EncurtarViagem {
    /// Número de gastos vivos (`deletadoEm == nil`) dos dias vivos que ficam
    /// fora de `ida...volta`. Mesma comparação do `editCiclo`: o dia sobrevive
    /// se a data de calendário dele é uma das novas datas, geradas como em
    /// `createAllDiasLoteRequest` (de `ida` a `volta`, no mínimo a `ida`).
    /// Datas de calendário: não depende de fuso.
    static func gastosForaDoPeriodo(dias: [DiaSoftex], ida: DiaCivil, volta: DiaCivil) -> Int {
        let datas = ida.ate(volta)
        let novasDatas = Set(datas.isEmpty ? [ida] : datas)

        var total = 0
        for dia in dias where dia.deletadoEm == nil {
            let ficaDentro = novasDatas.contains(dia.diaCivil)
            guard !ficaDentro else { continue }
            total += dia.gastos.reduce(0) { $0 + ($1.deletadoEm == nil ? 1 : 0) }
        }
        return total
    }
}
