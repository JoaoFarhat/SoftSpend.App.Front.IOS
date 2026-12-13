//
//  PainelHoje.swift
//  SoftSpend
//
//  Resumo "quanto posso gastar hoje" trocado com o widget pelo App Group
//  (`UserDefaults(suiteName:)`): o banco SwiftData fica fora do grupo —
//  mudar o banco de lugar é arriscado — então o app grava aqui só o que o
//  widget precisa mostrar (`Services/PainelHojeApp.swift`, lado do app).
//
//  Só Foundation e tipos `nonisolated`: este arquivo também compila no
//  target do widget (e o projeto usa SWIFT_DEFAULT_ACTOR_ISOLATION =
//  MainActor), então nada daqui pode depender do resto do app.
//

import Foundation

/// Um dia da viagem no painel.
nonisolated struct DiaPainel: Codable, Equatable, Sendable {
    /// Data de calendário `"yyyy-MM-dd"` (como o `data_local` do servidor).
    var data: String
    /// Soma dos gastos vivos do dia.
    var gasto: Decimal
}

/// O que o widget mostra para "hoje".
nonisolated enum SituacaoHoje: Equatable, Sendable {
    /// Sem resumo gravado ou viagem sem dias.
    case semViagem
    /// A viagem ainda não começou: faltam `diasFaltando` dias.
    case antes(diasFaltando: Int)
    /// Viagem em andamento: `livre` (diária menos o gasto do dia — negativo
    /// quando passa), `gasto` de hoje, `dia` de `de`.
    case durante(livre: Decimal, gasto: Decimal, dia: Int, de: Int)
    /// A viagem já terminou.
    case encerrada
}

/// O que o widget pode desenhar (`PainelHoje.conteudoDoWidget`).
nonisolated enum ConteudoWidget: Equatable, Sendable {
    /// "Bloquear o app" ligado: só `PainelHoje.textoBloqueado`, sem dado da viagem.
    case bloqueado
    /// Sem resumo gravado.
    case semViagem
    case painel(PainelHoje)
}

nonisolated struct PainelHoje: Codable, Equatable, Sendable {
    /// Versão do formato guardado: o widget ignora o que não entende.
    var versao: Int = 1
    var userId: String
    var cicloId: UUID
    var cidade: String
    var diaria: Decimal
    var dias: [DiaPainel]

    /// App Group compartilhado entre o app e o widget.
    static let suite = "group.br.com.softspend.app"
    /// Chave do resumo dentro do App Group.
    static let chave = "painelHoje"
    /// `kind` do widget que lê o resumo.
    static let kindWidget = "SoftSpendHoje"

    /// Situação de `agora` na viagem do resumo. O dia de hoje é achado pelo
    /// texto `"yyyy-MM-dd"` no calendário gregoriano com o fuso do
    /// `calendario` (o do aparelho, por padrão) — a mesma regra de
    /// `DiaDoCalendario.texto`, reimplementada aqui porque o widget compila
    /// este arquivo sem o `Services` do app.
    func situacao(em agora: Date, calendario: Calendar = .current) -> SituacaoHoje {
        let cal = Self.gregoriano(calendario)
        let hoje = Self.texto(de: agora, calendario: cal)

        let ordenados = dias.sorted { $0.data < $1.data }
        guard let primeiro = ordenados.first, let ultimo = ordenados.last else { return .semViagem }

        if hoje < primeiro.data {
            return .antes(diasFaltando: Self.diasEntre(hoje, e: primeiro.data, calendario: cal))
        }
        if hoje > ultimo.data { return .encerrada }

        if let i = ordenados.firstIndex(where: { $0.data == hoje }) {
            let gasto = ordenados[i].gasto
            return .durante(livre: diaria - gasto, gasto: gasto, dia: i + 1, de: ordenados.count)
        }
        // Buraco no meio (dia fora da lista): hoje conta como dia sem gasto.
        let posicao = ordenados.filter { $0.data < hoje }.count + 1
        return .durante(livre: diaria, gasto: 0, dia: posicao, de: ordenados.count)
    }

    // MARK: Bloqueio do app (docs/bloqueio-do-app.md)

    /// Chave da escolha "Bloquear o app" no mesmo `UserDefaults` do App
    /// Group: o app grava (`BloqueioSalvo`) e o widget lê a cada linha do tempo.
    static let chaveBloqueio = "bloqueioAtivo"

    /// O que o widget mostra no lugar da viagem com o bloqueio ligado.
    static let textoBloqueado = "Abra o app para ver"

    /// "Bloquear o app" ligado (ausente = desligado).
    static func bloqueioAtivo(em defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: chaveBloqueio)
    }

    static func gravarBloqueioAtivo(_ ativo: Bool, em defaults: UserDefaults) {
        defaults.set(ativo, forKey: chaveBloqueio)
    }

    /// O conteúdo do widget: com o bloqueio ligado, nunca o resumo — nem
    /// cidade, nem dia, nem valor —, mesmo que um resumo antigo tenha ficado
    /// gravado. É a única leitura que o widget deve fazer.
    static func conteudoDoWidget(de defaults: UserDefaults) -> ConteudoWidget {
        if bloqueioAtivo(em: defaults) { return .bloqueado }
        guard let painel = ler(de: defaults) else { return .semViagem }
        return .painel(painel)
    }

    /// O resumo gravado; `nil` sem nada salvo ou com conteúdo ilegível
    /// (versão antiga, arquivo corrompido — o app regrava no próximo envio).
    static func ler(de defaults: UserDefaults) -> PainelHoje? {
        guard let dados = defaults.data(forKey: chave) else { return nil }
        return try? JSONDecoder().decode(PainelHoje.self, from: dados)
    }

    /// Grava o resumo. Devolve `true` só quando o conteúdo mudou — é o que
    /// decide se o widget precisa recarregar (`PainelHojeApp.atualizar`).
    /// A comparação é pelo valor lido de volta, não pelos bytes: o que
    /// interessa é o resumo mudar, não a serialização ser idêntica.
    @discardableResult
    static func gravar(_ painel: PainelHoje, em defaults: UserDefaults) -> Bool {
        if ler(de: defaults) == painel { return false }
        guard let dados = try? JSONEncoder().encode(painel) else { return false }
        defaults.set(dados, forKey: chave)
        return true
    }

    /// Tira o resumo gravado (conta excluída, última viagem apagada). Devolve
    /// `true` quando havia algo para apagar.
    @discardableResult
    static func apagar(em defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: chave) != nil else { return false }
        defaults.removeObject(forKey: chave)
        return true
    }

    /// Gregoriano com o fuso do `calendario` recebido: o `"yyyy-MM-dd"` tem
    /// que ser gregoriano mesmo num aparelho com outro calendário (o
    /// budista leria ano 2569), e o dia muda com o fuso.
    static func gregoriano(_ calendario: Calendar) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendario.timeZone
        return cal
    }

    /// `"yyyy-MM-dd"` dos componentes de `data` no `calendario` — a data de
    /// calendário, não o instante (mesma regra de `DiaDoCalendario.texto`).
    static func texto(de data: Date, calendario: Calendar) -> String {
        let c = calendario.dateComponents([.year, .month, .day], from: data)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Dias de calendário entre duas datas `"yyyy-MM-dd"`; 0 se algum texto
    /// não é uma data nesse formato.
    private static func diasEntre(_ de: String, e ate: String, calendario: Calendar) -> Int {
        guard let ini = inicioDoDia(de, calendario: calendario),
              let fim = inicioDoDia(ate, calendario: calendario) else { return 0 }
        return calendario.dateComponents([.day], from: ini, to: fim).day ?? 0
    }

    /// O início do dia `"yyyy-MM-dd"` no `calendario`; `nil` fora do formato.
    private static func inicioDoDia(_ texto: String, calendario: Calendar) -> Date? {
        let partes = texto.split(separator: "-", omittingEmptySubsequences: false)
        guard partes.count == 3,
              let ano = Int(partes[0]), let mes = Int(partes[1]), let dia = Int(partes[2]) else {
            return nil
        }
        return calendario.date(from: DateComponents(year: ano, month: mes, day: dia))
    }
}
