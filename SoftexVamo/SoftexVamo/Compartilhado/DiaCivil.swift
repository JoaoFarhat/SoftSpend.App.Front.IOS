//
//  DiaCivil.swift
//  SoftSpend
//
//  O dia de uma viagem como data de calendário pura (`docs/fuso-horario.md`).
//
//  Só Foundation e `nonisolated`: compila também fora do app (widget).
//

import Foundation

/// Uma data de calendário — "21/07/2026" — sem hora e sem fuso.
///
/// Regra (`docs/fuso-horario.md` §3, igual no Android): o dia de uma viagem é
/// 21/07 em qualquer lugar do mundo. Ele nunca é guardado nem comparado como
/// instante; o fuso só aparece para converter um instante de verdade (a hora
/// de um gasto, o "agora", o `criadoEm`) na data em que ele caiu, em
/// `init(instante:fuso:)` — e o fuso é sempre passado por quem chama.
///
/// No fio e no banco o dia é o texto `"yyyy-MM-dd"` (`texto`): tamanho fixo,
/// então a ordem do texto é a ordem do calendário (`SortDescriptor`).
nonisolated struct DiaCivil: Hashable, Comparable, Sendable, CustomStringConvertible {
    let ano: Int
    let mes: Int
    let dia: Int

    /// Gregoriano em UTC, só para aritmética de datas (somar dias, contar
    /// dias, dia da semana). Não é o fuso de ninguém: com dias guardados como
    /// 00:00Z, contas em UTC nunca cruzam horário de verão.
    private static let aritmetica: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    private init(validado ano: Int, _ mes: Int, _ dia: Int) {
        self.ano = ano
        self.mes = mes
        self.dia = dia
    }

    /// `nil` se a data não existe no calendário gregoriano (31/04, 29/02 de
    /// ano não bissexto, mês 13).
    init?(ano: Int, mes: Int, dia: Int) {
        guard (1...9999).contains(ano), (1...12).contains(mes), dia >= 1,
              let instante = Self.aritmetica.date(from: DateComponents(year: ano, month: mes, day: dia))
        else { return nil }
        // `date(from:)` normaliza fora de faixa (32/07 vira 01/08): só aceita
        // se a volta bate.
        let volta = Self.aritmetica.dateComponents([.year, .month, .day], from: instante)
        guard volta.year == ano, volta.month == mes, volta.day == dia else { return nil }
        self.init(validado: ano, mes, dia)
    }

    /// Lê `"yyyy-MM-dd"`. `nil` fora desse formato ou com data inexistente —
    /// uma resposta fora do esperado não pode derrubar a decodificação.
    init?(texto: String) {
        let partes = texto.split(separator: "-", omittingEmptySubsequences: false)
        guard partes.count == 3,
              partes[0].count == 4, partes[1].count == 2, partes[2].count == 2,
              partes.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let ano = Int(partes[0]), let mes = Int(partes[1]), let dia = Int(partes[2]) else {
            return nil
        }
        self.init(ano: ano, mes: mes, dia: dia)
    }

    /// A data em que `instante` caiu no `fuso`. É a única porta de entrada de
    /// fuso: o gasto das 23h30 em São Paulo (02:30Z do dia seguinte) é do dia
    /// 21 em São Paulo e do dia 22 em Lisboa. Sem valor padrão de propósito.
    init(instante: Date, fuso: TimeZone) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = fuso
        let c = cal.dateComponents([.year, .month, .day], from: instante)
        self.init(validado: c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// Dia que chegou do servidor só como instante (servidor antigo, sem
    /// `data_local`). O instante era a meia-noite local de algum aparelho; a
    /// hora UTC revela de que lado de Greenwich (`docs/data-do-dia.md` §4, a
    /// mesma regra do servidor e do Android): hora UTC ≥ 11 → aparelho a
    /// leste, o dia é o dia UTC + 1; senão, o próprio dia UTC.
    static func doInstanteDoServidor(_ instante: Date) -> DiaCivil {
        let utc = DiaCivil(instante: instante, fuso: aritmetica.timeZone)
        let hora = aritmetica.component(.hour, from: instante)
        return hora >= 11 ? utc.somando(dias: 1) : utc
    }

    /// Dia de um `DiaSoftex` gravado antes do V3 do banco, quando o dia era
    /// um instante (a meia-noite do fuso do aparelho no momento em que foi
    /// criado ou recebido). Sem mudar o dia que a pessoa vê:
    ///
    /// - se o instante é meia-noite no fuso atual do aparelho, é exatamente o
    ///   dia que a tela mostra hoje;
    /// - senão o dia foi gravado em outro fuso (viagem criada em Paris, celular
    ///   agora em São Paulo) e vale a regra do servidor
    ///   (`doInstanteDoServidor`), que acha a data em que foi criado.
    static func migrado(instante: Date, fusoDoAparelho: TimeZone) -> DiaCivil {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = fusoDoAparelho
        if cal.startOfDay(for: instante) == instante {
            return DiaCivil(instante: instante, fuso: fusoDoAparelho)
        }
        return doInstanteDoServidor(instante)
    }

    /// `"yyyy-MM-dd"` — o `data_local` do fio e a coluna do banco.
    var texto: String {
        String(format: "%04d-%02d-%02d", ano, mes, dia)
    }

    var description: String { texto }

    /// `…T00:00:00Z` desta data: o `data` (instante) que ainda vai no fio para
    /// o servidor antigo, que lê o dia em UTC e assim acerta em qualquer fuso.
    var meiaNoiteUTC: Date {
        Self.aritmetica.date(from: DateComponents(year: ano, month: mes, day: dia))!
    }

    /// O instante em que esta data começa no `fuso`. Só para quem precisa de
    /// um `Date` (o `DatePicker`, a fatura): o dia em si nunca é guardado assim.
    /// Parte do meio-dia e volta ao começo do dia: onde a meia-noite não
    /// existe (início do horário de verão à 00:00, como São Paulo em
    /// 04/11/2018), o dia começa à 01:00.
    func inicio(no fuso: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = fuso
        guard let meioDia = cal.date(from: DateComponents(year: ano, month: mes, day: dia, hour: 12)) else {
            return meiaNoiteUTC
        }
        return cal.startOfDay(for: meioDia)
    }

    /// A data `n` dias depois (antes, se negativo).
    func somando(dias n: Int) -> DiaCivil {
        let alvo = Self.aritmetica.date(byAdding: .day, value: n, to: meiaNoiteUTC) ?? meiaNoiteUTC
        return DiaCivil(instante: alvo, fuso: Self.aritmetica.timeZone)
    }

    /// Dias de calendário daqui até `outro` (negativo se `outro` vem antes).
    func dias(ate outro: DiaCivil) -> Int {
        Self.aritmetica.dateComponents([.day], from: meiaNoiteUTC, to: outro.meiaNoiteUTC).day ?? 0
    }

    /// 1 = domingo … 7 = sábado (como o `Calendar`).
    var diaDaSemana: Int {
        Self.aritmetica.component(.weekday, from: meiaNoiteUTC)
    }

    /// As datas de `self` até `fim`, inclusive (vazio se `fim` vem antes).
    func ate(_ fim: DiaCivil) -> [DiaCivil] {
        let n = dias(ate: fim)
        guard n >= 0 else { return [] }
        return (0...n).map { somando(dias: $0) }
    }

    static func < (a: DiaCivil, b: DiaCivil) -> Bool {
        (a.ano, a.mes, a.dia) < (b.ano, b.mes, b.dia)
    }

    /// Formata a data com `estilo` sem depender do fuso do aparelho: a data é
    /// lida da sua meia-noite UTC, formatada em UTC.
    func formatado(_ estilo: Date.FormatStyle) -> String {
        var estilo = estilo
        estilo.timeZone = Self.aritmetica.timeZone
        estilo.calendar = Self.aritmetica
        return meiaNoiteUTC.formatted(estilo)
    }
}
