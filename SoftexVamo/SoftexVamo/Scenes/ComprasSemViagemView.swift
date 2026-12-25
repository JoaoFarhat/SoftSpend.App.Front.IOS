//
//  ComprasSemViagemView.swift
//  SoftexVamo
//
//  Folha da fila "sem viagem" do Apple Pay (§1.5 de
//  docs/cartao-sem-open-finance.md), aberta pelo aviso do Início. Cada compra
//  mostra estabelecimento, valor, cartão e data, e vira um gasto no dia em que
//  aconteceu ("Lançar em …") ou sai da fila ("Descartar"). Sem viagem possível
//  para aquela data, só "Descartar" e o texto "Crie a viagem desta data para
//  lançar". Se a leitura das viagens falha, a folha avisa no topo e não mostra
//  nem "Lançar em …" nem "Crie a viagem desta data" — lista vazia por erro não
//  pode virar convite para criar viagem repetida.
//

import SwiftUI
import SwiftData

struct ComprasSemViagemView: View {
    static let textoErroDescartar = "Não foi possível descartar esta compra. Tente de novo."
    static let textoErroFilaIlegivel = "Não foi possível ler esta compra agora. Tente de novo."

    /// Itens da fila do usuário (mais recentes primeiro), recarregados pelo Início.
    let compras: [CompraAguardandoViagem]
    /// Só para a demonstração: força o usuário dono da fila.
    var userId: String? = nil
    /// Chamado depois de lançar ou descartar: o Início relê a fila.
    let aoMudar: () -> Void

    @Environment(\.modelContext) private var contexto
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var viewModel: CiclosViewModel

    /// Compra esperando o "sim" do diálogo de descarte — a compra some da fila
    /// para sempre, então um toque não basta.
    @State private var paraDescartar: CompraAguardandoViagem?

    /// `UsuarioSalvo` cobre o app acordado pela ação antes do
    /// `checkAuthentication` encher `currentUser`.
    private var donoFila: String {
        userId ?? AuthService.shared.currentUser?.id ?? UsuarioSalvo.id() ?? ""
    }

    /// Destino de cada compra, uma vez por `body`: um fetch de ciclos e o
    /// resto em memória, em vez de um fetch por cartão a cada render
    /// (`viagemEDia(em:)`). Lê o banco local como o registro faz —
    /// `allCiclos` do ViewModel pode ainda não ter carregado e a folha
    /// diria "Crie a viagem desta data" por engano. Ao contrário do registro,
    /// a folha usa a leitura que lança: erro do banco não pode virar a mesma
    /// lista vazia de "não existe viagem para a data".
    private var montagemDestinos: Result<DestinosComprasSemViagem, Error> {
        RegistroApplePay.destinosDaFila(
            compras: compras,
            userId: donoFila,
            buscarCiclos: { try CiclosLocais.vivosOuErro(userId: donoFila, em: contexto) },
            calendario: DiaDoCalendario.calendarioDoAparelho())
    }

    /// Destinos prontos para o `body` e se a leitura falhou. Em falha o mapa
    /// fica vazio e `ocultarDestino` impede o "Crie a viagem desta data".
    private var leituraDestinos: (destinos: DestinosComprasSemViagem, falhou: Bool) {
        switch montagemDestinos {
        case .success(let mapa):
            return (destinos: mapa, falhou: false)
        case .failure:
            return (destinos: [:], falhou: true)
        }
    }

    var body: some View {
        let leitura = leituraDestinos

        NavigationStack {
            ScrollView {
                VStack(spacing: Espaco.m) {
                    if leitura.falhou {
                        avisoLeituraViagens
                    }
                    ForEach(compras) { compra in
                        cartao(compra, destino: leitura.destinos[compra.id],
                               ocultarDestino: leitura.falhou)
                    }
                }
                .padding(.horizontal, Espaco.g + 2)
                .padding(.vertical, Espaco.g)
                .larguraLegivel()
            }
            .background(Tema.fundo.ignoresSafeArea())
            .navigationTitle("Compras do Apple Pay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar") { dismiss() }
                }
            }
            .onChange(of: compras.isEmpty) { _, vazia in
                // Lançou ou descartou a última: a folha fecha sozinha.
                if vazia { dismiss() }
            }
            // `presenting:` entrega a compra à ação — com o Binding manual,
            // o SwiftUI podia zerar `paraDescartar` antes do botão rodar e
            // o "Descartar" saía sem fazer nada.
            .confirmationDialog("Descartar esta compra?",
                                isPresented: Binding(get: { paraDescartar != nil },
                                                     set: { if !$0 { paraDescartar = nil } }),
                                titleVisibility: .visible,
                                presenting: paraDescartar) { compra in
                Button("Descartar", role: .destructive) {
                    descartar(compra)
                }
                Button("Cancelar", role: .cancel) {}
            } message: { compra in
                Text("\(compra.estabelecimento), \(formatarBRL(compra.valor)). A compra sai da fila e não tem desfazer.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: Aviso de leitura

    /// Erro do banco ao ler as viagens: fica no topo e vale para todos os
    /// cartões — sem ele, cada compra pareceria não ter viagem.
    private var avisoLeituraViagens: some View {
        Text(FrasesDeErroLocal.leitura)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Tema.alertaTexto)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, 14)
            .background(Tema.alertaFundo, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    // MARK: Cartão de cada compra

    @ViewBuilder
    private func cartao(_ compra: CompraAguardandoViagem,
                        destino: DestinoCompraSemViagem?,
                        ocultarDestino: Bool) -> some View {
        VStack(alignment: .leading, spacing: Espaco.m) {
            HStack(spacing: Espaco.m) {
                IconeCategoria(compra.categoria, tamanho: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(compra.estabelecimento)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Tema.texto)
                        .lineLimit(1)
                    Text(subtitulo(compra))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Tema.textoFraco)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ValorMonetario(compra.valor, simbolo: false)
                    .font(.body)
                    .foregroundStyle(Tema.texto)
                    .layoutPriority(1)
            }
            .accessibilityElement(children: .combine)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: Espaco.g) {
                    destinoOuOrientacao(compra, destino: destino,
                                        ocultarDestino: ocultarDestino, emUmaLinha: true)
                    Spacer(minLength: Espaco.p)
                    botaoDescartar(compra)
                }
                VStack(alignment: .leading, spacing: Espaco.p) {
                    destinoOuOrientacao(compra, destino: destino,
                                        ocultarDestino: ocultarDestino, emUmaLinha: false)
                    HStack {
                        Spacer(minLength: Espaco.p)
                        botaoDescartar(compra)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    /// "Nubank · 13/11, 14:32" ou só "13/11, 14:32" quando a automação não manda o cartão.
    private func subtitulo(_ compra: CompraAguardandoViagem) -> String {
        let fuso = DiaDoCalendario.fusoDoAparelho()
        let quando = "\(dataCurta(compra.recebidaEm, fuso: fuso)), \(horaCurta(compra.recebidaEm, fuso: fuso))"
        if let cartao = compra.cartao, !cartao.isEmpty {
            return "\(cartao) · \(quando)"
        }
        return quando
    }

    // MARK: Botões de cada compra

    /// O destino ou a orientação, na forma de uma linha para o `ViewThatFits`
    /// medir se cabe ao lado de "Descartar". Sem caber, a folha empilha e o
    /// texto pode usar até duas linhas — sem o `fixedSize` horizontal, um texto
    /// cortado ainda mediria como se coubesse.
    @ViewBuilder
    private func destinoOuOrientacao(_ compra: CompraAguardandoViagem,
                                     destino: DestinoCompraSemViagem?,
                                     ocultarDestino: Bool,
                                     emUmaLinha: Bool) -> some View {
        if !ocultarDestino {
            if let destino {
                botaoLancar(compra, destino: destino, emUmaLinha: emUmaLinha)
            } else {
                Text("Crie a viagem desta data para lançar")
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
                    .lineLimit(emUmaLinha ? 1 : 2)
                    .fixedSize(horizontal: emUmaLinha, vertical: !emUmaLinha)
            }
        }
    }

    private func botaoLancar(_ compra: CompraAguardandoViagem,
                             destino: DestinoCompraSemViagem,
                             emUmaLinha: Bool) -> some View {
        Button {
            lancar(compra, em: destino.dia)
        } label: {
            Text("Lançar em \(destino.ciclo.titulo) · \(dataCurta(destino.dia.diaCivil))")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Tema.marcaTexto)
                .lineLimit(emUmaLinha ? 1 : 2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: emUmaLinha, vertical: !emUmaLinha)
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel(Self.rotuloLancar(compra, destino: destino))
    }

    private func botaoDescartar(_ compra: CompraAguardandoViagem) -> some View {
        Button("Descartar", role: .destructive) { paraDescartar = compra }
            .font(.subheadline)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(Self.rotuloDescartar(compra))
    }

    // MARK: Rótulos acessíveis

    /// O VoiceOver diz qual compra vai sair da fila — com várias na fila,
    /// "Descartar" sozinho não basta.
    nonisolated static func rotuloDescartar(_ compra: CompraAguardandoViagem) -> String {
        "Descartar \(compra.estabelecimento), \(formatarBRL(compra.valor))"
    }

    /// O VoiceOver diz compra, viagem e dia do lançamento. O texto visível
    /// continua "Lançar em … · …"; aqui a frase é montada para ser ouvida.
    nonisolated static func rotuloLancar(_ compra: CompraAguardandoViagem,
                                         destino: DestinoCompraSemViagem) -> String {
        "Lançar \(compra.estabelecimento), \(formatarBRL(compra.valor)) em \(destino.ciclo.titulo), \(dataCurta(destino.dia.diaCivil))"
    }

    // MARK: Ações

    /// "Lançar": grava o gasto no dia da compra (o item sai da fila antes do
    /// `save`, dentro de `RegistroApplePay.lancar`; se o save falha, ele volta)
    /// e sobe para o servidor como qualquer gasto. Com o banco só em memória
    /// (`ErroRegistro.semEspaco`: sem espaço ou erro passageiro) a compra fica
    /// na fila e o aviso do motivo (`BancoLocal.motivoSoEmMemoria`) aparece.
    /// Fila ilegível (`ErroRegistro.filaIlegivel`) também não tira a compra da
    /// tela: a pessoa vê o aviso e pode tentar de novo.
    private func lancar(_ compra: CompraAguardandoViagem, em dia: DiaSoftex) {
        do {
            try RegistroApplePay.lancar(compra, em: dia, contexto: contexto)
            Task { await SyncManager.shared.sync(forcar: true) }
            aoMudar()
        } catch ErroRegistro.filaIlegivel {
            viewModel.errorManager?.show(message: Self.textoErroFilaIlegivel)
        } catch ErroRegistro.semEspaco {
            let motivo = BancoLocal.motivoSoEmMemoria ?? .semEspaco
            viewModel.errorManager?.show(message: motivo.recusaDoLancar)
        } catch let erro as DiaApagado {
            viewModel.errorManager?.show(message: erro.localizedDescription)
        } catch {
            viewModel.errorManager?.show(error: error)
        }
    }

    private func descartar(_ compra: CompraAguardandoViagem) {
        if ComprasAguardandoViagem.shared.remover(id: compra.id) {
            aoMudar()
        } else {
            viewModel.errorManager?.show(message: Self.textoErroDescartar)
        }
    }
}

#if DEBUG
/// Folha com a viagem de exemplo: a compra de 21/07 tem destino ("Lançar em"),
/// a de 10/08 não tem (só "Descartar").
private struct ComprasSemViagemExemplo: View {
    private let dados = DadosExemplo.compartilhado
    private let viewModel = CiclosViewModel()
    private let compras: [CompraAguardandoViagem]

    init() {
        dados.ciclo.userId = "demo"
        viewModel.allCiclos = [dados.ciclo]
        compras = [
            CompraAguardandoViagem(id: UUID(), userId: "demo",
                                   valor: Decimal(string: "43.10")!,
                                   estabelecimento: "Spoleto", cartao: "Nubank",
                                   categoria: .ALIMENTACAO, recebidaEm: dados.dia(21, 13, 42)),
            CompraAguardandoViagem(id: UUID(), userId: "demo",
                                   valor: Decimal(string: "104.60")!,
                                   estabelecimento: "Taxi Aeroporto", cartao: nil,
                                   categoria: .TRANSPORTE,
                                   recebidaEm: dados.calendario.date(from: DateComponents(year: 2026, month: 8, day: 10, hour: 9))!),
        ]
    }

    var body: some View {
        ComprasSemViagemView(compras: compras, userId: "demo") {}
            .environmentObject(viewModel)
            .modelContainer(dados.container)
    }
}

#Preview("Claro") { ComprasSemViagemExemplo().preferredColorScheme(.light) }
#Preview("Escuro") { ComprasSemViagemExemplo().preferredColorScheme(.dark) }
#endif
