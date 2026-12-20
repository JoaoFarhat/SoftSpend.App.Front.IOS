import SwiftUI

/// "Dividir a viagem": quanto cada um tem a receber ou a pagar, as
/// transferências que zeram a conta, os gastos com divisão pendente e o
/// "Compartilhar". Aberta pelo menu "Ações da viagem" (só em viagem com
/// grupo). A conta é montada no `.onAppear` (e ao voltar de um gasto), nunca
/// no `body`.
struct DividirViagemView: View {
    let cicloId: UUID

    @EnvironmentObject private var viewModel: CiclosViewModel
    @Environment(\.abrirRota) private var abrirRota
    @State private var modelo: ModeloDividirViagem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let modelo {
                    conteudo(modelo)
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .padding(.top, 44)
                }
            }
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Dividir a viagem")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if let modelo, modelo.podeCompartilhar {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: modelo.textoCompartilhar) {
                        Text("Compartilhar")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(Tema.marcaTexto)
                    .accessibilityHint("Envia a lista de quem paga quanto a quem")
                }
            }
        }
        .onAppear(perform: recarregar)
    }

    private func recarregar() {
        guard let ciclo = viewModel.ciclo(id: cicloId) else { return }
        modelo = ModeloDividirViagem.montar(ciclo: ciclo)
    }

    @ViewBuilder
    private func conteudo(_ modelo: ModeloDividirViagem) -> some View {
        if !modelo.pendencias.isEmpty {
            secao(ModeloDividirViagem.tituloPendencias)
            Text(ModeloDividirViagem.avisoPendencias)
                .font(.footnote)
                .foregroundStyle(Tema.alertaTexto)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Espaco.g + 10)
                .padding(.bottom, Espaco.m)
            cartao {
                ForEach(modelo.pendencias) { pendencia in
                    if pendencia.id != modelo.pendencias.first?.id { divisor }
                    linhaPendencia(pendencia)
                }
            }
        }

        secao("Saldos")
        cartao {
            ForEach(modelo.saldos) { linha in
                if linha.id != modelo.saldos.first?.id { divisor }
                HStack(alignment: .firstTextBaseline) {
                    Text(linha.nome)
                        .foregroundStyle(Tema.texto)
                    Spacer(minLength: Espaco.p)
                    Text(linha.situacao)
                        .monospacedDigit()
                        .foregroundStyle(linha.saldo > 0 ? Tema.ok : (linha.saldo < 0 ? Tema.alertaTexto : Tema.textoFraco))
                }
                .font(.body)
                .padding(.horizontal, Espaco.g)
                .padding(.vertical, Espaco.m)
                // Uma frase por saldo no VoiceOver: "Ana recebe R$ 40,00".
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(linha.frase)
            }
        }

        secao("Quem paga a quem")
        if modelo.quites {
            Text(ModeloDividirViagem.textoQuites)
                .font(.body)
                .foregroundStyle(Tema.textoFraco)
                .padding(.horizontal, Espaco.g + 10)
        } else {
            cartao {
                ForEach(modelo.transferencias) { t in
                    if t.id != modelo.transferencias.first?.id { divisor }
                    Text(t.frase)
                        .font(.body)
                        .monospacedDigit()
                        .foregroundStyle(Tema.texto)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Espaco.g)
                        .padding(.vertical, Espaco.m)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(t.frase)
                }
            }
            if !modelo.pendencias.isEmpty {
                Text("Para compartilhar, refaça a divisão dos gastos pendentes.")
                    .font(.footnote)
                    .foregroundStyle(Tema.textoFraco)
                    .padding(.horizontal, Espaco.g + 10)
                    .padding(.top, Espaco.p)
            }
        }
    }

    private func linhaPendencia(_ pendencia: ModeloDividirViagem.Pendencia) -> some View {
        Button {
            abrirRota(.detalheGasto(pendencia.id))
        } label: {
            HStack(alignment: .center, spacing: Espaco.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pendencia.titulo)
                        .foregroundStyle(Tema.texto)
                    Text(pendencia.explicacao)
                        .font(.footnote)
                        .foregroundStyle(Tema.alertaTexto)
                }
                Spacer(minLength: Espaco.p)
                Text(formatarBRL(pendencia.valor))
                    .monospacedDigit()
                    .foregroundStyle(Tema.texto)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Tema.textoFraco)
            }
            .font(.body)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pendencia.frase)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Abre o gasto")
    }

    // MARK: Partes

    private func secao(_ titulo: String) -> some View {
        Text(titulo)
            .font(.title3.weight(.bold))
            .foregroundStyle(Tema.texto)
            .padding(.horizontal, Espaco.g + 10)
            .padding(.top, 28)
            .padding(.bottom, Espaco.m)
            .accessibilityAddTraits(.isHeader)
    }

    private func cartao<C: View>(@ViewBuilder _ conteudo: () -> C) -> some View {
        VStack(spacing: 0) { conteudo() }
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .padding(.horizontal, Espaco.g + 2)
    }

    private var divisor: some View {
        Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
    }
}
