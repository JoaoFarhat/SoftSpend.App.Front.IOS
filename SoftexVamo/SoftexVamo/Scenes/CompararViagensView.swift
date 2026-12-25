//
//  CompararViagensView.swift
//  SoftSpend
//
//  Tela "Comparar viagens": barras empilhadas por categoria (Swift Charts),
//  tabela com total, média e dias acima da diária, e destaque da viagem
//  tocada. Só lê dados locais, no `.task`.
//

import SwiftUI
import SwiftData
import Charts

struct CompararViagensView: View {
    let hoje: Date
    /// Só para previews e testes de tela; no app vem da sessão.
    var userId: String? = nil

    @Environment(\.modelContext) private var contexto
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var vm = ComparacaoViagensViewModel()
    @ScaledMetric(relativeTo: .body) private var larguraPorBarra: CGFloat = 76
    @ScaledMetric(relativeTo: .body) private var alturaDoGrafico: CGFloat = 240

    private var dono: String {
        userId ?? AuthService.shared.currentUser?.id ?? UsuarioSalvo.id() ?? ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Espaco.g) {
                switch vm.estado {
                case .carregando:
                    carregando
                case .erro(let mensagem):
                    erro(mensagem)
                case .pronto(let dados):
                    if dados.comparavel {
                        conteudo(dados)
                    } else {
                        vazio
                    }
                }
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.vertical, Espaco.g)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Comparar viagens")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: hoje) {
            carregar()
        }
    }

    /// A leitura fica aqui de propósito: nunca no `body` (que renderiza várias
    /// vezes) e nunca em `allCiclos` (paginado). Erro do banco vira mensagem,
    /// não uma lista vazia fingindo que não há viagens.
    private func carregar() {
        vm.carregar(hoje: hoje, calendario: DiaDoCalendario.calendarioDoAparelho()) {
            try CiclosLocais.vivosOuErro(userId: dono, em: contexto)
        }
    }

    // MARK: Estados

    private var carregando: some View {
        HStack {
            Spacer()
            ProgressView()
            Spacer()
        }
        .padding(.top, 44)
    }

    private func erro(_ mensagem: String) -> some View {
        VStack(alignment: .leading, spacing: Espaco.m) {
            Text(mensagem)
                .font(.body)
                .foregroundStyle(Tema.alertaTexto)
                .fixedSize(horizontal: false, vertical: true)
            BotaoSecundario("Tentar de novo") { carregar() }
        }
        .padding(Espaco.g)
        .background(Tema.alertaFundo, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding(.top, 28)
    }

    private var vazio: some View {
        VStack(alignment: .leading, spacing: Espaco.m) {
            Text("Compare suas viagens")
                .font(.title3.weight(.bold))
                .foregroundStyle(Tema.texto)
                .accessibilityAddTraits(.isHeader)
            Text("Encerre pelo menos 2 viagens com gastos para ver uma ao lado da outra.")
                .font(.body)
                .foregroundStyle(Tema.textoFraco)
                .fixedSize(horizontal: false, vertical: true)
            BotaoPrincipal("Ver viagens") { dismiss() }
        }
        .padding(Espaco.g)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding(.top, 28)
    }

    // MARK: Conteúdo

    @ViewBuilder
    private func conteudo(_ dados: ModeloComparacaoViagens) -> some View {
        if let aviso = dados.avisoIncompletas {
            avisoIncompletas(aviso)
        }
        if let selecionada = dados.viagem(id: vm.selecionada), !selecionada.textoPorcentagens.isEmpty {
            Text(selecionada.textoPorcentagens)
                .font(.subheadline)
                .foregroundStyle(Tema.texto)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Espaco.p)
                .accessibilityLabel("Divisão de \(selecionada.tituloCurto): \(selecionada.textoPorcentagens)")
        }
        grafico(dados)
        tabela(dados)
    }

    private func avisoIncompletas(_ texto: String) -> some View {
        Text(texto)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Tema.alertaTexto)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, 14)
            .background(Tema.alertaFundo, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    /// Uma barra empilhada por viagem; acima de 5 a rolagem horizontal evita
    /// espremer os rótulos. As cores são os tokens das categorias.
    private func grafico(_ dados: ModeloComparacaoViagens) -> some View {
        GeometryReader { geometria in
            let largura = max(geometria.size.width, CGFloat(max(dados.viagens.count, 1)) * larguraPorBarra)
            ScrollView(.horizontal, showsIndicators: false) {
                Chart {
                    ForEach(dados.segmentos) { segmento in
                        BarMark(
                            x: .value("Viagem", segmento.chaveViagem),
                            y: .value("Total", segmento.valorGrafico)
                        )
                        .foregroundStyle(by: .value("Categoria", segmento.categoria.localizedName))
                        .opacity(vm.opacidade(para: segmento.viagemId))
                    }
                }
                .chartForegroundStyleScale(
                    domain: Categoria.allCases.map(\.localizedName),
                    range: Categoria.allCases.map(\.cor)
                )
                .chartLegend(.hidden)
                .chartXScale(domain: dados.viagens.map(\.chaveGrafico))
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks { valor in
                        AxisValueLabel {
                            if let chave = valor.as(String.self),
                               let rotulo = dados.rotulo(paraChave: chave) {
                                Text(rotulo)
                                    .font(.caption)
                                    .foregroundStyle(Tema.textoFraco)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometriaGrafico in
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { local in
                                guard let plotFrame = proxy.plotFrame else { return }
                                let moldura = geometriaGrafico[plotFrame]
                                let x = local.x - moldura.minX
                                guard let indice = ModeloComparacaoViagens.indiceDaBarra(
                                    x: x, largura: moldura.width, quantidade: dados.viagens.count
                                ) else { return }
                                if let chave = dados.chave(noIndice: indice),
                                   let id = dados.id(paraChave: chave) {
                                    vm.alternarSelecao(id)
                                }
                            }
                    }
                }
                // A tabela lê cada viagem com total e média; o gráfico sozinho
                // leria um segmento por categoria, sem a frase completa.
                .accessibilityHidden(true)
                .frame(width: largura, height: alturaDoGrafico)
            }
        }
        .frame(height: alturaDoGrafico)
    }

    private func tabela(_ dados: ModeloComparacaoViagens) -> some View {
        VStack(spacing: 0) {
            ForEach(dados.viagens) { viagem in
                if viagem.id != dados.viagens.first?.id {
                    Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
                }
                linha(viagem)
            }
        }
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    private func linha(_ viagem: ViagemNaComparacao) -> some View {
        let empilhar = ModeloComparacaoViagens.empilharLinha(dynamicTypeSize)
        return Button {
            vm.alternarSelecao(viagem.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if empilhar {
                    titulo(viagem)
                    total(viagem)
                    dias(viagem)
                    media(viagem, alinhamento: .leading)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        titulo(viagem)
                        Spacer(minLength: Espaco.p)
                        total(viagem)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        dias(viagem)
                        Spacer(minLength: Espaco.p)
                        media(viagem, alinhamento: .trailing)
                    }
                }
                Text(viagem.textoDiasAcima)
                    .font(.subheadline)
                    .foregroundStyle(viagem.diasAcimaDaDiaria > 0 ? Tema.estouro : Tema.textoFraco)
            }
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(vm.opacidade(para: viagem.id))
        .accessibilityLabel(viagem.descricaoAcessivel)
        .accessibilityHint("Mostra a divisão por categoria")
        .accessibilityAddTraits(vm.selecionada == viagem.id ? [.isButton, .isSelected] : .isButton)
    }

    private func titulo(_ viagem: ViagemNaComparacao) -> some View {
        Text(viagem.titulo)
            .font(.headline)
            .foregroundStyle(Tema.texto)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func total(_ viagem: ViagemNaComparacao) -> some View {
        Text(formatarBRL(viagem.gastoTotal))
            .font(.body)
            .monospacedDigit()
            .foregroundStyle(Tema.texto)
            .lineLimit(1)
            .layoutPriority(1)
    }

    private func dias(_ viagem: ViagemNaComparacao) -> some View {
        Text(viagem.textoDias)
            .font(.subheadline)
            .foregroundStyle(Tema.textoFraco)
            .layoutPriority(1)
    }

    private func media(_ viagem: ViagemNaComparacao, alinhamento: TextAlignment) -> some View {
        Text("Média \(formatarBRL(viagem.mediaPorDia)) por dia")
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(Tema.textoFraco)
            .multilineTextAlignment(alinhamento)
            .fixedSize(horizontal: false, vertical: true)
    }
}
