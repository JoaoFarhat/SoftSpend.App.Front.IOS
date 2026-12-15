import Foundation
@testable import SoftSpend

/// Ajudantes **só dos testes** para montar dias a partir de instantes.
///
/// O app não tem nada disso: lá o dia é `DiaCivil` e todo fuso é passado
/// explicitamente (`docs/fuso-horario.md`). Os testes antigos montam as datas
/// com `.now`/`Calendar.current`; para eles a conversão usa o fuso do próprio
/// aparelho de teste, o mesmo em que as datas foram montadas. Teste com
/// calendário de fuso fixo usa a versão com `fuso:`.
extension DiaSoftex {
    /// Dia da data em que `data` cai no fuso atual do aparelho de teste.
    convenience init(id: UUID = UUID(), clientId: String = UUID().uuidString,
                     data: Date, saldo: Decimal, gastos: [GastosDia] = []) {
        self.init(id: id, clientId: clientId, data: data, fuso: TimeZone.current,
                  saldo: saldo, gastos: gastos)
    }

    /// Dia da data em que `data` cai no `fuso`.
    convenience init(id: UUID = UUID(), clientId: String = UUID().uuidString,
                     data: Date, fuso: TimeZone, saldo: Decimal, gastos: [GastosDia] = []) {
        self.init(id: id, clientId: clientId, dia: DiaCivil(instante: data, fuso: fuso),
                  saldo: saldo, gastos: gastos)
    }
}

extension DiaLoteRequest {
    /// Pedido do dia em que `data` cai no fuso atual do aparelho de teste.
    init(clientId: String?, data: Date) {
        self.init(clientId: clientId, dia: DiaCivil(instante: data, fuso: TimeZone.current))
    }
}

extension CiclosViewModel {
    /// Cria a viagem com as datas em que `startDate` e `endDate` caem no fuso
    /// atual do aparelho de teste (o que a tela faz com o fuso do aparelho).
    func createNewCiclo(startDate: Date, endDate: Date, totalValue: Decimal, titulo: String, moeda: String = "BRL") async throws {
        try await createNewCiclo(inicio: DiaCivil(instante: startDate, fuso: TimeZone.current),
                                 fim: DiaCivil(instante: endDate, fuso: TimeZone.current),
                                 totalValue: totalValue, titulo: titulo, moeda: moeda)
    }
}

extension DiaCivil {
    /// `"yyyy-MM-dd"` que o teste sabe ser válido.
    static func de(_ texto: String) -> DiaCivil {
        guard let dia = DiaCivil(texto: texto) else { fatalError("data inválida no teste: \(texto)") }
        return dia
    }
}
