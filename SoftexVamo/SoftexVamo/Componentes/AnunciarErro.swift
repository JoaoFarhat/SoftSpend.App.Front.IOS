import SwiftUI

/// Decide se a frase de erro deve ser falada pelo VoiceOver: frase não vazia com texto ou tentativa nova.
nonisolated func deveAnunciar(
    anterior: (texto: String?, tentativa: Int),
    atual: (texto: String?, tentativa: Int)
) -> Bool {
    guard let texto = atual.texto, !texto.isEmpty else { return false }
    return atual.texto != anterior.texto || atual.tentativa != anterior.tentativa
}

private struct ErroComTentativa: Equatable {
    let texto: String?
    let tentativa: Int
}

private struct ModificadorAnunciarErro: ViewModifier {
    let texto: String?
    let tentativa: Int

    func body(content: Content) -> some View {
        content
            .onChange(of: ErroComTentativa(texto: texto, tentativa: tentativa)) { anterior, atual in
                if deveAnunciar(
                    anterior: (texto: anterior.texto, tentativa: anterior.tentativa),
                    atual: (texto: atual.texto, tentativa: atual.tentativa)
                ), let texto = atual.texto {
                    AccessibilityNotification.Announcement(texto).post()
                }
            }
    }
}

extension View {
    /// Fala a frase pelo VoiceOver quando o erro muda para um texto novo e não vazio ou a tentativa muda.
    /// Aplique numa view que permanece na tela; o texto de erro em si pode aparecer e sumir.
    func anunciarErro(_ texto: String?, tentativa: Int) -> some View {
        modifier(ModificadorAnunciarErro(texto: texto, tentativa: tentativa))
    }
}
