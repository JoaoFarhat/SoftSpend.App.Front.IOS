//
//  ConviteView.swift
//  SoftSpend
//
//  Viagem compartilhada: "Convidar" (o dono gera o código, na tela da
//  viagem) e "Entrar com código" (em Viagens). O estado e as frases ficam
//  em `ViewModels/ConviteDaViagem.swift`. O código só existe na memória da
//  tela aberta: não é gravado e não vai para log.
//

import SwiftUI
import SwiftData
import UIKit

// MARK: - Convidar

struct ConvidarView: View {
    let cicloId: UUID

    @Environment(\.modelContext) private var contexto
    @StateObject private var modelo = ConvidarViewModel()
    @State private var confirmarNovoCodigo = false
    @State private var copiado = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Espaco.g) {
                Text("Quem entrar com o código vê a viagem e pode lançar, editar e apagar gastos. Só você edita ou apaga a viagem.")
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
                    .fixedSize(horizontal: false, vertical: true)

                if let codigo = modelo.codigo {
                    cartaoDoCodigo(codigo)
                    acoes(codigo)
                } else if modelo.ocupado {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .padding(.vertical, 44)
                } else {
                    if modelo.cancelado {
                        Text(ConviteDaViagem.fraseConviteCancelado)
                            .font(.body)
                            .foregroundStyle(Tema.texto)
                    }
                    Text(ConviteDaViagem.fraseNovoCodigoCancela)
                        .font(.footnote)
                        .foregroundStyle(Tema.textoFraco)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(ConviteDaViagem.fraseNovoCodigoCancela)
                    BotaoPrincipal(ConviteDaViagem.rotuloGerarCodigo) {
                        Task { await modelo.gerar() }
                    }
                    .accessibilityLabel(ConviteDaViagem.rotuloGerarCodigo)
                }

                if let erro = modelo.erro {
                    Text(erro)
                        .font(.footnote)
                        .foregroundStyle(Tema.alertaTexto)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.top, Espaco.g)
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Convidar")
        .navigationBarTitleDisplayMode(.large)
        .task {
            modelo.abrir {
                try CiclosLocais.comIdOuErro(id: cicloId, em: contexto)
            }
        }
        .confirmationDialog("Gerar outro código?", isPresented: $confirmarNovoCodigo, titleVisibility: .visible) {
            Button("Gerar novo código") {
                Task { await modelo.gerar() }
            }
            Button("Voltar", role: .cancel) {}
        } message: {
            Text(ConviteDaViagem.fraseNovoCodigoCancela)
        }
    }

    private func cartaoDoCodigo(_ codigo: String) -> some View {
        VStack(spacing: Espaco.p) {
            Text(codigo)
                .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                .kerning(4)
                .foregroundStyle(Tema.texto)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                // Lido letra por letra pelo VoiceOver.
                .accessibilityLabel("Código " + codigo.map(String.init).joined(separator: " "))
            if let expira = modelo.expiraEm {
                Text("Vale até \(dataCurta(expira, fuso: DiaDoCalendario.fusoDoAparelho()))")
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
            } else {
                Text("Vale por 7 dias")
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
            }
        }
        .padding(.vertical, Espaco.g + 8)
        .frame(maxWidth: .infinity)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista + 4, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Raio.lista + 4, style: .continuous)
                .strokeBorder(Tema.marca, lineWidth: 1.5)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func acoes(_ codigo: String) -> some View {
        HStack(spacing: Espaco.p) {
            BotaoSecundario(copiado ? "Copiado" : "Copiar") {
                UIPasteboard.general.string = codigo
                copiado = true
            }
            ShareLink(item: ConviteDaViagem.textoParaCompartilhar(codigo)) {
                Text("Compartilhar")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Tema.sobreCor)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Tema.marcaBotao, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .disabled(modelo.ocupado)

        VStack(alignment: .leading, spacing: Espaco.p) {
            Button("Gerar outro código") { confirmarNovoCodigo = true }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Tema.marcaTexto)
            Text(ConviteDaViagem.fraseNovoCodigoCancela)
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
            Button("Cancelar convite", role: .destructive) {
                Task { await modelo.cancelar() }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.top, Espaco.p)
        }
        .disabled(modelo.ocupado)
        .padding(.top, Espaco.p)
    }
}

// MARK: - Entrar com código

struct EntrarComCodigoView: View {
    @EnvironmentObject private var viewModel: CiclosViewModel
    @Environment(\.abrirRota) private var abrirRota
    @StateObject private var modelo = EntrarComCodigoViewModel()
    @FocusState private var campoFocado: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Espaco.g) {
                Text("Digite o código de 8 caracteres que você recebeu de quem criou a viagem.")
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
                    .fixedSize(horizontal: false, vertical: true)

                TextField("Código", text: Binding(get: { modelo.codigo }, set: { modelo.editar($0) }))
                    .font(.system(.title, design: .monospaced).weight(.semibold))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.join)
                    .focused($campoFocado)
                    .onSubmit(entrar)
                    .padding(.horizontal, Espaco.g)
                    .frame(minHeight: 56)
                    .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
                    .accessibilityLabel("Código do convite")
                    .accessibilityHint("8 caracteres")

                if let erro = modelo.erro {
                    Text(erro)
                        .font(.footnote)
                        .foregroundStyle(Tema.alertaTexto)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if modelo.entrando {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else {
                    BotaoPrincipal("Entrar na viagem", acao: entrar)
                        .disabled(!modelo.podeEntrar)
                        .opacity(modelo.podeEntrar ? 1 : 0.5)
                }
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.top, Espaco.g)
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Entrar com código")
        .navigationBarTitleDisplayMode(.large)
        .onAppear { campoFocado = true }
    }

    private func entrar() {
        guard modelo.podeEntrar else { return }
        campoFocado = false
        Task {
            let id = await modelo.entrar { try await viewModel.receberViagemDoConvite($0) }
            if let id { abrirRota(.viagem(id)) }
        }
    }
}
