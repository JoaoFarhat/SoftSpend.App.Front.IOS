import Foundation

/// Um dia da viagem, já com os valores derivados para as barras.
nonisolated struct DiaResumo: Identifiable {
    /// A data de calendário do dia (`docs/fuso-horario.md`).
    let id: DiaCivil
    let data: DiaCivil
    let gasto: Decimal
    let diaria: Decimal
    let ehHoje: Bool
    let futuro: Bool

    var passou: Decimal { max(0, gasto - diaria) }
    /// Sem diária (0) não há estouro, como em `SecaoGastosDia`.
    var estourou: Bool { diaria > 0 && gasto > diaria }

    /// gasto / diária, limitado a 0...1.25. Vale 0 quando a diária é zero.
    var proporcao: Double {
        guard diaria > 0 else { return 0 }
        let p = NSDecimalNumber(decimal: gasto / diaria).doubleValue
        return min(max(p, 0), 1.25)
    }
}

nonisolated enum EstadoViagem: Equatable {
    case semViagem
    case antes(diasFaltando: Int)
    case durante(dia: Int, de: Int)
    case encerrada
}

/// Primeira e última data de calendário dos dias vivos do ciclo. Não depende
/// de fuso: o dia é data pura (`docs/fuso-horario.md`).
private nonisolated func intervalo(_ ciclo: CicloSoftex) -> (ini: DiaCivil, fim: DiaCivil)? {
    let datas = (ciclo.dias ?? []).filter { $0.deletadoEm == nil }.map(\.diaCivil)
    guard let ini = datas.min(), let fim = datas.max() else { return nil }
    return (ini, fim)
}

/// Os dias de `ini` a `fim` com o gasto de cada um, e o estado da viagem em
/// relação a `hoje`. Conta comum aos dois `init` do `ResumoViagem`.
private nonisolated func diasEEstado(ini: DiaCivil, fim: DiaCivil, hoje: DiaCivil, diaria: Decimal,
                                     gastoDoDia: (DiaCivil) -> Decimal) -> ([DiaResumo], EstadoViagem) {
    let lista = ini.ate(fim).map { dia in
        DiaResumo(id: dia, data: dia, gasto: gastoDoDia(dia), diaria: diaria,
                  ehHoje: dia == hoje, futuro: dia > hoje)
    }
    let estado: EstadoViagem
    if hoje < ini {
        estado = .antes(diasFaltando: hoje.dias(ate: ini))
    } else if hoje > fim {
        estado = .encerrada
    } else {
        estado = .durante(dia: ini.dias(ate: hoje) + 1, de: lista.count)
    }
    return (lista, estado)
}

nonisolated struct ResumoViagem {
    let estado: EstadoViagem
    let dias: [DiaResumo]
    let diaria: Decimal
    let total: Decimal
    let gastoTotal: Decimal
    let gastoHoje: Decimal
    /// IDs dos gastos vivos sem comprovante. As telas só precisam da contagem;
    /// guardar o ID em vez do `@Model` deixa o resumo pronto para virar valor.
    let semComprovante: [UUID]
    let diasEstourados: Int

    var livreHoje: Decimal { diaria - gastoHoje }

    /// `hoje` é o instante de agora; o `calendario` (o fuso de quem chama,
    /// sem padrão) só serve para achar a data de hoje. Os dias da viagem são
    /// datas de calendário e não passam por fuso nenhum.
    init(ciclo: CicloSoftex?, hoje: Date, calendario: Calendar) {
        guard let ciclo, let (ini, fim) = intervalo(ciclo) else {
            estado = .semViagem; dias = []; diaria = 0; total = 0
            gastoTotal = 0; gastoHoje = 0; semComprovante = []; diasEstourados = 0
            return
        }
        let hojeDia = DiaCivil(instante: hoje, fuso: calendario.timeZone)
        let diariaCiclo = ciclo.diaria

        // Gastos válidos agrupados pelo dia do DiaSoftex a que pertencem.
        var porDia: [DiaCivil: [GastosDia]] = [:]
        for dia in ciclo.dias ?? [] where dia.deletadoEm == nil {
            let validos = dia.gastos.filter { $0.deletadoEm == nil }
            porDia[dia.diaCivil, default: []] += validos
        }

        let (lista, estadoCalculado) = diasEEstado(ini: ini, fim: fim, hoje: hojeDia, diaria: diariaCiclo) { dia in
            (porDia[dia] ?? []).reduce(Decimal(0)) { soma, gasto in soma + gasto.valor }
        }
        estado = estadoCalculado
        dias = lista
        diaria = diariaCiclo
        total = ciclo.valor_total
        gastoTotal = lista.reduce(0) { $0 + $1.gasto }
        gastoHoje = lista.first(where: \.ehHoje)?.gasto ?? 0
        diasEstourados = lista.filter(\.estourou).count
        // Mesma regra de Todos os gastos e Fechar viagem (remoção pendente conta).
        semComprovante = porDia.keys.sorted().flatMap { porDia[$0] ?? [] }
            .filter { !temComprovanteValido($0) }
            .map(\.id)
    }

    /// O mesmo resumo montado do valor imutável do observador. Nenhuma linha
    /// aqui toca no SwiftData: é o cálculo barato que a tela pode repetir quando
    /// o relógio muda, sem reabrir os relacionamentos da viagem.
    init(observada viagem: ViagemObservada?, hoje: Date, calendario: Calendar) {
        guard let viagem, !viagem.dias.isEmpty else {
            estado = .semViagem; dias = []; diaria = 0; total = 0
            gastoTotal = 0; gastoHoje = 0; semComprovante = []; diasEstourados = 0
            return
        }
        let datas = viagem.dias.map(\.data)
        guard let ini = datas.min(), let fim = datas.max() else {
            estado = .semViagem; dias = []; diaria = 0; total = 0
            gastoTotal = 0; gastoHoje = 0; semComprovante = []; diasEstourados = 0
            return
        }

        let hojeDia = DiaCivil(instante: hoje, fuso: calendario.timeZone)
        var porDia: [DiaCivil: [GastoObservado]] = [:]
        for dia in viagem.dias {
            porDia[dia.data, default: []] += dia.gastos
        }

        let (lista, estadoCalculado) = diasEEstado(ini: ini, fim: fim, hoje: hojeDia, diaria: viagem.diaria) { dia in
            (porDia[dia] ?? []).reduce(Decimal(0)) { soma, gasto in soma + gasto.valor }
        }
        estado = estadoCalculado
        dias = lista
        diaria = viagem.diaria
        total = viagem.valorTotal
        gastoTotal = lista.reduce(0) { $0 + $1.gasto }
        gastoHoje = lista.first(where: \.ehHoje)?.gasto ?? 0
        diasEstourados = lista.filter(\.estourou).count
        semComprovante = viagem.dias.flatMap(\.gastos)
            .filter { !$0.comprovanteValido }
            .map(\.id)
    }
}

/// Primeiro e último dia declarados no `periodo` ("dd/MM - dd/MM"), no ano
/// em que o ciclo foi criado. O `calendario` (fuso de quem chama, sem padrão)
/// só lê o ano do `criadoEm`, que é um instante; os dias não passam por fuso.
/// Diferente de `intervaloViagem`, não usa os dias baixados: a comparação
/// precisa saber quantos dias a viagem declara para reconhecer uma cópia
/// local incompleta.
nonisolated func intervaloDeclaradoViagem(_ ciclo: CicloSoftex, calendario: Calendar) -> (ini: DiaCivil, fim: DiaCivil)? {
    let partes = ciclo.periodo.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespaces) }
    guard partes.count == 2 else { return nil }
    let ano = DiaCivil(instante: ciclo.criadoEm, fuso: calendario.timeZone).ano
    func data(_ texto: String, ano: Int) -> DiaCivil? {
        let p = texto.split(separator: "/").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        return DiaCivil(ano: ano, mes: p[1], dia: p[0])
    }
    guard let ini = data(partes[0], ano: ano), var fim = data(partes[1], ano: ano) else { return nil }
    if fim < ini, let virada = data(partes[1], ano: ano + 1) { fim = virada }
    return (ini, fim)
}

/// Primeiro e último dia da viagem: pelos dias do ciclo; sem dias carregados,
/// pelo `periodo` declarado.
nonisolated func intervaloViagem(_ ciclo: CicloSoftex, calendario: Calendar) -> (ini: DiaCivil, fim: DiaCivil)? {
    if let dias = intervalo(ciclo) { return dias }
    return intervaloDeclaradoViagem(ciclo, calendario: calendario)
}

/// Ciclo que o início deve mostrar: o que contém hoje (em sobreposição, o que
/// começou primeiro, para a viagem em andamento não perder o lugar para uma
/// criada depois); senão o próximo futuro; senão o último encerrado.
/// Ciclo ainda sem dias locais (instalação nova) conta pelo `periodo`.
nonisolated func cicloDoInicio(_ ciclos: [CicloSoftex], hoje: Date, calendario: Calendar) -> CicloSoftex? {
    let h = DiaCivil(instante: hoje, fuso: calendario.timeZone)
    let comIntervalo = ciclos.compactMap { c in intervaloViagem(c, calendario: calendario).map { (c, $0.ini, $0.fim) } }

    if let atual = comIntervalo.filter({ $0.1 <= h && h <= $0.2 })
        .min(by: { comecouAntes($0.0, $0.1, que: $1.0, $1.1) }) {
        return atual.0
    }
    if let proximo = comIntervalo.filter({ $0.1 > h }).min(by: { $0.1 < $1.1 }) {
        return proximo.0
    }
    return comIntervalo.max(by: { $0.2 < $1.2 })?.0
}

/// Ordem da sobreposição: primeiro dia mais antigo; no empate, a criada antes.
nonisolated func comecouAntes(_ a: CicloSoftex, _ iniA: DiaCivil, que b: CicloSoftex, _ iniB: DiaCivil) -> Bool {
    iniA != iniB ? iniA < iniB : a.criadoEm < b.criadoEm
}

enum ValoresViagem {
    /// Diária = total / dias, arredondada a 2 casas (`.plain`). `dias <= 0` devolve 0.
    nonisolated static func diaria(total: Decimal, dias: Int) -> Decimal {
        guard dias > 0 else { return 0 }
        var bruto = total / Decimal(dias)
        var arredondado = Decimal()
        NSDecimalRound(&arredondado, &bruto, 2, .plain)
        return arredondado
    }

    nonisolated static func total(diaria: Decimal, dias: Int) -> Decimal {
        guard dias > 0 else { return 0 }
        return diaria * Decimal(dias)
    }
}

/// Código de 3 letras da cidade: sem acento, maiúsculas, ignorando ", UF".
nonisolated func codigoCidade(_ titulo: String) -> String {
    let cidade = titulo.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        .first.map(String.init) ?? ""
    let letras = cidade
        .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
        .filter { $0.isLetter }
        .uppercased()
    guard !letras.isEmpty else { return "---" }
    return String(letras.prefix(3))
}
