import Foundation

/// Estado da seção "Grupo" da edição da viagem (plano "Dividir a viagem",
/// regra 1): "Você" fixo + até 20 nomes. Cada nome tem um id que não muda ao
/// renomear; só sai do grupo quem não está em nenhum gasto vivo. Só valor,
/// sem SwiftData: a tela lê a viagem e entrega o que precisa.
struct EdicaoGrupo: Equatable {
    /// Teto do servidor (`ciclos.participantes`, até 20 nomes além do dono).
    static let maxPessoas = 20
    /// Teto do servidor para cada nome (1 a 40 caracteres).
    static let maxNome = 40

    /// O grupo como a tela mostra e o envio grava (sem o dono).
    private(set) var participantes: [Participante]
    /// Como a viagem abriu: compara para saber se o grupo mudou.
    let originais: [Participante]
    /// Ids que aparecem em algum gasto vivo da viagem (quem pagou, entre
    /// quem, partes). Esses não podem sair do grupo.
    var idsEmGasto: Set<String>
    /// Texto do campo "Adicionar pessoa".
    var novoNome = ""

    init(participantes: [Participante], idsEmGasto: Set<String> = []) {
        self.participantes = participantes
        self.originais = participantes
        self.idsEmGasto = idsEmGasto
    }

    /// Viagem com grupo (ao menos um nome além do dono).
    var temGrupo: Bool { !participantes.isEmpty }

    var cabeMais: Bool { participantes.count < Self.maxPessoas }

    /// O grupo foi mudado nesta edição (nome, ordem, entrada ou saída).
    var mudou: Bool { participantes != originais }

    /// O que vai para `editCiclo(participantes:)`: `nil` sem mudança (o
    /// servidor mantém o que tem — viagem sem grupo não manda nada); `[]`
    /// quando todos saíram, que tira o grupo lá também.
    var paraSalvar: [Participante]? { mudou ? participantes : nil }

    /// Primeiro problema que impede salvar; `nil` quando pode.
    var erro: String? {
        if participantes.contains(where: { Self.limpo($0.nome).isEmpty }) {
            return "Dê um nome para cada pessoa do grupo."
        }
        if let repetido = nomeRepetido {
            return "\(repetido) aparece duas vezes no grupo. Use nomes diferentes."
        }
        return nil
    }

    func podeTirar(_ id: String) -> Bool { !idsEmGasto.contains(id) }

    /// Motivo do "Adicionar" desligado, para a tela e o VoiceOver.
    var motivoNaoAdiciona: String? {
        if !cabeMais { return "O grupo já tem \(Self.maxPessoas) pessoas além de você." }
        let nome = Self.limpo(novoNome)
        if nome.isEmpty { return nil }
        if Self.ehVoce(nome) { return "Você já está no grupo." }
        if participantes.contains(where: { Self.mesmoNome($0.nome, nome) }) {
            return "\(nome) já está no grupo."
        }
        return nil
    }

    var podeAdicionar: Bool {
        !Self.limpo(novoNome).isEmpty && motivoNaoAdiciona == nil
    }

    /// Adiciona `novoNome` ao fim do grupo com um id novo e limpa o campo.
    /// `false` (sem mudar nada) quando o nome está vazio, repetido ou o grupo
    /// está cheio.
    @discardableResult
    mutating func adicionar() -> Bool {
        guard podeAdicionar else { return false }
        let nome = Self.cortar(Self.limpo(novoNome))
        participantes.append(Participante(id: novoId(), nome: nome))
        novoNome = ""
        return true
    }

    /// Troca o nome mantendo o id (os gastos continuam apontando para ele).
    mutating func renomear(_ id: String, para nome: String) {
        guard let i = participantes.firstIndex(where: { $0.id == id }) else { return }
        participantes[i].nome = Self.cortar(nome)
    }

    /// Tira a pessoa do grupo; `false` se ela está em algum gasto.
    @discardableResult
    mutating func tirar(_ id: String) -> Bool {
        guard podeTirar(id) else { return false }
        participantes.removeAll { $0.id == id }
        return true
    }

    /// Nomes aparados, como vão para o servidor.
    mutating func aparar() {
        for i in participantes.indices {
            participantes[i].nome = Self.limpo(participantes[i].nome)
        }
    }

    // MARK: Ids e nomes

    /// Id curto e estável ("p" + 8 caracteres hexadecimais), nunca o "eu"
    /// do dono nem um id já usado no grupo ou nos gastos.
    private func novoId() -> String {
        let usados = Set(participantes.map(\.id)).union(originais.map(\.id)).union(idsEmGasto)
        while true {
            let id = "p" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
            if id != AcertoDaViagem.idDono, !usados.contains(id) { return id }
        }
    }

    private var nomeRepetido: String? {
        var vistos: [String] = []
        for p in participantes {
            let nome = Self.limpo(p.nome)
            if Self.ehVoce(nome) || vistos.contains(where: { Self.mesmoNome($0, nome) }) { return nome }
            vistos.append(nome)
        }
        return nil
    }

    static func limpo(_ nome: String) -> String {
        nome.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cortar(_ nome: String) -> String {
        String(nome.prefix(maxNome))
    }

    private static func mesmoNome(_ a: String, _ b: String) -> Bool {
        limpo(a).compare(limpo(b), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private static func ehVoce(_ nome: String) -> Bool {
        mesmoNome(nome, AcertoDaViagem.nomeDono)
    }
}

/// O grupo novo tira alguém que ainda está num gasto vivo da viagem (regra
/// 1). Lançado pelo `CiclosViewModel.editCiclo` antes de mexer no banco.
nonisolated struct ErroGrupoComGasto: LocalizedError, Equatable {
    var errorDescription: String? {
        "Só sai do grupo quem não está em nenhum gasto da viagem."
    }
}

/// Leituras da viagem que a divisão usa nas telas.
enum GrupoDaViagem {
    /// O grupo da viagem (sem o dono) quando ela tem grupo; `nil` sem grupo,
    /// com a lista vazia ou numa forma que esta versão não entende.
    static func participantes(_ ciclo: CicloSoftex?) -> [Participante]? {
        guard let lista = ciclo?.participantes, !lista.isEmpty else { return nil }
        return lista
    }

    /// O grupo foi gravado numa forma que esta versão não lê: a tela não o
    /// edita (reescrever apagaria o que um aparelho mais novo gravou).
    static func grupoIlegivel(_ ciclo: CicloSoftex) -> Bool {
        ciclo.participantesJSON != nil && ciclo.participantes == nil
    }

    /// Ids citados em gastos vivos da viagem: quem pagou, entre quem e as
    /// partes. Um gasto vivo com `divisaoJSON` não vazio que esta versão não
    /// lê coloca o grupo inteiro (com o dono) nessa lista: sem saber quem a
    /// divisão cita, ninguém pode sair — o servidor recusaria com 422 e a
    /// viagem ficaria falhando.
    static func idsEmGasto(_ ciclo: CicloSoftex) -> Set<String> {
        var ids = Set<String>()
        let grupoTodo = Set((ciclo.participantes ?? []).map(\.id)).union([AcertoDaViagem.idDono])
        for dia in ciclo.dias ?? [] {
            for gasto in dia.gastos where gasto.deletadoEm == nil {
                if divisaoIlegivel(gasto) {
                    ids.formUnion(grupoTodo)
                    continue
                }
                guard let divisao = gasto.divisao else { continue }
                ids.insert(divisao.pagoPor)
                ids.formUnion(divisao.entre)
                if let partes = divisao.partes { ids.formUnion(partes.keys) }
            }
        }
        return ids
    }

    /// Divisão guardada que esta versão não consegue ler. O texto vazio não
    /// conta: sem conteúdo não há ninguém citado.
    private static func divisaoIlegivel(_ gasto: GastosDia) -> Bool {
        guard let texto = gasto.divisaoJSON, !texto.isEmpty else { return false }
        return gasto.divisao == nil
    }
}
