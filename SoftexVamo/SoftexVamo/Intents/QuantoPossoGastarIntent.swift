import AppIntents
import Foundation

nonisolated struct QuantoPossoGastarIntent: AppIntent {
    static let title: LocalizedStringResource = "Quanto posso gastar hoje"
    static let openAppWhenRun = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let texto = RespostaQuantoPosso.texto(
            painel: PainelHoje.ler(de: PainelHojeApp.userDefaults),
            userIdAtual: UsuarioSalvo.id(),
            agora: Date()
        )
        return .result(dialog: IntentDialog(stringLiteral: texto))
    }
}
