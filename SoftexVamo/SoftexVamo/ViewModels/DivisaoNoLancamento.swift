import Foundation

/// Estado de "Pagou" e "Dividir entre" no lançamento e na edição do gasto
/// (plano "Dividir a viagem", regras 2 a 4). Só existe em viagem com grupo;
/// sem grupo o `RascunhoGasto` nem cria este estado e a tela fica como antes.
/// Só valor, sem SwiftData nem tela.
struct EdicaoDivisao: Equatable {
    /// "Você" e depois o grupo, na ordem gravada (é a ordem que recebe os
    /// centavos do resto na divisão em partes iguais).
    let pessoas: [Participante]
    var pagoPor: String
    var modo: DivisaoDoGasto.Modo
    /// Quem entra na divisão (a ordem vem de `pessoas`).
    private(set) var entre: Set<String>
    /// Campo de cada pessoa no modo `valores`, em reais, como digitado.
    private(set) var valoresTexto: [String: String] = [:]

    static let dono = Participante(id: AcertoDaViagem.idDono, nome: AcertoDaViagem.nomeDono)

    /// Gasto novo: "Você" pagou e divide em partes iguais com todo o grupo.
    init(grupo: [Participante]) {
        let pessoas = Self.ordenar(grupo)
        self.pessoas = pessoas
        pagoPor = AcertoDaViagem.idDono
        modo = .igual
        entre = Set(pessoas.map(\.id))
    }

    /// Edição: abre com a divisão guardada; sem divisão, "só seu" (você pagou
    /// e é o único em "Dividir entre"), que salva igual ao que era. `nil`
    /// quando a divisão cita alguém de fora do grupo — a tela não a mostra e
    /// o gasto salva sem mexer nela.
    init?(grupo: [Participante], divisao: DivisaoDoGasto?) {
        let pessoas = Self.ordenar(grupo)
        let ids = Set(pessoas.map(\.id))
        self.pessoas = pessoas
        guard let divisao else {
            pagoPor = AcertoDaViagem.idDono
            modo = .igual
            entre = [AcertoDaViagem.idDono]
            return
        }
        let citados = [divisao.pagoPor] + divisao.entre + Array((divisao.partes ?? [:]).keys)
        guard citados.allSatisfy(ids.contains) else { return nil }
        pagoPor = divisao.pagoPor
        modo = divisao.modo
        entre = Set(divisao.entre)
        if divisao.modo == .valores {
            for (id, parte) in divisao.partes ?? [:] {
                valoresTexto[id] = textoValorBRL(parte)
            }
        }
    }

    // MARK: Leitura

    /// As pessoas marcadas em "Dividir entre", na ordem do grupo.
    var selecionados: [String] { pessoas.map(\.id).filter(entre.contains) }

    func estaDentro(_ id: String) -> Bool { entre.contains(id) }

    func nome(_ id: String) -> String {
        pessoas.first { $0.id == id }?.nome ?? id
    }

    func texto(de id: String) -> String { valoresTexto[id] ?? "" }

    /// Parte de cada um num gasto de `valor` reais: em partes iguais, a conta
    /// do acerto (centavo do resto para os primeiros do grupo); em valores, o
    /// digitado (vazio = 0; ilegível = `nil`).
    func parte(de id: String, valor: Decimal) -> Decimal? {
        guard entre.contains(id) else { return nil }
        switch modo {
        case .igual:
            return AcertoViagem.dividirIgual(valor, entre: selecionados)[id]
        case .valores:
            let texto = valoresTexto[id] ?? ""
            if texto.trimmingCharacters(in: .whitespaces).isEmpty { return 0 }
            return lerValorDigitado(texto)
        }
    }

    /// Soma dos valores digitados dos marcados; `nil` se algum não é número.
    var somaValores: Decimal? {
        var soma: Decimal = 0
        for id in selecionados {
            guard let parte = parte(de: id, valor: 0) else { return nil }
            soma += parte
        }
        return soma
    }

    /// Quanto falta (positivo) ou sobra (negativo) para os valores somarem o
    /// gasto; `nil` fora do modo `valores` ou com valor ilegível.
    func diferenca(valor: Decimal) -> Decimal? {
        guard modo == .valores, let soma = somaValores else { return nil }
        return valor - soma
    }

    /// A divisão pode ser salva com um gasto de `valor` reais: alguém em
    /// "Dividir entre" e, em `valores`, a soma exata (regra 4).
    func confere(valor: Decimal) -> Bool {
        guard !entre.isEmpty, pessoas.contains(where: { $0.id == pagoPor }) else { return false }
        switch modo {
        case .igual:
            return true
        case .valores:
            return diferenca(valor: valor) == 0
        }
    }

    /// "Só seu": você pagou e é o único na divisão — o gasto fica sem
    /// divisão, como os de viagem sem grupo.
    var soDoDono: Bool {
        pagoPor == AcertoDaViagem.idDono && entre == [AcertoDaViagem.idDono]
    }

    /// A divisão que vai para o gasto; `nil` = só seu (sem divisão).
    func divisao(valor: Decimal) -> DivisaoDoGasto? {
        guard !soDoDono else { return nil }
        let ids = selecionados
        switch modo {
        case .igual:
            return DivisaoDoGasto(pagoPor: pagoPor, modo: .igual, entre: ids, partes: nil)
        case .valores:
            var partes: [String: Decimal] = [:]
            for id in ids { partes[id] = parte(de: id, valor: valor) ?? 0 }
            return DivisaoDoGasto(pagoPor: pagoPor, modo: .valores, entre: ids, partes: partes)
        }
    }

    /// Linha de apoio sob a lista no modo `valores`.
    func textoSoma(valor: Decimal) -> String? {
        guard modo == .valores else { return nil }
        guard let diferenca = diferenca(valor: valor) else {
            return "Confira os valores: algum não é um número."
        }
        if diferenca == 0 { return "A soma bate com o valor do gasto." }
        if diferenca > 0 { return "Faltam \(formatarBRL(diferenca)) para a soma bater." }
        return "A soma passa \(formatarBRL(-diferenca)) do valor do gasto."
    }

    // MARK: Mudanças

    mutating func alternar(_ id: String) {
        if entre.contains(id) { entre.remove(id) } else { entre.insert(id) }
    }

    mutating func editarValor(_ id: String, _ texto: String) {
        valoresTexto[id] = String(texto.filter { ("0"..."9").contains($0) || $0 == "," || $0 == "." })
    }

    /// Troca o modo. Indo para `valores` sem nada digitado, cada campo já
    /// vem com a parte igual (fica só ajustar).
    mutating func trocarModo(_ novo: DivisaoDoGasto.Modo, valor: Decimal) {
        guard novo != modo else { return }
        if novo == .valores, selecionados.allSatisfy({ (valoresTexto[$0] ?? "").isEmpty }) {
            let iguais = AcertoViagem.dividirIgual(valor, entre: selecionados)
            for (id, parte) in iguais { valoresTexto[id] = textoValorBRL(parte) }
        }
        modo = novo
    }

    private static func ordenar(_ grupo: [Participante]) -> [Participante] {
        var vistos: Set<String> = [AcertoDaViagem.idDono]
        var lista = [dono]
        for p in grupo where !p.id.isEmpty && vistos.insert(p.id).inserted {
            lista.append(p)
        }
        return lista
    }
}
