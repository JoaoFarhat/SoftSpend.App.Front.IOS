import Foundation

nonisolated enum RespostaQuantoPosso {
    static let neutra = "Não achei uma viagem em andamento. Abra o SoftSpend."
    static let bloqueado = "Abra o SoftSpend para ver o saldo de hoje."

    static func texto(conteudo: ConteudoWidget, userIdAtual: String?, agora: Date,
                      calendario: Calendar) -> String {
        if case .bloqueado = conteudo { return bloqueado }
        guard case .painel(let painel) = conteudo,
              let userIdAtual,
              !userIdAtual.isEmpty,
              userIdAtual == painel.userId else { return neutra }

        let vigente = painel.vigente(em: agora, calendario: calendario)
        let cidade = nomeCidade(vigente.cidade)
        switch vigente.situacao(em: agora, calendario: calendario) {
        case .semViagem:
            return neutra

        case .antes(let diasFaltando):
            if diasFaltando == 1 {
                return "Sua viagem para \(cidade) começa amanhã"
            }
            return "Sua viagem para \(cidade) começa em \(diasFaltando) dias"

        case .durante(let livre, let gasto, _, _):
            if vigente.diaria == Decimal.zero {
                return "Você gastou \(formatarBRL(gasto)) hoje em \(cidade)."
            }
            if livre > Decimal.zero {
                return "Hoje em \(cidade) você ainda pode gastar \(formatarBRL(livre)). Já gastou \(formatarBRL(gasto)) da diária de \(formatarBRL(vigente.diaria))."
            }
            if livre == Decimal.zero {
                return "Você usou toda a diária de hoje em \(cidade) (\(formatarBRL(vigente.diaria)))."
            }
            return "Você passou \(formatarBRL(-livre)) da diária de hoje em \(cidade)."

        case .encerrada:
            return "Sua viagem para \(cidade) já terminou."
        }
    }
}
