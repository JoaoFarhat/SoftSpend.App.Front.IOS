//
//  DivisaoDoGasto.swift
//  SoftSpend
//

import Foundation

/// Pessoa da viagem além do dono, no JSON de `ciclos.participantes` do
/// servidor (`{"id": "ana", "nome": "Ana"}`). O dono não entra nesta lista:
/// na divisão ele é sempre o id reservado `eu`.
nonisolated struct Participante: Codable, Equatable, Sendable {
    var id: String
    var nome: String
}

/// Divisão de um gasto no JSON de `gastos.divisao` do servidor:
/// `{pago_por, modo: "igual"|"valores", entre: [ids], partes: {id: valor}}`.
/// `partes` só existe no modo `valores`; no modo `igual` a conta é refeita a
/// cada leitura, porque o resto dos centavos depende da ordem do grupo.
nonisolated struct DivisaoDoGasto: Codable, Equatable, Sendable {
    enum Modo: String, Codable, Equatable, Sendable {
        case igual
        case valores
    }

    var pagoPor: String
    var modo: Modo
    var entre: [String]
    var partes: [String: Decimal]?

    enum CodingKeys: String, CodingKey {
        case pagoPor = "pago_por"
        case modo
        case entre
        case partes
    }
}

/// Chave dinâmica de `partes`: os ids dos participantes não são conhecidos
/// antes de abrir o JSON.
nonisolated private struct ChaveDeParte: CodingKey {
    var stringValue: String
    init?(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { return nil }
}

nonisolated extension DivisaoDoGasto {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pagoPor = try c.decode(String.self, forKey: .pagoPor)
        modo = try c.decode(Modo.self, forKey: .modo)
        entre = try c.decode([String].self, forKey: .entre)

        guard c.contains(.partes), !(try c.decodeNil(forKey: .partes)) else {
            partes = nil
            return
        }
        let container = try c.nestedContainer(keyedBy: ChaveDeParte.self, forKey: .partes)
        var lidas: [String: Decimal] = [:]
        for chave in container.allKeys {
            if let numero = try? container.decode(Decimal.self, forKey: chave) {
                lidas[chave.stringValue] = numero
            } else if let texto = try? container.decode(String.self, forKey: chave),
                      let numero = Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX")) {
                lidas[chave.stringValue] = numero
            } else {
                var caminho = container.codingPath
                caminho.append(chave)
                throw DecodingError.typeMismatch(
                    Decimal.self,
                    DecodingError.Context(
                        codingPath: caminho,
                        debugDescription: "partes deve ter valores decimais"
                    )
                )
            }
        }
        partes = lidas
    }

    /// No modo `igual` a chave `partes` não vai ao servidor nem aparece na
    /// resposta — mesmo se um objeto montado à mão tiver algo nela.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pagoPor, forKey: .pagoPor)
        try c.encode(modo, forKey: .modo)
        try c.encode(entre, forKey: .entre)
        if modo == .valores {
            try c.encodeIfPresent(partes, forKey: .partes)
        }
    }
}

/// Monta o acerto da viagem a partir das divisões gravadas nos gastos. Só
/// cálculo puro sobre `Decimal`, sem SwiftData nem tela; a divisão em si fica
/// no `AcertoViagem`, que aqui ganha a ordem do grupo e a tolerância a gastos
/// com pendência (eles viram "a refazer" em vez de derrubar o acerto inteiro).
nonisolated enum AcertoDaViagem {
    /// Id reservado ao dono da viagem no JSON da divisão.
    static let idDono = "eu"
    /// Nome do dono na lista do grupo e no texto compartilhado.
    static let nomeDono = "Você"

    /// O gasto como o cálculo precisa dele, já desligado do `@Model`.
    struct Gasto: Equatable, Sendable {
        var id: UUID
        var titulo: String
        /// Valor do gasto em reais (já convertido, quando em outra moeda).
        var valor: Decimal
        var divisao: DivisaoDoGasto?
    }

    /// Saldo de uma pessoa do grupo: positivo é a receber, negativo a pagar.
    struct Saldo: Equatable, Sendable {
        var id: String
        var nome: String
        var saldo: Decimal
    }

    /// O acerto montado. `saldos` segue sempre a ordem do grupo ("Você" e
    /// depois os participantes na ordem gravada); `suaPartePorGasto` tem uma
    /// entrada para cada gasto que entrou no acerto, mesmo quando a parte de
    /// "eu" é zero. Gastos cuja divisão não fecha ficam fora das duas contas
    /// e aparecem em `aRefazer`, na ordem recebida.
    struct Resultado: Equatable, Sendable {
        var saldos: [Saldo]
        var transferencias: [AcertoViagem.Transferencia]
        var suaPartePorGasto: [UUID: Decimal]
        var aRefazer: [Gasto]

        /// Texto do botão "Compartilhar": uma linha por transferência, com
        /// nomes em vez de ids e valores em pt-BR.
        /// Ex.: `Acerto da viagem Praia\nBeto paga R$ 40,00 a Ana`.
        func textoCompartilhar(titulo: String) -> String {
            let nomes = Dictionary(uniqueKeysWithValues: saldos.map { ($0.id, $0.nome) })
            func nome(_ id: String, noInicioDaFrase: Bool) -> String {
                let nome = nomes[id] ?? id
                guard id == AcertoDaViagem.idDono, !noInicioDaFrase else { return nome }
                return nome.lowercased()
            }

            var linhas = ["Acerto da viagem \(titulo)"]
            for transferencia in transferencias {
                let de = nome(transferencia.de, noInicioDaFrase: true)
                let para = nome(transferencia.para, noInicioDaFrase: false)
                linhas.append("\(de) paga \(formatarBRL(transferencia.valor)) a \(para)")
            }
            return linhas.joined(separator: "\n")
        }
    }

    /// Junta as divisões válidas e calcula o acerto. Um gasto sem `divisao`
    /// é só do dono: foi pago por "eu" e consumido por "eu" inteiro. Um gasto
    /// cuja divisão menciona alguém de fora do grupo, tem `entre` vazio, traz
    /// `partes` no modo errado ou tem valores que não somam o `valor` vai para
    /// `aRefazer` e não entra no acerto — os demais continuam fechando.
    static func montar(participantes: [Participante], gastos: [Gasto]) -> Resultado {
        let grupo = grupoOrdenado(participantes)
        var saldosPorId: [String: Decimal] = [:]
        var suaParte: [UUID: Decimal] = [:]
        var refazer: [Gasto] = []

        for gasto in gastos {
            let dividido: AcertoViagem.GastoDividido
            if let divisao = gasto.divisao {
                guard let partes = partesValidas(divisao, valor: gasto.valor, grupo: grupo) else {
                    refazer.append(gasto)
                    continue
                }
                dividido = .init(valor: gasto.valor, pagoPor: divisao.pagoPor,
                                 partes: partes)
            } else {
                dividido = .init(valor: gasto.valor, pagoPor: idDono,
                                 partes: [idDono: gasto.valor])
            }

            // Cada gasto fecha a própria conta antes de entrar no total. Se
            // uma divisão inconsistente passar pela validação, só ela vira
            // pendência — nunca zera o acerto dos demais em silêncio.
            do {
                let parcial = try AcertoViagem.saldos([dividido])
                for (id, saldo) in parcial {
                    saldosPorId[id, default: 0] += saldo
                }
                suaParte[gasto.id] = dividido.partes[idDono] ?? 0
            } catch {
                refazer.append(gasto)
            }
        }

        let saldos = grupo.map {
            Saldo(id: $0.id, nome: $0.nome, saldo: saldosPorId[$0.id] ?? 0)
        }
        return Resultado(
            saldos: saldos,
            transferencias: AcertoViagem.acerto(saldosPorId),
            suaPartePorGasto: suaParte,
            aRefazer: refazer
        )
    }

    /// "Você" primeiro e os participantes na ordem gravada. Id repetido (ou
    /// o reservado "eu") vale uma vez só, como na divisão em partes iguais.
    private static func grupoOrdenado(_ participantes: [Participante]) -> [(id: String, nome: String)] {
        var grupo: [(id: String, nome: String)] = [(id: idDono, nome: nomeDono)]
        var vistos: Set<String> = [idDono]
        for participante in participantes {
            guard !participante.id.isEmpty, vistos.insert(participante.id).inserted else { continue }
            grupo.append((id: participante.id, nome: participante.nome))
        }
        return grupo
    }

    /// As partes exatas de uma divisão válida, ou `nil` quando ela vira
    /// pendência. No modo `igual` os ids de `entre` são postos na ordem do
    /// grupo antes de chamar `AcertoViagem.dividirIgual` — é essa ordem (não
    /// a do JSON) que recebe os centavos do resto.
    private static func partesValidas(
        _ divisao: DivisaoDoGasto,
        valor: Decimal,
        grupo: [(id: String, nome: String)]
    ) -> [String: Decimal]? {
        let idsDoGrupo = Set(grupo.map { $0.id })
        guard idsDoGrupo.contains(divisao.pagoPor),
              !divisao.entre.isEmpty,
              divisao.entre.allSatisfy({ idsDoGrupo.contains($0) }) else {
            return nil
        }

        switch divisao.modo {
        case .igual:
            guard divisao.partes == nil else { return nil }
            let emOrdemDoGrupo = grupo.compactMap { pessoa in
                divisao.entre.contains(pessoa.id) ? pessoa.id : nil
            }
            guard emOrdemDoGrupo.count == Set(divisao.entre).count else { return nil }
            let partes = AcertoViagem.dividirIgual(valor, entre: emOrdemDoGrupo)
            // `dividirIgual` arredonda a centavos antes de dividir. Um valor
            // com sub-centavo (10,005) não fecha mais ao somar as partes e
            // precisa virar pendência, nunca um acerto arredondado em segredo.
            guard partes.values.reduce(0, +) == valor else { return nil }
            return partes

        case .valores:
            guard let partes = divisao.partes,
                  Set(partes.keys) == Set(divisao.entre),
                  partes.keys.allSatisfy({ idsDoGrupo.contains($0) }),
                  partes.values.allSatisfy({ $0 >= 0 }),
                  partes.values.reduce(0, +) == valor else {
                return nil
            }
            return partes
        }
    }
}
