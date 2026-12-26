import SwiftUI
import SwiftData

/// Início (telas 3, 5, 6 e 7): passagem da viagem do dia, pendências, gastos
/// de hoje e o rodapé para lançar. O avatar abre o menu que substitui as abas.
struct InicioView: View {
    /// "Hoje" vindo do `MainView`, que acompanha a virada do dia (o demo fixa uma data).
    let hoje: Date
    /// O ciclo ainda não tem origem cadastrada; sem ela a passagem mostra só o destino.
    var origem: String? = nil
    let usuario: UsuarioMenu

    @EnvironmentObject private var viewModel: CiclosViewModel
    @Environment(\.abrirRota) private var abrirRota

    @State private var menuAberto: Bool
    @State private var lancamento: Lancamento?
    @State private var viagemEmEdicao: CicloSoftex?
    @State private var diaTocado: DiaResumo?
    /// Fila "sem viagem" do Apple Pay (§1.5): vem do JSON, não do SwiftData.
    @State private var comprasFila: [CompraAguardandoViagem] = []
    @State private var filaAberta = false

    init(hoje: Date, origem: String? = nil, usuario: UsuarioMenu, menuInicial: Bool = false,
         lancamentoInicial: Lancamento? = nil) {
        self.hoje = hoje
        self.origem = origem
        self.usuario = usuario
        _menuAberto = State(initialValue: menuInicial)
        _lancamento = State(initialValue: lancamentoInicial)
    }

    var body: some View {
        let ciclo = viewModel.cicloInicioEm(hoje)
        // O fuso do aparelho lido agora (a cada render), nunca guardado.
        let calendario = DiaDoCalendario.calendarioDoAparelho()
        let observada: ViagemObservada? = viewModel.viagensObservadasProntas
            ? viagemDoInicio(viewModel.viagensObservadas, hoje: hoje, calendario: calendario)
            : nil
        let observadaDoCiclo: ViagemObservada? = observada?.id == ciclo?.id ? observada : nil
        let resumo = observadaDoCiclo.map { ResumoViagem(observada: $0, hoje: hoje, calendario: calendario) }
            ?? ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: calendario)

        VStack(spacing: 0) {
            barraTopo
            ZStack(alignment: .top) {
                conteudo(ciclo: ciclo, resumo: resumo, observada: observadaDoCiclo)
                if menuAberto {
                    menu
                }
            }
        }
        .background(Tema.fundo.ignoresSafeArea())
        .fullScreenCover(item: $lancamento) { item in
            LancarGastoView(ciclo: item.ciclo, hoje: hoje, comFoto: item.comFoto,
                            etapaInicial: item.etapa, rascunho: item.rascunho,
                            previewCamera: item.previewCamera)
                .environmentObject(viewModel)
        }
        .fullScreenCover(item: $viagemEmEdicao) { ciclo in
            NewCicloView(ciclo: ciclo)
                .environmentObject(viewModel)
        }
        .sheet(isPresented: $filaAberta) {
            ComprasSemViagemView(compras: comprasFila) { recarregarFila() }
                .environmentObject(viewModel)
        }
        // `hoje` muda na virada do dia e ao voltar para o app (MainView):
        // recarrega a fila, que pode ter recebido compras em segundo plano.
        .task(id: hoje) { recarregarFila() }
    }

    // MARK: Topo

    private var barraTopo: some View {
        HStack {
            HStack(spacing: Espaco.p) {
                SimboloBilhete()
                Text("SoftSpend")
                    .foregroundStyle(Tema.texto)
            }
            .font(.title3.weight(.bold))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Spacer()

            Button {
                withAnimation(.snappy(duration: 0.25)) { menuAberto.toggle() }
            } label: {
                AvatarIniciais(usuario: usuario, destacado: menuAberto)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(menuAberto ? "Fechar menu da conta" : "Menu da conta")
        }
        .padding(.horizontal, 20)
        .padding(.top, Espaco.p)
        .padding(.bottom, Espaco.m)
    }

    // MARK: Menu

    private var menu: some View {
        ZStack(alignment: .top) {
            Tema.fundo
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { fecharMenu() }
                .accessibilityHidden(true)
            MenuAvatar(usuario: usuario) { rota in
                fecharMenu()
                abrirRota(rota)
            } aoSair: {
                menuAberto = false
                AuthService.shared.logout()
            }
            .padding(.horizontal, Espaco.g + 2)
        }
        .transition(.opacity)
    }

    private func fecharMenu() {
        withAnimation(.snappy(duration: 0.25)) { menuAberto = false }
    }

    // MARK: Conteúdo por estado

    @ViewBuilder
    private func conteudo(ciclo: CicloSoftex?, resumo: ResumoViagem,
                          observada: ViagemObservada?) -> some View {
        if let ciclo, resumo.estado != .semViagem {
            comViagem(ciclo: ciclo, resumo: resumo, observada: observada)
        } else if viewModel.isLoading && viewModel.allCiclos.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            semViagem
        }
    }

    private var semViagem: some View {
        VStack {
            avisoFila
            VStack {
                Spacer()
                VStack(spacing: Espaco.p) {
                    Image(systemName: "airplane")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Tema.marca)
                        .padding(.bottom, Espaco.p)
                        .accessibilityHidden(true)
                    Text("Nenhuma viagem agora")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Tema.texto)
                    Text("Crie a viagem antes de sair para acompanhar quanto ainda dá para gastar a cada dia.")
                        .font(.body)
                        .foregroundStyle(Tema.textoFraco)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Espaco.g + 8)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity)
                .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.passagem, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Raio.passagem, style: .continuous)
                        .strokeBorder(Tema.borda, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                .accessibilityElement(children: .combine)
                Spacer()
                Spacer()
            }
            .padding(.horizontal, Espaco.g + 2)
        }
        .larguraLegivel()
        .safeAreaInset(edge: .bottom) {
            rodape { BotaoPrincipal("Nova viagem") { abrirRota(.novaViagem) } }
        }
    }

    private func comViagem(ciclo: CicloSoftex, resumo: ResumoViagem,
                           observada: ViagemObservada?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                CartaoPassagem(resumo: resumo, origem: origem, destino: ciclo.titulo,
                               periodo: periodo(resumo)) { dia in
                    withAnimation(.snappy) { diaTocado = diaTocado?.id == dia.id ? nil : dia }
                }
                .padding(.horizontal, Espaco.g + 2)

                if let diaTocado {
                    totalDoDia(diaTocado)
                        .padding(.horizontal, Espaco.g + 2)
                        .padding(.top, Espaco.p)
                        .transition(.opacity)
                }

                avisoFila

                switch resumo.estado {
                case .antes:
                    cabecalho("Antes de viajar")
                    dicas
                case .durante:
                    alerta(resumo)
                    cabecalho("Hoje") {
                        Button("Todos os gastos") { abrirRota(.todosGastos(filtro: .todos)) }
                            .font(.body)
                            .foregroundStyle(Tema.marcaTexto)
                    }
                    listaHoje(ciclo, observada: observada)
                case .encerrada:
                    alerta(resumo)
                case .semViagem:
                    EmptyView()
                }
            }
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .scrollIndicators(.hidden)
        // Task própria: se o SwiftUI cancelar a tarefa do gesto (a tela se
        // redesenha no meio), o envio não morre antes de sair.
        .refreshable { await Task { await SyncManager.shared.sync(forcar: true) }.value }
        .safeAreaInset(edge: .bottom) {
            rodape { botoesRodape(ciclo: ciclo, estado: resumo.estado) }
        }
        .task(id: diaTocado?.id) {
            guard diaTocado != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.snappy) { diaTocado = nil }
        }
    }

    @ViewBuilder
    private func botoesRodape(ciclo: CicloSoftex, estado: EstadoViagem) -> some View {
        switch estado {
        case .antes:
            // Convidado da viagem compartilhada não edita a viagem.
            if !ciclo.ehConvidado {
                BotaoSecundario("Editar viagem") { viagemEmEdicao = ciclo }
            }
        case .encerrada:
            BotaoPrincipal("Fechar viagem") { abrirRota(.fecharViagem(ciclo.id)) }
        default:
            HStack(spacing: Espaco.p) {
                BotaoPrincipal("Fotografar comprovante") { lancar(em: ciclo, comFoto: true) }
                BotaoSecundario(simbolo: "plus", rotulo: "Lançar sem foto") { lancar(em: ciclo, comFoto: false) }
            }
        }
    }

    private func rodape<C: View>(@ViewBuilder _ conteudo: () -> C) -> some View {
        conteudo()
            .padding(.horizontal, Espaco.g + 2)
            .padding(.top, Espaco.p)
            .padding(.bottom, Espaco.p)
            .larguraLegivel()
            .background(Tema.fundo)
    }

    // MARK: Peças

    @ViewBuilder
    private func alerta(_ resumo: ResumoViagem) -> some View {
        if !resumo.semComprovante.isEmpty {
            AlertaPendencia(quantidade: resumo.semComprovante.count) {
                abrirRota(.todosGastos(filtro: .semComprovante))
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.top, Espaco.g)
        }
    }

    /// Aviso da fila "sem viagem" do Apple Pay (§1.5), no padrão de
    /// `AlertaPendencia`. O toque abre a folha com as compras esperando.
    @ViewBuilder
    private var avisoFila: some View {
        if !comprasFila.isEmpty {
            AlertaPendencia(quantidade: comprasFila.count,
                            texto: textoComprasApplePay(comprasFila.count),
                            rotulo: "Ver",
                            dica: "Ver as compras") {
                filaAberta = true
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.top, Espaco.g)
        }
    }

    private func cabecalho(_ titulo: String) -> some View {
        cabecalho(titulo) { EmptyView() }
    }

    private func cabecalho<Acao: View>(_ titulo: String, @ViewBuilder acao: () -> Acao) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(titulo)
                .font(.title3.weight(.bold))
                .foregroundStyle(Tema.texto)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Espaco.p)
            acao()
        }
        .padding(.horizontal, Espaco.g + 10)
        .padding(.top, 28)
        .padding(.bottom, Espaco.m)
    }

    private var dicas: some View {
        listaAgrupada([
            "Fotografe todo comprovante na hora, mesmo os pequenos.",
            "Táxi e aplicativo: peça o recibo por e-mail.",
        ], id: \.self) { dica in
            Text(dica)
                .font(.body)
                .foregroundStyle(Tema.texto)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Espaco.g)
                .padding(.vertical, Espaco.m + 2)
        }
    }

    @ViewBuilder
    private func listaHoje(_ ciclo: CicloSoftex, observada: ViagemObservada?) -> some View {
        let gastos = gastosDeHoje(ciclo, observada: observada)
        if gastos.isEmpty {
            Text("Nenhum gasto hoje")
                .font(.body)
                .foregroundStyle(Tema.textoFraco)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Espaco.g)
                .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
                .padding(.horizontal, Espaco.g + 2)
        } else {
            listaAgrupada(gastos, id: \.id, recuoDivisoria: 64) { gasto in
                Button { abrirRota(.detalheGasto(gasto.id)) } label: {
                    LinhaGasto(observado: gasto)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Apagar gasto", systemImage: "trash", role: .destructive) {
                        apagar(gasto, em: ciclo)
                    }
                }
            }
        }
    }

    private func listaAgrupada<Item, ID: Hashable, Linha: View>(
        _ itens: [Item], id: KeyPath<Item, ID>, recuoDivisoria: CGFloat = 0,
        @ViewBuilder linha: @escaping (Item) -> Linha
    ) -> some View {
        VStack(spacing: 0) {
            // Identidade pelo id do item: as linhas não se confundem depois de apagar um gasto.
            ForEach(itens, id: id) { item in
                if item[keyPath: id] != itens.first?[keyPath: id] {
                    Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, recuoDivisoria)
                }
                linha(item)
            }
        }
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding(.horizontal, Espaco.g + 2)
    }

    private func totalDoDia(_ dia: DiaResumo) -> some View {
        let texto: String
        if dia.futuro {
            texto = "\(diaPorExtenso(dia.data)): ainda não chegou"
        } else if dia.estourou {
            texto = "\(diaPorExtenso(dia.data)): gastou \(formatarBRL(dia.gasto)), passou \(formatarBRLCurto(dia.passou))"
        } else {
            texto = "\(diaPorExtenso(dia.data)): gastou \(formatarBRL(dia.gasto))"
        }
        return Text(texto)
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(dia.estourou && !dia.futuro ? Tema.estouro : Tema.textoFraco)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    // MARK: Dados e ações

    /// Relê a fila "sem viagem" do usuário logado (§1.5). `UsuarioSalvo` cobre
    /// o app acordado pela ação antes do `checkAuthentication` encher
    /// `currentUser`; sem usuário, esconde o aviso.
    private func recarregarFila() {
        guard let userId = AuthService.shared.currentUser?.id ?? UsuarioSalvo.id() else {
            comprasFila = []
            return
        }
        comprasFila = ComprasAguardandoViagem.shared.ler(userId: userId)
            .sorted { $0.recebidaEm > $1.recebidaEm }
    }

    private func periodo(_ resumo: ResumoViagem) -> String {
        guard let ini = resumo.dias.first?.data, let fim = resumo.dias.last?.data else { return "" }
        return periodoPorExtenso(de: ini, ate: fim)
    }

    /// Gastos não apagados do dia de hoje no ciclo do início, do mais recente ao mais antigo.
    /// Com o observador pronto eles já chegam como valores; o caminho com o
    /// `@Model` fica só de fallback antes da primeira leitura.
    private func gastosDeHoje(_ ciclo: CicloSoftex, observada: ViagemObservada?) -> [GastoObservado] {
        let hojeDia = DiaCivil(instante: hoje, fuso: DiaDoCalendario.fusoDoAparelho())
        if let observada {
            return observada.dias
                .filter { $0.data == hojeDia }
                .flatMap(\.gastos)
                .sorted { $0.criadoEm > $1.criadoEm }
        }
        return (ciclo.dias ?? [])
            .filter { $0.deletadoEm == nil && $0.diaCivil == hojeDia }
            .flatMap(\.gastos)
            .filter { $0.deletadoEm == nil }
            .sorted { $0.criadoEm > $1.criadoEm }
            .map { GastoObservado(gasto: $0) }
    }

    private func lancar(em ciclo: CicloSoftex, comFoto: Bool) {
        viewModel.garantirAtual(ciclo)
        lancamento = Lancamento(ciclo: ciclo, comFoto: comFoto)
    }

    private func apagar(_ gasto: GastoObservado, em ciclo: CicloSoftex) {
        let id = gasto.id
        Task {
            do {
                // A releitura depois de um envio pode trocar o `atualCiclo`
                // antes desta tarefa; sem nenhum `await` entre este ajuste e
                // o `deleteGasto`, a exclusão vale para a viagem desta tela.
                viewModel.garantirAtual(ciclo)
                try await viewModel.deleteGasto(gastoID: id)
            } catch {
                viewModel.errorManager?.show(error: error)
            }
        }
    }
}

/// Lançamento de gasto aberto a partir do rodapé do início.
struct Lancamento: Identifiable {
    let id = UUID()
    let ciclo: CicloSoftex
    /// "Fotografar comprovante" (consentimento → câmera) ou "+" (direto no confirmar).
    let comFoto: Bool
    /// Etapa e rascunho fixos, só para o modo de demonstração.
    var etapa: LancarGastoView.Etapa? = nil
    var rascunho: RascunhoGasto? = nil
    var previewCamera: UIImage? = nil
}

/// Símbolo do logo: bilhete roxo cheio com os dois recortes laterais.
struct SimboloBilhete: View {
    /// Largura no tamanho de texto padrão; acompanha o Dynamic Type.
    var largura: CGFloat = 24
    @ScaledMetric(relativeTo: .title3) private var escala: CGFloat = 1

    var body: some View {
        let largura = self.largura * escala
        let altura = largura * 0.66
        RoundedRectangle(cornerRadius: largura * 0.18, style: .continuous)
            .fill(Tema.marca)
            .frame(width: largura, height: altura)
            .mask {
                ZStack {
                    Rectangle()
                    HStack {
                        Circle().frame(width: altura * 0.36, height: altura * 0.36).offset(x: -altura * 0.18)
                        Spacer()
                        Circle().frame(width: altura * 0.36, height: altura * 0.36).offset(x: altura * 0.18)
                    }
                    .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .accessibilityHidden(true)
    }
}
