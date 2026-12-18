import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Registro atrás de trava: as closures do observador são `@Sendable` e rodam
/// fora do MainActor.
private final class RegistroObservador: @unchecked Sendable {
    private let lock = NSLock()
    private var _mapeadas: [UUID] = []
    private var _mapeamentosNaMain = 0
    private var _publicacoes: [[ViagemObservada]] = []

    func mapeou(_ id: UUID) {
        lock.lock()
        _mapeadas.append(id)
        if Thread.isMainThread { _mapeamentosNaMain += 1 }
        lock.unlock()
    }

    func publicou(_ atualizacao: AtualizacaoViagens) {
        lock.lock()
        _publicacoes.append(atualizacao.viagens)
        lock.unlock()
    }

    func limpar() {
        lock.lock()
        _mapeadas = []
        _mapeamentosNaMain = 0
        _publicacoes = []
        lock.unlock()
    }

    var mapeadas: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return _mapeadas
    }

    var mapeamentosNaMain: Int {
        lock.lock()
        defer { lock.unlock() }
        return _mapeamentosNaMain
    }

    var publicacoes: [[ViagemObservada]] {
        lock.lock()
        defer { lock.unlock() }
        return _publicacoes
    }
}

/// O teto é folgado de propósito: a espera sai assim que a condição vale, mas na
/// suíte inteira a MainActor atende centenas de testes e a publicação leva
/// dezenas de segundos para chegar (com 2 s os testes falhavam so ali).
@MainActor
private func esperarAte(_ condicao: @escaping @Sendable () -> Bool,
                        teto: TimeInterval = 90) async -> Bool {
    let limite = Date().addingTimeInterval(teto)
    while Date() < limite {
        if condicao() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condicao()
}

/// Testes do observador incremental. O de desempenho é o espelho do Android:
/// com 50 viagens, um gasto novo remonta só a viagem dele — não o histórico.
@MainActor
struct ObservadorViagensTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
    }

    func d(_ s: String) -> Date {
        let p = s.split(separator: "/").map { Int($0)! }
        return cal.date(from: DateComponents(year: 2026, month: p[1], day: p[0], hour: 10))!
    }

    /// Ciclo com um dia por data entre `ini` e `fim` (mês 7 por padrão).
    func ciclo(titulo: String = "Cuiabá, MT", de ini: Int, ate fim: Int, mes: Int = 7,
               diaria: Decimal = 450, userId: String = "u") -> CicloSoftex {
        let c = CicloSoftex(userId: userId,
                            valor_total: diaria * Decimal(fim - ini + 1),
                            gasto_total: 0, periodo: "", diaria: diaria, titulo: titulo, dias: [])
        ctx.insert(c)
        for n in ini...fim {
            let dia = DiaSoftex(data: d("\(n)/\(mes)"), fuso: cal.timeZone, saldo: diaria)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }

    func primeiroDia(_ c: CicloSoftex) -> DiaSoftex {
        c.dias!.min(by: { $0.diaCivil < $1.diaCivil })!
    }

    @discardableResult
    func gasto(_ valor: Decimal, em dia: DiaSoftex) -> GastosDia {
        let g = GastosDia(valor: valor, titulo: "x", categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(g)
        return g
    }

    private func observador(registro: RegistroObservador) -> ObservadorViagens {
        ObservadorViagens(
            modelContainer: container,
            usuarioAtual: { "u" },
            publicar: { atualizacao in registro.publicou(atualizacao) },
            aoMapearViagem: { id in registro.mapeou(id) },
            atrasoDeCoalescencia: .milliseconds(1),
            calendario: cal
        )
    }

    @Test func leituraInicialMapeiaAsViagensForaDaMainActor() async throws {
        let a = ciclo(titulo: "A", de: 1, ate: 3)
        let b = ciclo(titulo: "B", de: 4, ate: 6)
        let c = ciclo(titulo: "C", de: 7, ate: 9)
        _ = ciclo(titulo: "Outra conta", de: 1, ate: 2, userId: "outro")
        try ctx.save()

        let registro = RegistroObservador()
        let obs = observador(registro: registro)
        obs.comecar()
        defer { obs.parar() }

        #expect(await esperarAte { registro.publicacoes.count >= 1 })
        let publicada = try #require(registro.publicacoes.first)
        #expect(Set(publicada.map(\.id)) == Set([a.id, b.id, c.id]))
        #expect(Set(registro.mapeadas) == Set([a.id, b.id, c.id]))
        #expect(registro.mapeamentosNaMain == 0)
        #expect(publicada.allSatisfy { $0.inicio != nil && $0.fim != nil })
    }

    @Test func releituraIgualNaoDesceParaATela() async throws {
        let viagem = ciclo(de: 1, ate: 3)
        try ctx.save()

        let registro = RegistroObservador()
        let obs = observador(registro: registro)
        obs.comecar()
        defer { obs.parar() }
        #expect(await esperarAte { registro.publicacoes.count >= 1 })
        registro.limpar()

        // `syncError` não entra no resumo: a viagem é relida (o save tocou
        // nela), mas o valor publicado fica igual e não invalida a tela.
        viagem.syncError = "falha antiga"
        try ctx.save()

        #expect(await esperarAte { registro.mapeadas.count == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(registro.publicacoes.isEmpty)
    }

    @Test func gastoNovoCom50ViagensRemontaSoAViagemDele() async throws {
        var viagens: [CicloSoftex] = []
        for n in 1...50 {
            viagens.append(ciclo(titulo: "V\(n)", de: 1, ate: 3, mes: n <= 12 ? n : 12))
        }
        try ctx.save()

        let registro = RegistroObservador()
        let obs = observador(registro: registro)
        obs.comecar()
        defer { obs.parar() }
        #expect(await esperarAte { registro.publicacoes.count >= 1 })
        #expect(registro.mapeadas.count == 50)
        registro.limpar()

        let alvo = viagens[24]
        let dia = primeiroDia(alvo)
        gasto(87, em: dia)
        alvo.gasto_total += 87
        try ctx.save()

        #expect(await esperarAte { registro.publicacoes.count >= 1 })
        #expect(registro.mapeadas == [alvo.id])
        #expect(registro.mapeamentosNaMain == 0)

        let publicada = try #require(registro.publicacoes.last)
        let resumo = try #require(publicada.first { $0.id == alvo.id })
        #expect(resumo.gastoTotal == 87)
        #expect(resumo.gastoTotalGravado == 87)
        #expect(publicada.count == 50)
    }

    @Test func apagarAViagemTiraSoElaDaLista() async throws {
        let apagada = ciclo(titulo: "Apagada", de: 1, ate: 3)
        let restante = ciclo(titulo: "Restante", de: 4, ate: 6)
        try ctx.save()

        let registro = RegistroObservador()
        let obs = observador(registro: registro)
        obs.comecar()
        defer { obs.parar() }
        #expect(await esperarAte { registro.publicacoes.count >= 1 })
        registro.limpar()

        apagada.deletadoEm = .now
        try ctx.save()

        #expect(await esperarAte { registro.publicacoes.count >= 1 })
        // A apagada nem chega a virar resumo; o importante é a outra não remontar.
        #expect(!registro.mapeadas.contains(restante.id))
        let publicada = try #require(registro.publicacoes.last)
        #expect(publicada.map(\.id) == [restante.id])
    }

    @Test func resumoMontadoDoObservadoBateComODoModelo() throws {
        let viagem = ciclo(de: 1, ate: 4)
        gasto(100, em: primeiroDia(viagem))
        try ctx.save()

        let observada = ViagemObservada(ciclo: viagem, calendario: cal)
        let doModelo = ResumoViagem(ciclo: viagem, hoje: d("02/07"), calendario: cal)
        let doObservado = ResumoViagem(observada: observada, hoje: d("02/07"), calendario: cal)

        #expect(doObservado.estado == doModelo.estado)
        #expect(doObservado.dias.map(\.data) == doModelo.dias.map(\.data))
        #expect(doObservado.dias.map(\.gasto) == doModelo.dias.map(\.gasto))
        #expect(doObservado.diaria == doModelo.diaria)
        #expect(doObservado.total == doModelo.total)
        #expect(doObservado.gastoTotal == doModelo.gastoTotal)
        #expect(doObservado.saldoPrevisto == doModelo.saldoPrevisto)
        #expect(doObservado.gastoHoje == doModelo.gastoHoje)
        #expect(doObservado.semComprovante == doModelo.semComprovante)
        #expect(doObservado.diasEstourados == doModelo.diasEstourados)
    }

    @Test func viagemDoInicioPrefereASobrepostaQueComecouAntes() {
        let maisAntiga = ViagemObservada(
            id: UUID(), titulo: "Antiga", valorTotal: 0, gastoTotalGravado: 0, gastoTotal: 0,
            criadoEm: d("01/07"), inicio: DiaCivil.de("2026-07-01"), fim: DiaCivil.de("2026-07-10")
        )
        let maisNova = ViagemObservada(
            id: UUID(), titulo: "Nova", valorTotal: 0, gastoTotalGravado: 0, gastoTotal: 0,
            criadoEm: d("02/07"), inicio: DiaCivil.de("2026-07-05"), fim: DiaCivil.de("2026-07-12")
        )

        #expect(viagemDoInicio([maisNova, maisAntiga], hoje: d("06/07"), calendario: cal)?.id == maisAntiga.id)
    }
}
