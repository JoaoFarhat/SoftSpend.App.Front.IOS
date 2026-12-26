//
//  ViagensView.swift
//  SoftexVamo
//
//  Created by Joao Victor on 06/04/26.
//

import SwiftUI

/// Viagens fora do "Agora": as próximas (da mais perto para a mais longe) e as
/// anteriores (da mais recente para a mais antiga; sem datas, no fim).
/// `hoje` é o instante de agora e o `calendario` o fuso de quem chama (sem
/// padrão), só para achar a data de hoje e escolher o ano do `periodo`.
func gruposViagens(_ ciclos: [CicloSoftex], agora: CicloSoftex?, hoje: Date,
                   calendario: Calendar) -> (proximas: [CicloSoftex], anteriores: [CicloSoftex]) {
    let h = DiaCivil(instante: hoje, fuso: calendario.timeZone)
    let outras = ciclos.filter { $0.deletadoEm == nil && $0.id != agora?.id }
        .map { ($0, intervaloViagem($0, calendario: calendario)) }
    // Sem datas conta como anterior (como o `.distantPast` de antes).
    let proximas = outras.filter { $0.1.map { $0.ini > h } ?? false }
        .sorted { $0.1!.ini < $1.1!.ini }.map(\.0)
    let anteriores = outras.filter { $0.1.map { $0.ini <= h } ?? true }
        .enumerated()
        .sorted { a, b in
            switch (a.element.1, b.element.1) {
            case let (x?, y?): return x.ini == y.ini ? a.offset < b.offset : x.ini > y.ini
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return a.offset < b.offset
            }
        }
        .map(\.element.0)
    return (proximas, anteriores)
}

/// Versão leve de `gruposViagens`: usa o início/fim já resolvidos no resumo,
/// sem tocar nos modelos nem nos relacionamentos de gastos.
func gruposViagens(_ viagens: [ViagemObservada], agora: ViagemObservada?, hoje: Date,
                   calendario: Calendar) -> (proximas: [ViagemObservada], anteriores: [ViagemObservada]) {
    let h = DiaCivil(instante: hoje, fuso: calendario.timeZone)
    let outras = viagens.filter { $0.id != agora?.id }
        .map { ($0, intervaloObservado($0)) }
    let proximas = outras.filter { $0.1.map { $0.ini > h } ?? false }
        .sorted { $0.1!.ini < $1.1!.ini }.map(\.0)
    let anteriores = outras.filter { $0.1.map { $0.ini <= h } ?? true }
        .enumerated()
        .sorted { a, b in
            switch (a.element.1, b.element.1) {
            case let (x?, y?): return x.ini == y.ini ? a.offset < b.offset : x.ini > y.ini
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return a.offset < b.offset
            }
        }
        .map(\.element.0)
    return (proximas, anteriores)
}

private nonisolated func intervaloObservado(_ viagem: ViagemObservada) -> (ini: DiaCivil, fim: DiaCivil)? {
    guard let ini = viagem.inicio, let fim = viagem.fim else { return nil }
    return (ini, fim)
}

/// Mesmo estado do `ResumoViagem`, calculado do intervalo já resolvido.
private nonisolated func estadoViagemObservada(_ viagem: ViagemObservada, hoje: Date,
                                               calendario: Calendar) -> EstadoViagem {
    guard let (ini, fim) = intervaloObservado(viagem) else { return .semViagem }
    let h = DiaCivil(instante: hoje, fuso: calendario.timeZone)
    if ini <= h && h <= fim {
        return .durante(dia: ini.dias(ate: h) + 1, de: ini.dias(ate: fim) + 1)
    }
    if h < ini { return .antes(diasFaltando: h.dias(ate: ini)) }
    return .encerrada
}

/// "SAO–CGB" com origem; só "CGB" sem ela.
private func rotaCodigos(origem: String?, destino: String) -> String {
    guard let origem else { return codigoCidade(destino) }
    return "\(codigoCidade(origem))–\(codigoCidade(destino))"
}

/// "Cuiabá, 20 a 25 de julho".
private func cidadeEPeriodo(_ ciclo: CicloSoftex) -> String {
    guard let (ini, fim) = intervaloViagem(ciclo, calendario: DiaDoCalendario.calendarioDoAparelho()) else {
        return nomeCidade(ciclo.titulo)
    }
    return "\(nomeCidade(ciclo.titulo)), \(periodoPorExtenso(de: ini, ate: fim))"
}

/// "Cuiabá, 20 a 25 de julho", sem reler o modelo.
private func cidadeEPeriodo(_ viagem: ViagemObservada) -> String {
    guard let (ini, fim) = intervaloObservado(viagem) else { return nomeCidade(viagem.titulo) }
    return "\(nomeCidade(viagem.titulo)), \(periodoPorExtenso(de: ini, ate: fim))"
}

/// Tela 16: a viagem de agora e as anteriores, com acesso ao PDF de cada uma.
/// Abrir uma viagem não troca a viagem do início.
struct ViagensView: View {
    let hoje: Date
    var origem: String? = nil

    @EnvironmentObject private var viewModel: CiclosViewModel
    @Environment(\.abrirRota) private var abrirRota
    @ObservedObject private var assinatura = AssinaturaViewModel.shared

    var body: some View {
        // Sem observador (pré-visualizações e testes de tela antigos) a lista cai
        // no caminho anterior. No app ele é configurado pelo `MainView` e os
        // resumos chegam prontos do background.
        // O fuso do aparelho lido agora (a cada render), nunca guardado.
        let calendario = DiaDoCalendario.calendarioDoAparelho()
        let viagens = viewModel.observadorViagensConfigurado
            ? viewModel.viagensObservadas
            : viewModel.allCiclos.map { ViagemObservada(ciclo: $0, calendario: calendario) }
        let agora = viagemDoInicio(viagens, hoje: hoje, calendario: calendario)
        let grupos = gruposViagens(viagens, agora: agora, hoje: hoje, calendario: calendario)
        let carregandoObservador = viewModel.observadorViagensConfigurado && !viewModel.viagensObservadasProntas

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Viagem compartilhada: entrar na viagem de outra conta.
                Button { abrirRota(.entrarComCodigo) } label: {
                    Label("Entrar com código", systemImage: "person.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Tema.marcaTexto)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Espaco.g + 10)
                .padding(.top, Espaco.p)
                .accessibilityHint("Entra na viagem de outra pessoa com o código que ela mandou")
                if carregandoObservador {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.top, 44)
                } else if agora == nil && grupos.proximas.isEmpty && grupos.anteriores.isEmpty {
                    vazio
                }
                if !carregandoObservador, let agora {
                    secao("Agora")
                    cartaoAgora(agora)
                }
                if !grupos.proximas.isEmpty {
                    secao("Próximas")
                    lista(grupos.proximas, futuras: true)
                }
                if !grupos.anteriores.isEmpty {
                    secao("Anteriores")
                    lista(grupos.anteriores, futuras: false)
                }
            }
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Viagens")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: Espaco.g) {
                    Button("Comparar") {
                        // O bloqueio é no toque; a rota também é barrada
                        // no `MainView` para nenhum caminho passar sem ele.
                        if assinatura.exigirAcesso() {
                            abrirRota(.compararViagens)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tema.marcaTexto)
                    .accessibilityLabel("Comparar viagens")
                    Button { abrirRota(.novaViagem) } label: {
                        Image(systemName: "plus")
                            .font(.title3)
                    }
                    .tint(Tema.marcaTexto)
                    .accessibilityLabel("Nova viagem")
                }
            }
        }
    }

    private func abrir(_ viagem: ViagemObservada) {
        // O resumo não é o modelo: a navegação continua abrindo o ciclo real,
        // que carrega dias e gastos só na tela de detalhe.
        if let ciclo = viewModel.ciclo(id: viagem.id) {
            viewModel.abrirViagem(ciclo)
        }
        abrirRota(.viagem(viagem.id))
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

    private func cartaoAgora(_ viagem: ViagemObservada) -> some View {
        let estadoViagem = estadoViagemObservada(viagem, hoje: hoje,
                                                 calendario: DiaDoCalendario.calendarioDoAparelho())
        let proporcao: Double = viagem.valorTotal > 0
            ? min(max(NSDecimalNumber(decimal: viagem.gastoTotal / viagem.valorTotal).doubleValue, 0), 1) : 0
        let estado: String = {
            switch estadoViagem {
            case .durante(let dia, let de): return "dia \(dia)/\(de)"
            case .antes(let faltam): return faltam == 1 ? "amanhã" : "em \(faltam) dias"
            case .encerrada: return "encerrada"
            case .semViagem: return ""
            }
        }()
        let estadoAcessivel: String = {
            if case .durante(let dia, let de) = estadoViagem { return "dia \(dia) de \(de)" }
            return estado
        }()
        let gasto = "\(formatarBRLCurto(viagem.gastoTotal)) de \(formatarBRLCurto(viagem.valorTotal))"

        return Button { abrir(viagem) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(rotaCodigos(origem: origem, destino: viagem.titulo))
                        .font(.headline)
                        .foregroundStyle(Tema.texto)
                    Spacer(minLength: Espaco.p)
                    Text(estado)
                        .font(.body)
                        .monospacedDigit()
                        .foregroundStyle(Tema.textoFraco)
                }
                Text(cidadeEPeriodo(viagem))
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
                    .padding(.top, 2)
                if let compartilhada = MembrosNaTela.textoDoCartao(pessoas: viagem.pessoas) {
                    Text(compartilhada)
                        .font(.footnote)
                        .foregroundStyle(Tema.textoFraco)
                        .padding(.top, 2)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Tema.barraDia)
                        Capsule().fill(Tema.marca)
                            .frame(width: geo.size.width * proporcao)
                    }
                }
                .frame(height: 6)
                .padding(.top, Espaco.m + 2)
                Text(gasto)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(Tema.textoFraco)
                    .padding(.top, 6)
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.vertical, Espaco.g)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista + 4, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Raio.lista + 4, style: .continuous)
                    .strokeBorder(Tema.marca, lineWidth: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Espaco.g + 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(cidadeEPeriodo(viagem)), \(estadoAcessivel). Gastou \(gasto)"
                            + (MembrosNaTela.textoDoCartao(pessoas: viagem.pessoas).map { ". \($0)" } ?? ""))
        .accessibilityAddTraits(.isButton)
        .contextMenu { acoes(viagem) }
    }

    private func lista(_ viagens: [ViagemObservada], futuras: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(viagens, id: \.id) { viagem in
                if viagem.id != viagens.first?.id {
                    Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
                }
                linha(viagem, futura: futuras)
                    .onAppear {
                        if !futuras, viagem.id == viagens.last?.id { viewModel.loadMoreCiclos() }
                    }
            }
        }
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding(.horizontal, Espaco.g + 2)
    }

    /// Anteriores mostram o que foi gasto; próximas, o total da viagem.
    private func linha(_ viagem: ViagemObservada, futura: Bool) -> some View {
        let valor = futura ? viagem.valorTotal : viagem.gastoTotalGravado
        return HStack(alignment: .center, spacing: Espaco.m) {
            Button { abrir(viagem) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(rotaCodigos(origem: origem, destino: viagem.titulo))
                        .font(.headline)
                        .foregroundStyle(Tema.texto)
                    Text(cidadeEPeriodo(viagem))
                        .font(.subheadline)
                        .foregroundStyle(Tema.textoFraco)
                        .lineLimit(2)
                    if let compartilhada = MembrosNaTela.textoDoCartao(pessoas: viagem.pessoas) {
                        Text(compartilhada)
                            .font(.footnote)
                            .foregroundStyle(Tema.textoFraco)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(cidadeEPeriodo(viagem)), \(futura ? "total de" : "gastou") \(formatarBRLCurto(valor))"
                                + (MembrosNaTela.textoDoCartao(pessoas: viagem.pessoas).map { ". \($0)" } ?? ""))

            VStack(alignment: .trailing, spacing: 2) {
                Text(formatarBRLCurto(valor))
                    .font(.body)
                    .monospacedDigit()
                    .foregroundStyle(Tema.texto)
                    .accessibilityHidden(true)
                if !futura {
                    Button("PDF") { abrirRota(.fecharViagem(viagem.id)) }
                        .font(.subheadline)
                        .foregroundStyle(Tema.marcaTexto)
                        .buttonStyle(.plain)
                        .accessibilityLabel("PDF de \(nomeCidade(viagem.titulo))")
                }
            }
        }
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m)
        .contextMenu { acoes(viagem) }
    }

    @ViewBuilder
    private func acoes(_ viagem: ViagemObservada) -> some View {
        Button { abrir(viagem) } label: { Label("Abrir viagem", systemImage: "list.bullet") }
        Button { abrirRota(.fecharViagem(viagem.id)) } label: { Label("Fechar viagem e PDF", systemImage: "doc.text") }
    }

    private var vazio: some View {
        VStack(alignment: .leading, spacing: Espaco.m) {
            Text("Nenhuma viagem ainda")
                .font(.body)
                .foregroundStyle(Tema.textoFraco)
            BotaoPrincipal("Nova viagem") { abrirRota(.novaViagem) }
        }
        .padding(Espaco.g)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding(.horizontal, Espaco.g + 2)
        .padding(.top, 28)
    }
}

/// Detalhe de uma viagem aberta em Viagens: os gastos dela (tela 12, com o
/// ciclo aberto) e as ações da viagem. Não troca a viagem do início.
struct DetalheViagemView: View {
    let cicloId: UUID
    let hoje: Date

    @EnvironmentObject private var viewModel: CiclosViewModel
    @EnvironmentObject private var errorManager: ErrorManager
    @Environment(\.abrirRota) private var abrirRota
    @Environment(\.dismiss) private var dismiss
    @State private var editando: CicloSoftex?
    @State private var lancando: CicloSoftex?
    @State private var importandoFatura: CicloSoftex?
    @State private var confirmarExclusao = false
    @State private var confirmarSaida = false
    /// Ainda havia alterações não enviadas ao sair: quantas (pergunta "Sair assim mesmo?").
    @State private var pendenciasAoSair: Int?
    @StateObject private var participantes = ParticipantesDaViagemViewModel()
    @ObservedObject private var rede = NetworkMonitor.shared

    private var ciclo: CicloSoftex? { viewModel.ciclo(id: cicloId) }

    var body: some View {
        TodosGastosView(cicloId: cicloId, mostrarReembolso: true)
            .toolbar {
                // Viagem compartilhada: só o dono convida.
                if let ciclo, ConviteDaViagem.podeConvidar(ciclo) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { abrirRota(.convidar(ciclo.id)) } label: {
                            Image(systemName: "person.badge.plus")
                        }
                        .tint(Tema.marcaTexto)
                        .accessibilityLabel("Convidar")
                    }
                }
                if let ciclo {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { lancando = ciclo } label: { Label("Lançar gasto", systemImage: "plus") }
                            Button { importandoFatura = ciclo } label: {
                                Label("Importar fatura do cartão", systemImage: "doc.badge.arrow.up")
                            }
                            Button { abrirRota(.fecharViagem(ciclo.id)) } label: {
                                Label("Fechar viagem e PDF", systemImage: "doc.text")
                            }
                            // Só em viagem com grupo: sem grupo o menu fica como antes.
                            if GrupoDaViagem.participantes(ciclo) != nil {
                                Button { abrirRota(.dividirViagem(ciclo.id)) } label: {
                                    Label("Dividir a viagem", systemImage: "person.2")
                                }
                            }
                            let acoes = AcoesDaViagem(ciclo)
                            // Viagem compartilhada: a lista de quem está nela.
                            if acoes.quemEsta {
                                Button { abrirRota(.quemEstaNaViagem(ciclo.id)) } label: {
                                    Label(MembrosNaTela.tituloLista, systemImage: "person.3")
                                }
                            }
                            // Convidado não edita nem apaga a viagem (o
                            // `CiclosViewModel` recusaria com "Só quem criou...")
                            // e, no lugar, sai dela. O dono nunca vê "Sair".
                            if acoes.editarEApagar {
                                Button { editando = ciclo } label: { Label("Editar viagem", systemImage: "pencil") }
                                Button(role: .destructive) { confirmarExclusao = true } label: {
                                    Label("Excluir viagem", systemImage: "trash")
                                }
                            }
                            if acoes.sair {
                                Button(role: .destructive) { confirmarSaida = true } label: {
                                    // Desligado sem internet, com o motivo embaixo.
                                    Label("Sair da viagem", systemImage: "rectangle.portrait.and.arrow.right")
                                    if let motivo = AcoesDaViagem.motivoDesligada(conectado: rede.isConnected) {
                                        Text(motivo)
                                    }
                                }
                                .disabled(!AcoesDaViagem.ligada(conectado: rede.isConnected) || participantes.ocupado)
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Ações da viagem")
                    }
                }
            }
            .onAppear {
                if let ciclo { viewModel.garantirAtual(ciclo) }
            }
            .fullScreenCover(item: $editando) { ciclo in
                NewCicloView(ciclo: ciclo)
                    .environmentObject(viewModel)
                    .environmentObject(errorManager)
            }
            .fullScreenCover(item: $lancando) { ciclo in
                LancarGastoView(ciclo: ciclo, hoje: hoje, comFoto: false)
                    .environmentObject(viewModel)
                    .environmentObject(errorManager)
            }
            .sheet(item: $importandoFatura) { ciclo in
                // Criação de gasto pelo caminho existente (§2.5): `garantirAtual`
                // + `createNewGasto`, nada de `dia.gastos.append`.
                ImportarFaturaView(ciclo: ciclo) { compra, dia in
                    viewModel.garantirAtual(ciclo)
                    try await viewModel.createNewGasto(
                        title: ImportarFaturaViewModel.tituloDoGasto(compra),
                        value: compra.valor,
                        dia: dia,
                        categoria: compra.categoria
                    )
                }
                .environmentObject(viewModel)
                .environmentObject(errorManager)
            }
            .confirmationDialog("Excluir \(ciclo.map { nomeCidade($0.titulo) } ?? "viagem")?",
                                isPresented: $confirmarExclusao, titleVisibility: .visible) {
                Button("Excluir viagem", role: .destructive) { excluir() }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("A viagem e todos os gastos dela serão apagados.")
            }
            .confirmationDialog("Sair da viagem?", isPresented: $confirmarSaida, titleVisibility: .visible) {
                Button("Sair da viagem", role: .destructive) { sair(aceitarPendencias: false) }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text(MembrosNaTela.mensagemSair)
            }
            .confirmationDialog("Sair assim mesmo?",
                                isPresented: Binding(get: { pendenciasAoSair != nil },
                                                     set: { if !$0 { pendenciasAoSair = nil } }),
                                titleVisibility: .visible) {
                Button("Sair assim mesmo", role: .destructive) { sair(aceitarPendencias: true) }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text(MembrosNaTela.mensagemPendenciasAoSair(pendenciasAoSair ?? 0))
            }
    }

    private func sair(aceitarPendencias: Bool) {
        guard let ciclo else { return }
        pendenciasAoSair = nil
        Task {
            switch await participantes.sair(de: ciclo, ciclos: viewModel, aceitarPendencias: aceitarPendencias) {
            case .saiu:
                dismiss()
            case .pendencias(let n):
                pendenciasAoSair = n
            case .naoSaiu:
                if let erro = participantes.erro {
                    errorManager.show(title: "Não deu certo", message: erro)
                    participantes.limparErro()
                }
            }
        }
    }

    private func excluir() {
        guard let ciclo else { return }
        Task {
            do {
                try await viewModel.deleteCiclo(ciclo: ciclo)
                dismiss()
            } catch {
                errorManager.show(error: error)
            }
        }
    }
}
