import SwiftUI

/// Tela 8: pergunta, uma vez, se a foto ou o arquivo (comprovante ou fatura
/// do cartão) pode ir para a leitura automática (Claude (Anthropic)). Exigência do
/// `AGENTS.md` (LGPD) e da §2.8 de docs/cartao-sem-open-finance.md.
struct ConsentimentoLeituraView: View {
    /// `true` = "Permitir leitura"; `false` = "Agora não, preencho eu".
    let aoResponder: (Bool) -> Void

    @ScaledMetric(relativeTo: .title2) private var ladoIcone: CGFloat = 48

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: "doc.text")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(Tema.marcaTexto)
                    .frame(width: ladoIcone, height: ladoIcone)
                    .background(Tema.marcaFundo, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
                    .accessibilityHidden(true)

                Text("Ler o comprovante ou a fatura para você?")
                    .font(.title.weight(.bold))
                    .foregroundStyle(Tema.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 28)
                    .accessibilityAddTraits(.isHeader)

                Text("A foto ou o arquivo vai para o Claude (Anthropic), uma IA que lê os dados.")
                    .padding(.top, Espaco.m)

                Text("Da fatura, só fica o que você confirmar.")
                    .padding(.top, Espaco.m)

                Text("Dá para mudar em Perfil e ajustes.")
                    .padding(.top, Espaco.m)
            }
            .font(.body)
            .foregroundStyle(Tema.textoFraco)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 72)
            .larguraLegivel()
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Espaco.p) {
                BotaoPrincipal("Permitir leitura") { aoResponder(true) }
                Button("Agora não, preencho eu") { aoResponder(false) }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Tema.textoFraco)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.bottom, Espaco.p)
            .larguraLegivel()
            .background(Tema.fundo)
        }
        .background(Tema.fundo.ignoresSafeArea())
    }
}

#Preview("Claro") { ConsentimentoLeituraView { _ in }.preferredColorScheme(.light) }
#Preview("Escuro") { ConsentimentoLeituraView { _ in }.preferredColorScheme(.dark) }
