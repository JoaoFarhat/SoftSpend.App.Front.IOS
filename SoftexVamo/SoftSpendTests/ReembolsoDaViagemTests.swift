import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// "A reembolsar" somado no aparelho (`ReembolsoDaViagem`): só os gastos
/// vivos lançados pela pessoa logada e marcados "do próprio bolso", sempre
/// em reais.
@MainActor
struct ReembolsoDaViagemTests {
    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    struct GastoDeTeste {
        let valor: Decimal
        let lancadoPor: String?
        let backendId: Int?
        let quemPagou: QuemPagou?

        init(_ valor: Decimal, lancadoPor: String?, backendId: Int?, quemPagou: QuemPagou? = .proprio) {
            self.valor = valor
            self.lancadoPor = lancadoPor
            self.backendId = backendId
            self.quemPagou = quemPagou
        }
    }

    struct ViagemMontada {
        let container: ModelContainer
        let ctx: ModelContext
        let ciclo: CicloSoftex
    }

    /// Uma viagem compartilhada lida por `userId`, com um dia e os gastos já
    /// configurados. O `backendId` nil representa o gasto que ainda não subiu
    /// deste aparelho.
    func viagemCompartilhada(userId: String, papel: PapelNaViagem,
                             membros: [MembroDaViagem]? = nil,
                             gastos: [GastoDeTeste]) throws -> ViagemMontada {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: userId, valor_total: 300, gasto_total: 0,
                                periodo: "01/09 - 02/09", diaria: 150, titulo: "Lisboa", dias: [])
        ciclo.backendId = 77
        ciclo.papel = papel.rawValue
        if let membros {
            ciclo.membrosJSON = String(decoding: try JSONEncoder().encode(membros), as: UTF8.self)
        }
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 150)
        ctx.insert(dia)
        dia.ciclo = ciclo
        for gastoDeTeste in gastos {
            let gasto = GastosDia(valor: gastoDeTeste.valor, titulo: "Gasto", categoria: .OUTROS,
                                  dia: dia, backendId: gastoDeTeste.backendId)
            gasto.pagoPor = gastoDeTeste.quemPagou?.rawValue
            gasto.lancadoPor = gastoDeTeste.lancadoPor
            gasto.syncStatus = gastoDeTeste.backendId == nil ? .pending : .synced
            ctx.insert(gasto)
        }
        try ctx.save()
        return ViagemMontada(container: container, ctx: ctx, ciclo: ciclo)
    }

    // MARK: Conta pura

    @Test func somaSoOsGastosDoProprioBolso() {
        let itens: [ReembolsoDaViagem.Item] = [
            .init(valor: dec("55.10"), quemPagou: .proprio, apagado: false),
            .init(valor: dec("20.05"), quemPagou: .proprio, apagado: false),
            .init(valor: 100, quemPagou: .empresa, apagado: false),
            .init(valor: 200, quemPagou: .adiantamento, apagado: false),
            .init(valor: 300, quemPagou: nil, apagado: false),
        ]
        #expect(ReembolsoDaViagem.total(itens) == dec("75.15"))
    }

    @Test func ignoraGastoApagado() {
        let itens: [ReembolsoDaViagem.Item] = [
            .init(valor: 40, quemPagou: .proprio, apagado: false),
            .init(valor: 60, quemPagou: .proprio, apagado: true),
        ]
        #expect(ReembolsoDaViagem.total(itens) == 40)
    }

    @Test func semGastoDoProprioBolsoDaZero() {
        let itens: [ReembolsoDaViagem.Item] = [
            .init(valor: 100, quemPagou: .empresa, apagado: false),
            .init(valor: 200, quemPagou: .adiantamento, apagado: false),
            .init(valor: 300, quemPagou: nil, apagado: false),
        ]
        #expect(ReembolsoDaViagem.total(itens) == 0)
        #expect(ReembolsoDaViagem.total([]) == 0)
    }

    @Test func gastoDeOutraPessoaNaoSomaNemMostraALinha() {
        let soDoOutro: [ReembolsoDaViagem.Item] = [
            .init(valor: 20, quemPagou: .proprio, apagado: false, deOutraPessoa: true),
        ]
        #expect(ReembolsoDaViagem.total(soDoOutro) == 0)
        #expect(!ReembolsoDaViagem.temMarca(soDoOutro))
        #expect(QuemPagouNaTela.textoReembolso(soDoOutro) == nil)
    }

    // MARK: Viagem do banco

    /// Viagem com dois dias (o segundo apagado) e gastos de todo tipo,
    /// inclusive um em euros e um ainda não enviado.
    @Test func viagemUsaOValorEmReaisESoGastosVivos() throws {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: "u1", valor_total: 3000, gasto_total: 0,
                                periodo: "01/09 - 02/09", diaria: 1500, titulo: "Lisboa", dias: [])
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1500)
        ctx.insert(dia)
        dia.ciclo = ciclo
        let diaApagado = DiaSoftex(data: Calendar.current.startOfDay(for: .now).addingTimeInterval(86_400),
                                   saldo: 1500)
        ctx.insert(diaApagado)
        diaApagado.ciclo = ciclo
        diaApagado.deletadoEm = .now

        func gasto(_ valor: Decimal, _ marca: QuemPagou?, no dia: DiaSoftex, apagado: Bool = false) -> GastosDia {
            let g = GastosDia(valor: valor, titulo: "Gasto", categoria: .OUTROS, dia: dia)
            MudancaNoQuemPagou.definir(marca).aplicar(em: g)
            if apagado { g.deletadoEm = .now }
            ctx.insert(g)
            return g
        }

        // € 12,50 a 6,21 = R$ 77,63: conta o valor em reais, nunca os 12,50.
        let emEuros = gasto(dec("77.63"), .proprio, no: dia)
        emEuros.moedaOriginal = "EUR"
        emEuros.valorOriginal = dec("12.50")
        emEuros.cotacao = dec("6.21")
        _ = gasto(10, .proprio, no: dia)                    // não enviado (pending): conta
        _ = gasto(500, .proprio, no: dia, apagado: true)    // apagado: fora
        _ = gasto(700, .proprio, no: diaApagado)            // dia apagado: fora
        _ = gasto(100, .empresa, no: dia)
        _ = gasto(200, .adiantamento, no: dia)
        _ = gasto(300, nil, no: dia)
        try ctx.save()

        #expect(ReembolsoDaViagem.total(de: ciclo) == dec("87.63"))
    }

    @Test func viagemSemGastosDoProprioBolsoDaZero() throws {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: "u1", valor_total: 300, gasto_total: 0,
                                periodo: "01/09 - 01/09", diaria: 300, titulo: "Recife", dias: [])
        ctx.insert(ciclo)
        #expect(ReembolsoDaViagem.total(de: ciclo) == 0)

        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 300)
        ctx.insert(dia)
        dia.ciclo = ciclo
        for marca: QuemPagou? in [.empresa, .adiantamento, nil] {
            let g = GastosDia(valor: 50, titulo: "Táxi", categoria: .TRANSPORTE, dia: dia)
            MudancaNoQuemPagou.definir(marca).aplicar(em: g)
            ctx.insert(g)
        }
        try ctx.save()
        #expect(ReembolsoDaViagem.total(de: ciclo) == 0)
    }

    // MARK: Viagem compartilhada

    /// A mesma viagem nos dois aparelhos: cada pessoa soma só o que ela
    /// lançou como "Do próprio bolso".
    @Test func viagemCompartilhadaSomaSoOsMeusGastos() throws {
        let gastos = [
            GastoDeTeste(20, lancadoPor: "dono-1", backendId: 201),
            GastoDeTeste(5, lancadoPor: "conv-1", backendId: 202),
        ]
        let lidaPelaDona = try viagemCompartilhada(userId: "dono-1", papel: .dono, gastos: gastos)
        let lidaPeloConvidado = try viagemCompartilhada(userId: "conv-1", papel: .convidado, gastos: gastos)

        #expect(ReembolsoDaViagem.total(de: lidaPeloConvidado.ciclo) == 5)
        #expect(ReembolsoDaViagem.total(de: lidaPelaDona.ciclo) == 20)
    }

    @Test func soGastoDeOutraPessoaMarcadoNaoMostraALinha() throws {
        let montada = try viagemCompartilhada(
            userId: "conv-1", papel: .convidado,
            gastos: [GastoDeTeste(20, lancadoPor: "dono-1", backendId: 201)]
        )
        let itens = ReembolsoDaViagem.itens(de: montada.ciclo)

        #expect(ReembolsoDaViagem.total(itens) == 0)
        #expect(QuemPagouNaTela.textoReembolso(itens) == nil)
    }

    /// Gasto antigo, de antes do compartilhamento, vem sem `lancadoPor` (ou
    /// com ele vazio) e com `backendId`: é da dona; no aparelho do convidado
    /// não entra.
    @Test func gastoAntigoSemLancadoPorContaSoNaDona() throws {
        let gastos = [
            GastoDeTeste(12, lancadoPor: nil, backendId: 203),
            GastoDeTeste(8, lancadoPor: "", backendId: 204),
        ]
        let lidaPeloConvidado = try viagemCompartilhada(userId: "conv-1", papel: .convidado, gastos: gastos)
        let lidaPelaDona = try viagemCompartilhada(userId: "dono-1", papel: .dono, gastos: gastos)

        #expect(ReembolsoDaViagem.total(de: lidaPeloConvidado.ciclo) == 0)
        #expect(ReembolsoDaViagem.total(de: lidaPelaDona.ciclo) == 20)
    }

    /// O convidado já saiu (a viagem da dona ficou só com ela), mas o gasto
    /// continua com o `lancadoPor` dele — e continua fora da conta da dona.
    @Test func gastoDeConvidadoQueSaiuNaoContaNaDona() throws {
        let soADona = [MembroDaViagem(id: "dono-1", username: "ana", papel: "dono")]
        let montada = try viagemCompartilhada(
            userId: "dono-1", papel: .dono, membros: soADona,
            gastos: [GastoDeTeste(20, lancadoPor: "conv-1", backendId: 201)]
        )

        #expect(ReembolsoDaViagem.total(de: montada.ciclo) == 0)
    }
}
