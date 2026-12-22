import Testing
@testable import SoftSpend

struct AvisoNotificacoesDesligadasTests {
    nonisolated struct Caso: Sendable {
        let permissao: PermissaoDeLembrete
        let avisosAtivos: Bool
        let lembreteAtivo: Bool
        let esperado: Bool
    }

    nonisolated static let casos: [Caso] = [
        Caso(permissao: .negada, avisosAtivos: true, lembreteAtivo: true, esperado: true),
        Caso(permissao: .negada, avisosAtivos: true, lembreteAtivo: false, esperado: true),
        Caso(permissao: .negada, avisosAtivos: false, lembreteAtivo: true, esperado: true),
        Caso(permissao: .negada, avisosAtivos: false, lembreteAtivo: false, esperado: false),
        Caso(permissao: .naoPerguntada, avisosAtivos: true, lembreteAtivo: true, esperado: false),
        Caso(permissao: .naoPerguntada, avisosAtivos: true, lembreteAtivo: false, esperado: false),
        Caso(permissao: .naoPerguntada, avisosAtivos: false, lembreteAtivo: true, esperado: false),
        Caso(permissao: .naoPerguntada, avisosAtivos: false, lembreteAtivo: false, esperado: false),
        Caso(permissao: .permitida, avisosAtivos: true, lembreteAtivo: true, esperado: false),
        Caso(permissao: .permitida, avisosAtivos: true, lembreteAtivo: false, esperado: false),
        Caso(permissao: .permitida, avisosAtivos: false, lembreteAtivo: true, esperado: false),
        Caso(permissao: .permitida, avisosAtivos: false, lembreteAtivo: false, esperado: false),
    ]

    @Test(arguments: casos)
    func mostrarSoComPermissaoNegadaEUmaChaveLigada(_ caso: Caso) {
        #expect(AvisoNotificacoesDesligadas.mostrar(permissao: caso.permissao,
                                                    avisosAtivos: caso.avisosAtivos,
                                                    lembreteAtivo: caso.lembreteAtivo) == caso.esperado)
    }
}
