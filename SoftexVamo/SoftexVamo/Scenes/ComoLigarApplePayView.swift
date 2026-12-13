//
//  ComoLigarApplePayView.swift
//  SoftexVamo
//
//  Tela "Como ligar o Apple Pay" (§1.6 de docs/cartao-sem-open-finance.md).
//  A automação não é criada pelo app — a Apple não permite; aqui só ensina.
//

import SwiftUI

struct ComoLigarApplePayView: View {
    @Environment(\.openURL) private var abrirURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Pague com Apple Pay e o gasto aparece sozinho.")
                    .font(.body)
                    .foregroundStyle(Tema.textoFraco)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Espaco.p)
                    .padding(.top, Espaco.p)

                BotaoPrincipal("Abrir o app Atalhos") {
                    if let atalhos = URL(string: "shortcuts://") { abrirURL(atalhos) }
                }
                .padding(.top, Espaco.g)

                secao("Como ligar")
                VStack(spacing: Espaco.p) {
                    // No iOS 27 a automação passou a ficar dentro do atalho.
                    if #available(iOS 27, *) {
                        grupo {
                            item("**iOS 27:** em vez do passo 1, crie um atalho e toque em **Editar → Automação**.")
                        }
                    }
                    passo(1, "Toque em **Automação** e depois em **+**")
                    passo(2, "Escolha **Carteira**", "Em versões antigas, se chama **Transação**.")
                    passo(3, "Marque os cartões", "Só os que entram no SoftSpend. **Qualquer cartão** grava todas as compras.")
                    passo(4, "Marque **Executar imediatamente** e toque em **Seguinte**", "Não quer aviso? Desligue **Notificar quando executar**.")
                    passo(5, "Toque em **Criar novo atalho**", "Busque **Registrar gasto**, do SoftSpend.")
                    passo(6, "Preencha os três campos", """
                    Em cada um, escolha **Entrada do Atalho**, toque nela e escolha:
                    Valor → **Valor**
                    Estabelecimento → **Estabelecimento**
                    Cartão → **Cartão ou passe**
                    """)
                    passo(7, "Toque em **OK**", "Para testar, pague com o Apple Pay. O botão ▶ do Atalhos não testa.")
                }

                secao("Bom saber")
                grupo {
                    item("Só compras com Apple Pay, em reais.")
                    divisoria
                    item("Pode atrasar, e alguns bancos não funcionam. Faltou? Lance à mão.")
                    divisoria
                    item("Ligue ou desligue cartões em **Perfil → Cartões do Apple Pay**.")
                }
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.bottom, Espaco.g + 8)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Apple Pay")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Partes (mesmo desenho de PerfilView)

    private func secao(_ titulo: String) -> some View {
        Text(titulo)
            .font(.title3.weight(.bold))
            .foregroundStyle(Tema.texto)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Espaco.p)
            .padding(.top, 28)
            .padding(.bottom, Espaco.m)
    }

    private func grupo<C: View>(@ViewBuilder _ conteudo: () -> C) -> some View {
        VStack(spacing: 0) { conteudo() }
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    private var divisoria: some View {
        Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
    }

    /// Um cartão por passo: a ação em destaque e, se precisar, o detalhe.
    private func passo(_ numero: Int, _ acao: LocalizedStringKey, _ detalhe: LocalizedStringKey? = nil) -> some View {
        grupo {
            HStack(alignment: .top, spacing: Espaco.m) {
                Text("\(numero)")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Tema.marcaTexto)
                    .frame(width: 22, height: 22)
                    .background(Tema.marcaFundo, in: Circle())
                    .accessibilityLabel("Passo \(numero)")
                VStack(alignment: .leading, spacing: 4) {
                    Text(acao)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Tema.texto)
                    if let detalhe {
                        Text(detalhe)
                            .font(.subheadline)
                            .foregroundStyle(Tema.textoFraco)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .accessibilityElement(children: .combine)
        }
    }

    private func item(_ texto: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: Espaco.m) {
            Image(systemName: "circle.fill")
                .font(.system(size: 5))
                .foregroundStyle(Tema.textoFraco)
                .padding(.top, 7)
                .accessibilityHidden(true)
            Text(texto)
                .font(.body)
                .foregroundStyle(Tema.texto)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m)
        .accessibilityElement(children: .combine)
    }
}

#Preview("Claro") {
    NavigationStack {
        ComoLigarApplePayView()
    }
    .preferredColorScheme(.light)
}

#Preview("Escuro") {
    NavigationStack {
        ComoLigarApplePayView()
    }
    .preferredColorScheme(.dark)
}
