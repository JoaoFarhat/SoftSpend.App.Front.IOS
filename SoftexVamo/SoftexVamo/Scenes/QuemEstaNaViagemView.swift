//
//  QuemEstaNaViagemView.swift
//  SoftSpend
//
//  "Quem está na viagem" (viagem compartilhada): o dono primeiro, depois os
//  convidados por ordem de entrada, com o papel e o nome de usuário (nunca
//  e-mail). A lista lê os `membros` guardados na viagem; só o "Remover"
//  relê a viagem depois do `DELETE`, para conferir a resposta do servidor.
//  Para o dono, cada convidado tem "Remover" (desligado sem internet).
//  Regras e frases em `Services/MembrosNaTela.swift`.
//

import SwiftUI

struct QuemEstaNaViagemView: View {
    let cicloId: UUID

    @EnvironmentObject private var viewModel: CiclosViewModel
    @StateObject private var modelo = ParticipantesDaViagemViewModel()
    @ObservedObject private var rede = NetworkMonitor.shared
    /// A linha cujo "Remover" está pedindo confirmação.
    @State private var removendo: MembrosNaTela.Linha?

    private var ciclo: CicloSoftex? { viewModel.ciclo(id: cicloId) }

    var body: some View {
        let lista = ciclo.map {
            MembrosNaTela.lista(membros: $0.membros, papelDeQuemVe: $0.papelNaViagem,
                                userIdLogado: viewModel.idDoUsuarioLogado,
                                ficouSozinho: modelo.ficouSozinho)
        }
        let linhas = lista?.linhas ?? []

        ScrollView {
            VStack(alignment: .leading, spacing: Espaco.g) {
                VStack(spacing: 0) {
                    ForEach(linhas) { linha in
                        if linha.id != linhas.first?.id {
                            Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
                        }
                        linhaView(linha)
                    }
                }
                .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))

                if let aviso = lista?.aviso {
                    Text(aviso)
                        .font(.subheadline)
                        .foregroundStyle(Tema.textoFraco)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if linhas.contains(where: \.podeRemover),
                   let motivo = AcoesDaViagem.motivoDesligada(conectado: rede.isConnected) {
                    Text(motivo)
                        .font(.footnote)
                        .foregroundStyle(Tema.textoFraco)
                }

                if let erro = modelo.erro {
                    Text(erro)
                        .font(.footnote)
                        .foregroundStyle(Tema.alertaTexto)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.top, Espaco.g)
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle(MembrosNaTela.tituloLista)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(removendo.map { MembrosNaTela.tituloRemover($0.nome) } ?? "",
                            isPresented: Binding(get: { removendo != nil }, set: { if !$0 { removendo = nil } }),
                            titleVisibility: .visible,
                            presenting: removendo) { linha in
            Button("Remover", role: .destructive) { remover(linha) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text(MembrosNaTela.mensagemRemover)
        }
    }

    private func linhaView(_ linha: MembrosNaTela.Linha) -> some View {
        HStack(spacing: Espaco.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(linha.ehVoce ? "\(linha.nome) (você)" : linha.nome)
                    .font(.body)
                    .foregroundStyle(Tema.texto)
                Text(linha.papel)
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Espaco.p)
            if linha.podeRemover {
                Button("Remover", role: .destructive) { removendo = linha }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(rede.isConnected ? Tema.estouro : Tema.textoFraco)
                    .frame(minHeight: 44)
                    .disabled(!AcoesDaViagem.ligada(conectado: rede.isConnected) || modelo.ocupado)
                    .accessibilityLabel("Remover \(linha.nome)")
                    .accessibilityHint(AcoesDaViagem.motivoDesligada(conectado: rede.isConnected) ?? "")
            }
        }
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m)
    }

    private func remover(_ linha: MembrosNaTela.Linha) {
        removendo = nil
        guard let ciclo else { return }
        Task { await modelo.remover(membroId: linha.id, de: ciclo, ciclos: viewModel) }
    }
}
