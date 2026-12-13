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

    /// Cartões que já chegaram pela ação. Injetável para o preview/testes.
    var carregarCartoes: () -> [CartaoApplePay] = {
        guard let userId = AuthService.shared.currentUser?.id ?? UsuarioSalvo.id() else { return [] }
        return CartoesApplePay.shared.ler(userId: userId)
    }

    @State private var resumo = ResumoAutomacaoApplePay(cartoes: [])
    /// "Gerenciar configuração" mostra o tutorial de novo.
    @State private var mostrandoTutorial = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if resumo.configurada && !mostrandoTutorial {
                    painel
                } else {
                    tutorial
                }
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.bottom, Espaco.g + 8)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Apple Pay")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { resumo = ResumoAutomacaoApplePay(cartoes: carregarCartoes()) }
    }

    // MARK: Painel (já chegou compra pela automação)

    @ViewBuilder private var painel: some View {
        grupo {
            HStack(spacing: Espaco.m) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Tema.marcaTexto)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automação Apple Pay")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Tema.texto)
                    Text("Configurada")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Tema.marcaTexto)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .accessibilityElement(children: .combine)
            divisoria
            linhaInfo("Cartões", resumo.textoCartoes)
            divisoria
            linhaInfo("Última compra identificada",
                      resumo.ultimaCompra?.formatted(date: .abbreviated, time: .shortened) ?? "—")
        }
        .padding(.top, Espaco.p)

        Text("Ligue ou desligue cartões em **Perfil → Cartões do Apple Pay**.")
            .font(.footnote)
            .foregroundStyle(Tema.textoFraco)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Espaco.p)
            .padding(.top, Espaco.m)

        BotaoPrincipal("Gerenciar configuração") {
            withAnimation { mostrandoTutorial = true }
        }
        .padding(.top, Espaco.g)
    }

    private func linhaInfo(_ titulo: String, _ valor: String) -> some View {
        HStack {
            Text(titulo).foregroundStyle(Tema.textoFraco)
            Spacer(minLength: Espaco.m)
            Text(valor).foregroundStyle(Tema.texto).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m)
        .accessibilityElement(children: .combine)
    }

    // MARK: Tutorial

    /// Atalho "Registrar gasto" pronto, com a automação da Carteira (iOS 27).
    static let atalhoPronto = URL(string: "https://www.icloud.com/shortcuts/adb9fe177e5e41ac810c807f33ad8947")!

    @ViewBuilder private var tutorial: some View {
        Text("Pague com Apple Pay e o gasto aparece sozinho.")
            .font(.body)
            .foregroundStyle(Tema.textoFraco)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Espaco.p)
            .padding(.top, Espaco.p)

        if #available(iOS 27, *) {
            // Atalho pronto (com a automação dentro): só falta escolher os cartões.
            BotaoPrincipal("Adicionar atalho pronto") {
                abrirURL(Self.atalhoPronto)
            }
            .padding(.top, Espaco.g)

            secao("Como ligar")
            VStack(spacing: Espaco.p) {
                passo(1, "Toque em **Adicionar atalho**", "No Atalhos, na tela do **Registrar gasto**.")
                passoCartoes(2, onde: "Abra o atalho e toque no cartão em **Quando … for aproximado**.")
                passo(3, "Toque em **‹** para salvar", "Teste pagando com Apple Pay. O ▶ do Atalhos não tem compra e mostra erro.")
            }

            DisclosureGroup("Prefere montar à mão?") {
                VStack(spacing: Espaco.p) {
                    passo(1, "No Atalhos, toque no **X** e em **Editar**", "Ele abre em **Descrever um atalho**. Não escreva nada.")
                    passo(2, "Toque em **Automação**", "Desça até **Carteira** e escolha **Quando cartão for aproximado**.")
                    passoCartoes(3, onde: "Toque em **Qualquer Cartão** e marque só os que quer acompanhar no SoftSpend.")
                    passo(4, "Toque na seta **⌄** e deixe **Automação** ligado", "Não quer aviso? Deixe **Notificar** desligado.")
                    passo(5, "Em **Buscar**, escolha **Registrar gasto**", "É a ação do SoftSpend.")
                    passoCampos(6, titulo: "Em cada campo: **Selecionar Variável → Entrada do Atalho**. Toque nela, troque o **Tipo** para a compra e escolha:",
                                linhas: [("Valor", "Valor"), ("Estabelecimento", "Comerciante"), ("Cartão", "Cartão ou Tíquete")])
                    passo(7, "Toque em **‹** para salvar")
                }
                .padding(.top, Espaco.m)
            }
            .font(.subheadline.weight(.medium))
            .tint(Tema.marcaTexto)
            .padding(.horizontal, Espaco.p)
            .padding(.top, Espaco.g)
        } else {
            BotaoPrincipal("Configurar no app Atalhos") {
                if let atalhos = URL(string: "shortcuts://") { abrirURL(atalhos) }
            }
            .padding(.top, Espaco.g)

            secao("Como ligar")
            VStack(spacing: Espaco.p) {
                passo(1, "Toque em **Automação** e depois em **+**")
                passo(2, "Escolha **Carteira**", "Ou **Transação**, em versões antigas.")
                passoCartoes(3, onde: nil)
                passo(4, "Marque **Executar imediatamente**", "Depois, toque em **Seguinte**.")
                passo(5, "Toque em **Criar novo atalho**", "Busque **Registrar gasto**, do SoftSpend.")
                passoCampos(6)
                passo(7, "Toque em **OK**", "Teste pagando com Apple Pay. O ▶ do Atalhos não tem compra e mostra erro.")
            }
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

    /// Passo 3 em destaque: é a escolha que decide o que entra no app.
    private func passoCartoes(_ n: Int, onde: LocalizedStringKey?) -> some View {
        HStack(alignment: .top, spacing: Espaco.m) {
            numero(n, destaque: true)
            VStack(alignment: .leading, spacing: 6) {
                Label("Escolha os cartões", systemImage: "creditcard.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Tema.texto)
                if let onde {
                    Text(onde)
                        .font(.subheadline)
                        .foregroundStyle(Tema.texto)
                }
                Text("Selecione os cartões que deseja acompanhar no SoftSpend. As compras realizadas com eles poderão gerar registros automáticos.")
                    .font(.subheadline)
                    .foregroundStyle(onde == nil ? Tema.texto : Tema.textoFraco)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m + 2)
        .background(Tema.marcaFundo, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Raio.lista, style: .continuous)
                .strokeBorder(Tema.marcaTexto.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    /// Passo 6: tabelinha "Campo do atalho → Entrada".
    private func passoCampos(_ n: Int, titulo: LocalizedStringKey = "Preencha os campos com a **Entrada do Atalho**",
                             linhas: [(String, String)] = [("Valor", "Valor"), ("Estabelecimento", "Estabelecimento"), ("Cartão", "Cartão ou passe")]) -> some View {
        grupo {
            HStack(alignment: .top, spacing: Espaco.m) {
                numero(n)
                VStack(alignment: .leading, spacing: 8) {
                    Text(titulo)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Tema.texto)
                    Grid(alignment: .leading, horizontalSpacing: Espaco.m, verticalSpacing: 6) {
                        GridRow {
                            Text("Campo do atalho")
                            Text("Entrada")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Tema.textoFraco)
                        ForEach(linhas, id: \.0) { campo, entrada in
                            GridRow {
                                Text(campo).foregroundStyle(Tema.texto)
                                Text(entrada).fontWeight(.semibold).foregroundStyle(Tema.texto)
                            }
                            .font(.subheadline)
                        }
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

    private func numero(_ n: Int, destaque: Bool = false) -> some View {
        Text("\(n)")
            .font(.footnote.weight(.bold))
            .foregroundStyle(destaque ? Tema.superficie : Tema.marcaTexto)
            .frame(width: 22, height: 22)
            .background(destaque ? Tema.marcaTexto : Tema.marcaFundo, in: Circle())
            .accessibilityLabel("Passo \(n)")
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
    private func passo(_ n: Int, _ acao: LocalizedStringKey, _ detalhe: LocalizedStringKey? = nil) -> some View {
        grupo {
            HStack(alignment: .top, spacing: Espaco.m) {
                numero(n)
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

#Preview("Configurada") {
    NavigationStack {
        ComoLigarApplePayView(carregarCartoes: {
            [CartaoApplePay(userId: "u", nome: "Nubank", ligado: true, vistoEm: .now)]
        })
    }
}

#Preview("Escuro") {
    NavigationStack {
        ComoLigarApplePayView()
    }
    .preferredColorScheme(.dark)
}
