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
    /// `AuthService` de teste com marcadores em memória.
    static func deTeste(
        limpezas: LimpezasDeContaPendentes = .emMemoria(),
        relogio: @escaping () -> Int64 = RelogioMonotonico.agoraMs
    ) -> AuthService {
        AuthService(limpezasPendentes: limpezas, relogio: relogio)
    }
}
