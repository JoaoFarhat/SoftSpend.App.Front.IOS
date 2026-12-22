import SwiftUI

/// Decide se a frase de erro deve ser falada pelo VoiceOver: só frase nova e não vazia.
nonisolated func deveAnunciar(anterior: String?, atual: String?) -> Bool {
    guard let atual, !atual.isEmpty else { return false }
    return atual != anterior
}

private struct ModificadorAnunciarErro: ViewModifier {
    let texto: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: texto) { anterior, atual in
                if deveAnunciar(anterior: anterior, atual: atual), let atual {
                    AccessibilityNotification.Announcement(atual).post()
                }
            }
    }
}

extension View {
    /// Fala a frase pelo VoiceOver quando o erro muda para um texto novo e não vazio.
    /// Aplique numa view que permanece na tela; o texto de erro em si pode aparecer e sumir.
    func anunciarErro(_ texto: String?) -> some View {
        modifier(ModificadorAnunciarErro(texto: texto))
    }
}
