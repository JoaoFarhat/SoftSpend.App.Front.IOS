import Foundation

nonisolated enum RespostaQuantoPosso {
    static let neutra = "Não achei uma viagem em andamento. Abra o SoftSpend."

    static func texto(painel: PainelHoje?, userIdAtual: String?, agora: Date,
                      calendario: Calendar = .current) -> String {
        guard let painel,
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
