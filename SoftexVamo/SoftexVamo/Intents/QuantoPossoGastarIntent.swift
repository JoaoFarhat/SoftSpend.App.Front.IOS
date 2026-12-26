import AppIntents
import Foundation

nonisolated struct QuantoPossoGastarIntent: AppIntent {
    static let title: LocalizedStringResource = "Quanto posso gastar hoje"
    static let openAppWhenRun = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let texto = RespostaQuantoPosso.texto(
            conteudo: PainelHoje.conteudoDoWidget(de: PainelHojeApp.userDefaults),
            userIdAtual: UsuarioSalvo.id(),
            agora: Date(),
            calendario: DiaDoCalendario.calendarioDoAparelho()
        )
        return .result(dialog: IntentDialog(stringLiteral: texto))
    }
}
