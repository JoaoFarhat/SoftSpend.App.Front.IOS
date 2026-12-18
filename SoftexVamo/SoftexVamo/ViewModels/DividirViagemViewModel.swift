import Foundation

/// O que a tela "Dividir a viagem" mostra, já em texto: o saldo de cada um,
/// as transferências que zeram a conta, os gastos com divisão pendente e o
/// texto do "Compartilhar". A conta é a do `AcertoDaViagem`
/// (`Services/DivisaoDoGasto.swift`); aqui só a leitura da viagem e as frases
/// (as mesmas na tela e no VoiceOver). Sempre em reais (regra 5).
struct ModeloDividirViagem: Equatable {
    struct LinhaSaldo: Equatable, Identifiable {
        var id: String
        var nome: String
        var saldo: Decimal
        /// "recebe R$ 40,00", "paga R$ 12,50" ou "está quite".
        var situacao: String
        /// A frase inteira do VoiceOver: "Ana recebe R$ 40,00".
        var frase: String
    }

    struct LinhaTransferencia: Equatable, Identifiable {
        var id: Int
        var de: String
        var para: String
        var valor: Decimal
        /// "Beto paga R$ 40,00 a Ana" — a mesma frase na tela e no VoiceOver.
        var frase: String
    }

    struct Pendencia: Equatable, Identifiable {
        enum Motivo: Equatable {
            /// Divisão por valores que não soma mais o valor do gasto (regra 4)
            /// ou que cita alguém de fora do grupo.
            case aRefazer
            /// Divisão gravada numa forma que esta versão não lê.
            case versaoNova
        }
        var id: UUID
        var titulo: String
        var valor: Decimal
        var motivo: Motivo

        var explicacao: String {
            switch motivo {
            case .aRefazer: return "Divisão a refazer"
            case .versaoNova: return "Divisão feita numa versão mais nova do app"
            }
        }

        var frase: String {
            "\(titulo), \(formatarBRL(valor)). \(explicacao)"
        }
    }

    var saldos: [LinhaSaldo]
    var transferencias: [LinhaTransferencia]
    var pendencias: [Pendencia]
    /// Texto do "Compartilhar" (uma linha por transferência).
    var textoCompartilhar: String

    /// Com pendência o acerto está incompleto: a tela não o compartilha.
    var podeCompartilhar: Bool { pendencias.isEmpty && !transferencias.isEmpty }

    /// Sem transferências: ninguém deve nada a ninguém (ainda).
    var quites: Bool { transferencias.isEmpty }

    static let tituloPendencias = "Gastos com divisão pendente"
    static let avisoPendencias =
        "O acerto abaixo não conta estes gastos. Abra cada um e refaça a divisão para fechar a conta."
    static let textoQuites = "Ninguém deve nada a ninguém por enquanto."

    // MARK: Montagem

    /// Monta a tela a partir do grupo e dos gastos já desligados do `@Model`.
    /// `ilegiveis` são os gastos com divisão que esta versão não lê: entram
    /// só como pendência (nunca como gasto só do dono, o que mudaria a conta).
    static func montar(titulo: String, participantes: [Participante],
                       gastos: [AcertoDaViagem.Gasto], ilegiveis: [AcertoDaViagem.Gasto] = []) -> Self {
        let resultado = AcertoDaViagem.montar(participantes: participantes, gastos: gastos)
        let nomes = Dictionary(resultado.saldos.map { ($0.id, $0.nome) }, uniquingKeysWith: { a, _ in a })

        let saldos = resultado.saldos.map { s in
            let situacao: String
            if s.saldo > 0 {
                situacao = "recebe \(formatarBRL(s.saldo))"
            } else if s.saldo < 0 {
                situacao = "paga \(formatarBRL(-s.saldo))"
            } else {
                situacao = "está quite"
            }
            return LinhaSaldo(id: s.id, nome: s.nome, saldo: s.saldo, situacao: situacao,
                              frase: "\(s.nome) \(situacao)")
        }

        let transferencias = resultado.transferencias.enumerated().map { item in
            let t = item.element
            let de = nome(t.de, nomes: nomes, noInicio: true)
            let para = nome(t.para, nomes: nomes, noInicio: false)
            return LinhaTransferencia(id: item.offset, de: t.de, para: t.para, valor: t.valor,
                                      frase: "\(de) paga \(formatarBRL(t.valor)) a \(para)")
        }

        let pendencias = resultado.aRefazer.map {
            Pendencia(id: $0.id, titulo: $0.titulo, valor: $0.valor, motivo: .aRefazer)
        } + ilegiveis.map {
            Pendencia(id: $0.id, titulo: $0.titulo, valor: $0.valor, motivo: .versaoNova)
        }

        return ModeloDividirViagem(saldos: saldos, transferencias: transferencias,
                                   pendencias: pendencias,
                                   textoCompartilhar: resultado.textoCompartilhar(titulo: titulo))
    }

    /// Lê a viagem: gastos vivos de dias vivos, na ordem dos dias e da
    /// criação. Valor sempre em reais (o `valor` do gasto já é o convertido).
    static func montar(ciclo: CicloSoftex) -> Self {
        var gastos: [AcertoDaViagem.Gasto] = []
        var ilegiveis: [AcertoDaViagem.Gasto] = []
        let dias = (ciclo.dias ?? []).filter { $0.deletadoEm == nil }.sorted { $0.dataLocal < $1.dataLocal }
        for dia in dias {
            let vivos = dia.gastos.filter { $0.deletadoEm == nil }.sorted { $0.criadoEm < $1.criadoEm }
            for g in vivos {
                let divisao = g.divisao
                let gasto = AcertoDaViagem.Gasto(id: g.id, titulo: g.titulo, valor: g.valor, divisao: divisao)
                if g.divisaoJSON != nil && divisao == nil {
                    ilegiveis.append(gasto)
                } else {
                    gastos.append(gasto)
                }
            }
        }
        return montar(titulo: nomeCidade(ciclo.titulo), participantes: ciclo.participantes ?? [],
                      gastos: gastos, ilegiveis: ilegiveis)
    }

    /// "Você" no começo da frase, "você" no meio, como no texto compartilhado.
    private static func nome(_ id: String, nomes: [String: String], noInicio: Bool) -> String {
        let nome = nomes[id] ?? id
        guard id == AcertoDaViagem.idDono, !noInicio else { return nome }
        return nome.lowercased()
    }
}
