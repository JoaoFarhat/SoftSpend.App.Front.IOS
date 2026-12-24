import Foundation

/// Um dia da viagem, já com os valores derivados para as barras.
nonisolated struct DiaResumo: Identifiable {
    /// A data de calendário do dia (`docs/fuso-horario.md`).
    let id: DiaCivil
    let data: DiaCivil
    /// Valor que conta contra a diária: a parte de "eu" nos gastos quando a
    /// viagem tem grupo; o valor inteiro quando não tem.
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

/// A viagem tem grupo quando há ao menos um participante válido além do dono.
/// `"eu"` é reservado e nunca entra na lista gravada; ids vazios são ignorados,
/// como no acerto.
private nonisolated func viagemTemGrupo(_ participantes: [Participante]?) -> Bool {
    (participantes ?? []).contains { !$0.id.isEmpty && $0.id != AcertoDaViagem.idDono }
}

/// A parte de "eu" em cada gasto da viagem com grupo, calculada pela mesma
/// validação do acerto. Gasto sem divisão continua inteiro para o dono. Gasto
/// cuja divisão não fecha fica de fora do dicionário e o chamador conta o
/// valor inteiro: é a leitura conservadora enquanto a divisão está a refazer.
private nonisolated func partesDoDono(participantes: [Participante]?, gastos: [AcertoDaViagem.Gasto]) -> [UUID: Decimal]? {
    guard let participantes, viagemTemGrupo(participantes), !gastos.isEmpty else { return nil }
    return AcertoDaViagem.montar(participantes: participantes, gastos: gastos).suaPartePorGasto
}

/// O valor que entra na diária: a parte do dono quando há grupo; o valor
/// inteiro fora dela (ou quando a divisão está a refazer).
private nonisolated func valorNaDiaria(id: UUID, valor: Decimal, partes: [UUID: Decimal]?) -> Decimal {
    guard let partes else { return valor }
    return partes[id] ?? valor
}

/// A parte do dono em cada gasto informado, já com a leitura conservadora da
/// diária: sem grupo, gasto sem divisão ou divisão que não fecha contam o
/// valor inteiro. A divisão ilegível chega aqui como `nil` e segue a regra do
/// gasto sem divisão. Quem chama passa só os gastos vivos; o dicionário tem
/// uma entrada por id.
nonisolated func parteDoDonoPorGasto(participantes: [Participante]?,
                                     gastos: [AcertoDaViagem.Gasto]) -> [UUID: Decimal] {
    let calculadas = partesDoDono(participantes: participantes, gastos: gastos)
    var resultado: [UUID: Decimal] = [:]
    resultado.reserveCapacity(gastos.count)
    for gasto in gastos {
        resultado[gasto.id] = valorNaDiaria(id: gasto.id, valor: gasto.valor, partes: calculadas)
    }
    return resultado
}

/// Quanto cada dia da viagem conta contra a diária: a parte de "eu" nos
/// gastos quando há grupo; o valor inteiro fora dela. Divisão ilegível ou a
/// refazer conta inteira, a leitura conservadora da regra 7. É a conta das
/// barras do Início no caminho do `@Model`, aberta para as outras telas que
/// mostram dia contra diária com o mesmo significado.
nonisolated func gastoNaDiariaPorDia(_ ciclo: CicloSoftex) -> [DiaCivil: Decimal] {
    var porDia: [DiaCivil: [GastosDia]] = [:]
    for dia in ciclo.dias ?? [] where dia.deletadoEm == nil {
        porDia[dia.diaCivil, default: []] += dia.gastos.filter { $0.deletadoEm == nil }
    }
    let gastosEmOrdem = porDia.keys.sorted().flatMap { porDia[$0] ?? [] }
    let partes = parteDoDonoPorGasto(participantes: ciclo.participantes, gastos: gastosEmOrdem.map {
        AcertoDaViagem.Gasto(id: $0.id, titulo: $0.titulo, valor: $0.valor, divisao: $0.divisao)
    })

    var naDiaria: [DiaCivil: Decimal] = [:]
    for (data, gastos) in porDia {
        naDiaria[data] = gastos.reduce(Decimal(0)) { soma, gasto in
            soma + (partes[gasto.id] ?? gasto.valor)
        }
    }
    return naDiaria
}

/// O saldo previsto no fim da viagem, já arredondado para o real inteiro
/// (`.plain`); `nil` fora das regras: sem dias, hoje fora do intervalo,
/// primeiro dia ou total não positivo.
///
/// A média é a dos dias fechados (antes de hoje; ausente vale zero). Hoje e os
/// dias que faltam entram pelo maior entre essa média e o que já está lançado
/// neles. Os dias são contínuos do primeiro ao último.
nonisolated func previsaoDoFim(dias: [(DiaCivil, Decimal)], total: Decimal, hoje: DiaCivil) -> Decimal? {
    guard total > 0 else { return nil }

    var porDia: [DiaCivil: Decimal] = [:]
    for (data, gasto) in dias { porDia[data, default: 0] += gasto }

    guard let primeiro = porDia.keys.min(), let ultimo = porDia.keys.max(),
          hoje > primeiro, hoje <= ultimo else { return nil }

    let diasFechados = primeiro.dias(ate: hoje)
    var gastoFechado = Decimal(0)
    var cursor = primeiro
    for _ in 0..<diasFechados {
        gastoFechado += porDia[cursor] ?? 0
        cursor = cursor.somando(dias: 1)
    }

    // A conta exata evita arredondar a média antes do saldo final: x > média
    // equivale a x * diasFechados > gastoFechado, e o denominador entra só na
    // divisão já arredondada para o real inteiro.
    var gastoAcimaDaMedia = Decimal(0)
    var diasPelaMedia = 0
    let fechadosDecimal = Decimal(diasFechados)
    cursor = hoje
    while cursor <= ultimo {
        let gasto = porDia[cursor] ?? 0
        if gasto * fechadosDecimal > gastoFechado {
            gastoAcimaDaMedia += gasto
        } else {
            diasPelaMedia += 1
        }
        cursor = cursor.somando(dias: 1)
    }

    let saldoVezesDiasFechados = (total - gastoFechado - gastoAcimaDaMedia) * fechadosDecimal
        - gastoFechado * Decimal(diasPelaMedia)
    var bruto = saldoVezesDiasFechados / fechadosDecimal
    var inteiro = Decimal()
    NSDecimalRound(&inteiro, &bruto, 0, .plain)
    return inteiro
}

/// A frase da previsão no Início: sobra, falta ou o total certinho.
nonisolated func frasePrevisao(_ saldo: Decimal) -> String {
    var bruto = saldo
    var inteiro = Decimal()
    NSDecimalRound(&inteiro, &bruto, 0, .plain)
    if inteiro > 0 {
        return "No ritmo atual, você termina com \(formatarBRLCurto(inteiro)) sobrando."
    }
    if inteiro < 0 {
        return "No ritmo atual, você passa \(formatarBRLCurto(-inteiro)) do total."
    }
    return "No ritmo atual, você gasta o total certinho."
}

/// A cor da frase da previsão, como valor de domínio: a tela traduz para o
/// token do tema e o teste não precisa comparar `Color`.
nonisolated enum CorDaPrevisao: Equatable, Sendable {
    case normal
    case estouro
}

/// Texto e cor da previsão no cartão, juntos para a frase não sumir nem
/// ficar sem o vermelho do saldo negativo por uma edição da tela.
nonisolated struct TextoDaPrevisao: Equatable, Sendable {
    let texto: String
    let cor: CorDaPrevisao
}

nonisolated func textoDaPrevisao(_ saldo: Decimal) -> TextoDaPrevisao {
    TextoDaPrevisao(texto: frasePrevisao(saldo), cor: saldo < 0 ? .estouro : .normal)
}

nonisolated struct ResumoViagem {
    let estado: EstadoViagem
    let dias: [DiaResumo]
    let diaria: Decimal
    let total: Decimal
    /// Soma integral dos gastos vivos. Também em viagem com grupo: o total da
    /// viagem e o relatório seguem com o valor inteiro (regra 7 da divisão).
    let gastoTotal: Decimal
    /// Saldo previsto no fim pela `previsaoDoFim`; `nil` fora das regras dela.
    let saldoPrevisto: Decimal?
    /// O que hoje conta contra a diária (a parte de "eu" quando há grupo).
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
            gastoTotal = 0; saldoPrevisto = nil; gastoHoje = 0; semComprovante = []; diasEstourados = 0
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
        let gastosEmOrdem = porDia.keys.sorted().flatMap { porDia[$0] ?? [] }
        let naDiariaPorDia = gastoNaDiariaPorDia(ciclo)
        var integralPorDia: [DiaCivil: Decimal] = [:]
        for (data, gastos) in porDia {
            integralPorDia[data] = gastos.reduce(Decimal(0)) { $0 + $1.valor }
        }

        let (lista, estadoCalculado) = diasEEstado(ini: ini, fim: fim, hoje: hojeDia, diaria: diariaCiclo) { dia in
            naDiariaPorDia[dia] ?? 0
        }
        estado = estadoCalculado
        dias = lista
        diaria = diariaCiclo
        total = ciclo.valor_total
        gastoTotal = lista.reduce(0) { $0 + (integralPorDia[$1.data] ?? 0) }
        saldoPrevisto = previsaoDoFim(dias: lista.map { ($0.data, $0.gasto) }, total: ciclo.valor_total, hoje: hojeDia)
        gastoHoje = lista.first(where: \.ehHoje)?.gasto ?? 0
        diasEstourados = lista.filter(\.estourou).count
        // Mesma regra de Todos os gastos e Fechar viagem (remoção pendente conta).
        semComprovante = gastosEmOrdem
            .filter { !temComprovanteValido($0) }
            .map(\.id)
    }

    /// O mesmo resumo montado do valor imutável do observador. Nenhuma linha
    /// aqui toca no SwiftData: é o cálculo barato que a tela pode repetir quando
    /// o relógio muda, sem reabrir os relacionamentos da viagem.
    init(observada viagem: ViagemObservada?, hoje: Date, calendario: Calendar) {
        guard let viagem, !viagem.dias.isEmpty else {
            estado = .semViagem; dias = []; diaria = 0; total = 0
            gastoTotal = 0; saldoPrevisto = nil; gastoHoje = 0; semComprovante = []; diasEstourados = 0
            return
        }
        let datas = viagem.dias.map(\.data)
        guard let ini = datas.min(), let fim = datas.max() else {
            estado = .semViagem; dias = []; diaria = 0; total = 0
            gastoTotal = 0; saldoPrevisto = nil; gastoHoje = 0; semComprovante = []; diasEstourados = 0
            return
        }

        let hojeDia = DiaCivil(instante: hoje, fuso: calendario.timeZone)
        var porDia: [DiaCivil: [GastoObservado]] = [:]
        for dia in viagem.dias {
            porDia[dia.data, default: []] += dia.gastos
        }
        let gastosEmOrdem = viagem.dias.flatMap(\.gastos)
        let partePorGasto = parteDoDonoPorGasto(participantes: viagem.participantes, gastos: gastosEmOrdem.map {
            AcertoDaViagem.Gasto(id: $0.id, titulo: $0.titulo, valor: $0.valor, divisao: $0.divisao)
        })
        var integralPorDia: [DiaCivil: Decimal] = [:]
        for (data, gastos) in porDia {
            integralPorDia[data] = gastos.reduce(Decimal(0)) { $0 + $1.valor }
        }

        let (lista, estadoCalculado) = diasEEstado(ini: ini, fim: fim, hoje: hojeDia, diaria: viagem.diaria) { dia in
            (porDia[dia] ?? []).reduce(Decimal(0)) { soma, gasto in
                soma + (partePorGasto[gasto.id] ?? gasto.valor)
            }
        }
        estado = estadoCalculado
        dias = lista
        diaria = viagem.diaria
        total = viagem.valorTotal
        gastoTotal = lista.reduce(0) { $0 + (integralPorDia[$1.data] ?? 0) }
        saldoPrevisto = previsaoDoFim(dias: lista.map { ($0.data, $0.gasto) }, total: viagem.valorTotal, hoje: hojeDia)
        gastoHoje = lista.first(where: \.ehHoje)?.gasto ?? 0
        diasEstourados = lista.filter(\.estourou).count
        semComprovante = gastosEmOrdem
            .filter { !$0.comprovanteValido }
            .map(\.id)
    }
}

/// Primeiro e último dia da viagem: pelos dias do ciclo; sem dias carregados,
/// pelo `periodo` ("dd/MM - dd/MM"). Como o `periodo` não guarda ano, ele é
/// escolhido entre o ano do `criadoEm` (lido no fuso do `calendario`) e os
/// vizinhos: fica o ano cuja ida está mais perto do dia da criação; no empate,
/// o mais novo. Os dias não passam por fuso.
nonisolated func intervaloViagem(_ ciclo: CicloSoftex, calendario: Calendar) -> (ini: DiaCivil, fim: DiaCivil)? {
    if let dias = intervalo(ciclo) { return dias }

    let partes = ciclo.periodo.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespaces) }
    guard partes.count == 2 else { return nil }
    func diaEMes(_ texto: String) -> (dia: Int, mes: Int)? {
        let p = texto.split(separator: "/").compactMap { Int($0) }
        guard p.count == 2 else { return nil }
        return (p[0], p[1])
    }
    guard let ida = diaEMes(partes[0]), let volta = diaEMes(partes[1]) else { return nil }

    let criado = DiaCivil(instante: ciclo.criadoEm, fuso: calendario.timeZone)
    var melhor: (ano: Int, ini: DiaCivil, fim: DiaCivil, distancia: Int)?
    for ano in [criado.ano - 1, criado.ano, criado.ano + 1] {
        guard let ini = DiaCivil(ano: ano, mes: ida.mes, dia: ida.dia) else { continue }
        let voltaVemAntes = (volta.mes, volta.dia) < (ida.mes, ida.dia)
        let anoDaVolta = voltaVemAntes ? ano + 1 : ano
        guard let fim = DiaCivil(ano: anoDaVolta, mes: volta.mes, dia: volta.dia) else { continue }
        let distancia = abs(criado.dias(ate: ini))
        if let atual = melhor {
            if distancia < atual.distancia || (distancia == atual.distancia && ano > atual.ano) {
                melhor = (ano, ini, fim, distancia)
            }
        } else {
            melhor = (ano, ini, fim, distancia)
        }
    }
    guard let escolhido = melhor else { return nil }
    return (escolhido.ini, escolhido.fim)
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

/// Ordem da sobreposição para receber um gasto: a viagem que não é de
/// convidado vence; entre duas do mesmo papel, vale `comecouAntes`.
nonisolated func venceParaReceberGasto(_ a: CicloSoftex, _ iniA: DiaCivil,
                                       que b: CicloSoftex, _ iniB: DiaCivil) -> Bool {
    if a.ehConvidado != b.ehConvidado { return !a.ehConvidado }
    return comecouAntes(a, iniA, que: b, iniB)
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
