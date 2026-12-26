import Foundation
@testable import SoftSpend

/// Armazém dos marcadores de exclusão só em memória: o `AuthService` dos
/// testes nunca lê nem grava os marcadores de verdade do aparelho
/// (`UserDefaults.standard`), e um logout de teste não executa a limpeza de
/// uma conta excluída de verdade.
final class ArmazemDeMarcadoresEmMemoria: ArmazemDeMarcadores {
    var valor: Any?

    init(_ valor: Any? = nil) { self.valor = valor }

    func ler() -> Any? { valor }
    func gravar(_ valor: Any?) { self.valor = valor }
}

extension LimpezasDeContaPendentes {
    /// Marcadores novos e vazios, em memória.
    static func emMemoria(
        _ armazem: ArmazemDeMarcadoresEmMemoria = ArmazemDeMarcadoresEmMemoria(),
        ilegivel: ArmazemDeMarcadoresEmMemoria = ArmazemDeMarcadoresEmMemoria(),
        agora: @escaping () -> Date = { Date() }
    ) -> LimpezasDeContaPendentes {
        LimpezasDeContaPendentes(armazem: armazem, armazemIlegivel: ilegivel, agora: agora)
    }
}

extension AuthService {
    /// `AuthService` de teste com marcadores em memória. O logout de teste
    /// não toca nos lembretes e avisos agendados de verdade no simulador
    /// (`apagarLembretes` e `apagarAvisosDeDiaria` vazios;
    /// `LembreteFimDoDiaAgendaTests` liga a central falsa), nos relatórios do
    /// temporário (`apagarRelatoriosExportados` vazio), no consentimento real
    /// de leitura (`apagarConsentimentosDeLeitura` vazio) nem nas cotações
    /// lembradas de verdade (`apagarCotacoes` vazio).
    static func deTeste(
        limpezas: LimpezasDeContaPendentes = .emMemoria(),
        relogio: @escaping () -> Int64 = RelogioMonotonico.agoraMs
    ) -> AuthService {
        let service = AuthService(limpezasPendentes: limpezas, relogio: relogio)
        service.apagarLembretes = {}
        service.apagarAvisosDeDiaria = {}
        service.apagarRelatoriosExportados = {}
        service.apagarConsentimentosDeLeitura = {}
        service.apagarCotacoes = {}
        return service
    }
}
