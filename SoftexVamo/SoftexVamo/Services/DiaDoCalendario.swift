//
//  DiaDoCalendario.swift
//  SoftSpend
//

import Foundation

/// De onde vem o fuso das contas de dia (`docs/fuso-horario.md` §3, item 3).
///
/// O dia da viagem é um `DiaCivil` e não tem fuso. O fuso só entra para
/// converter um instante (o "agora", a hora de um gasto, o `criadoEm`) na
/// data em que ele caiu, e é sempre o do aparelho **no momento da conta**:
/// lido aqui a cada chamada, nunca guardado em campo — quem viaja e muda de
/// fuso vê o "hoje" novo assim que a tela recalcula. Igual ao
/// `fusoDoCelular()` do Android.
nonisolated enum DiaDoCalendario {
    /// O fuso atual do aparelho. As telas passam este valor explicitamente
    /// para as funções de domínio, que não têm fuso padrão.
    static func fusoDoAparelho() -> TimeZone {
        TimeZone.current
    }

    /// O calendário do aparelho com o fuso de `fusoDoAparelho()`, para as
    /// funções que recebem `calendario:` (o fuso vai dentro dele).
    static func calendarioDoAparelho() -> Calendar {
        var calendario = Calendar.current
        calendario.timeZone = fusoDoAparelho()
        return calendario
    }
}
