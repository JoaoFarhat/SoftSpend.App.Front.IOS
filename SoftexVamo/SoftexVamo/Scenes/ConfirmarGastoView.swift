import SwiftUI
import UIKit

// MARK: - Fluxo de lançamento

/// Lançar gasto a partir do início: consentimento (tela 8, só na primeira vez)
/// → câmera (tela 9) → confirmar (tela 10). O "+" começa direto no confirmar.
struct LancarGastoView: View {
    enum Etapa { case consentimento, camera, confirmar }

    let ciclo: CicloSoftex
    let hoje: Date
    /// Imagem no lugar da câmera (modo de demonstração).
    var previewCamera: UIImage? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var etapa: Etapa
    @State private var rascunho: RascunhoGasto
    @AppStorage(PreferenciaTema.chave) private var temaEscolhido: PreferenciaTema = .automatico
    /// Começou pela câmera: o "voltar" do confirmar é "Refazer foto".
    private let comFoto: Bool

    init(ciclo: CicloSoftex, hoje: Date, comFoto: Bool,
         etapaInicial: Etapa? = nil, rascunho: RascunhoGasto? = nil, previewCamera: UIImage? = nil) {
        self.ciclo = ciclo
        self.hoje = hoje
        self.comFoto = comFoto
        self.previewCamera = previewCamera
        let inicial: Etapa
        if let etapaInicial {
            inicial = etapaInicial
        } else if !comFoto {
            inicial = .confirmar
        } else {
            inicial = Consentimento.leituraAutomatica == nil ? .consentimento : .camera
        }
        _etapa = State(initialValue: inicial)
        let hojeDia = DiaCivil(instante: hoje, fuso: DiaDoCalendario.fusoDoAparelho())
        _rascunho = State(initialValue: rascunho ?? RascunhoGasto(dia: diaDeHoje(ciclo, hoje: hojeDia),
                                                                  moeda: ciclo.moeda))
    }

    var body: some View {
        Group {
            switch etapa {
            case .consentimento:
                ConsentimentoLeituraView { permitiu in
                    Consentimento.leituraAutomatica = permitiu
                    etapa = .camera
                }
            case .camera:
                CameraComprovanteView(aoFechar: fecharCamera, aoEscolher: receber, previewFixo: previewCamera)
            case .confirmar:
                ConfirmarGastoView(
                    rascunho: rascunho, ciclo: ciclo, hoje: hoje,
                    rotuloVoltar: comFoto ? "Refazer foto" : "Cancelar",
                    aoVoltar: {
                        if comFoto {
                            rascunho.cancelarLeitura()
                            etapa = .camera
                        } else {
                            dismiss()
                        }
                    },
                    aoSalvar: { dismiss() }
                )
            }
        }
        // A câmera é sempre escura, nos dois temas (barra de status clara). Fora
        // dela volta ao tema do aparelho: `nil` não desfaz o `.dark` na apresentação.
        .preferredColorScheme(etapa == .camera ? .dark : temaDoAparelho)
        .background((etapa == .camera ? Color.black : Tema.fundo).ignoresSafeArea())
        .presentationBackground(etapa == .camera ? Color.black : Tema.fundo)
        .onDisappear { rascunho.cancelarLeitura() }
    }

    /// Tema fora da câmera: o escolhido em Perfil e ajustes; em "Automático", o
    /// do sistema (o da tela, que não sofre o `preferredColorScheme` da janela).
    private var temaDoAparelho: ColorScheme {
        if let escolhido = temaEscolhido.esquema { return escolhido }
        let cena = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene
        return cena?.screen.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    private func receber(_ resultado: ResultadoComprovante) {
        switch resultado {
        case .foto(let imagem):
            rascunho.receberImagem(imagem, ler: true)
        case .arquivo(let url):
            rascunho.receberArquivo(url, ler: true)
        case .semFoto:
            rascunho.removerComprovante()
        }
        etapa = .confirmar
    }

    /// O "✕" da câmera volta ao confirmar se já passou por ele; senão fecha.
    private func fecharCamera() {
        if rascunho.temComprovante || !rascunho.titulo.isEmpty || !rascunho.valorTexto.isEmpty {
            etapa = .confirmar
        } else {
            dismiss()
        }
    }
}

/// Dia do ciclo que é a data `hoje`; senão o primeiro dia.
func diaDeHoje(_ ciclo: CicloSoftex, hoje: DiaCivil) -> DiaSoftex? {
    let dias = diasValidos(ciclo)
    return dias.first { $0.diaCivil == hoje } ?? dias.first
}

/// "23/07" da data em que o instante `data` cai no `fuso` (de quem chama,
/// sem padrão), independente do idioma do aparelho.
nonisolated func dataCurta(_ data: Date, fuso: TimeZone) -> String {
    dataCurta(DiaCivil(instante: data, fuso: fuso))
}

/// "23/07" de uma data de calendário.
nonisolated func dataCurta(_ dia: DiaCivil) -> String {
    String(format: "%02d/%02d", dia.dia, dia.mes)
}

// MARK: - Tela 10

/// Confirmar gasto: o que foi lido (ou nada, sem foto) para corrigir e salvar.
/// Também é a edição do gasto, a partir do detalhe.
struct ConfirmarGastoView: View {
    @Bindable var rascunho: RascunhoGasto
    let ciclo: CicloSoftex
    let hoje: Date
    let rotuloVoltar: String
    let aoVoltar: () -> Void
    let aoSalvar: () -> Void

    /// A data de hoje no fuso do aparelho, lido na hora da conta.
    private var hojeDia: DiaCivil { DiaCivil(instante: hoje, fuso: DiaDoCalendario.fusoDoAparelho()) }

    @EnvironmentObject private var viewModel: CiclosViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var foco: Campo?
    @State private var adicionandoComprovante = false
    @State private var opcoesComprovante = false
    /// Foto anexada antes de o usuário responder sobre a leitura automática (tela 8 em folha).
    @State private var fotoAguardandoConsentimento: ResultadoComprovante?
#if DEBUG
    @State private var copiandoLeitura = false
    @State private var avisoCopiaLeitura: String?
#endif

    @ScaledMetric(relativeTo: .largeTitle) private var tamanhoValor: CGFloat = 38
    @ScaledMetric(relativeTo: .body) private var larguraMiniatura: CGFloat = 52

    private enum Campo: Hashable { case valor, cotacao, descricao, parte(String) }

    var body: some View {
        VStack(spacing: 0) {
            barraTopo
            ScrollView {
                VStack(alignment: .leading, spacing: Espaco.m) {
                    cabecalho
                    linhaCotacao
#if DEBUG
                    botaoCopiarLeitura
#endif
                    if let erroValor = rascunho.erroValor {
                        Text(erroValor)
                            .font(.footnote)
                            .foregroundStyle(Tema.alertaTexto)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let aviso = rascunho.aviso {
                        Text(aviso)
                            .font(.footnote)
                            .foregroundStyle(Tema.alertaTexto)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    campoDescricao
                    // Sem campo de hora: o servidor não guarda hora do gasto, e a da tela era só a hora
                    // em que o lançamento abriu (decisão do usuário de 10/11).
                    campoData
                    categorias
                    // Em todo gasto (novo, edição, "Lançar de novo"), com ou sem grupo.
                    campoQuemPagou
                    // Só em viagem com grupo: sem grupo a tela fica como antes.
                    secaoDivisao
                    faixaSobra
                }
                .padding(.horizontal, Espaco.g + 2)
                .padding(.bottom, Espaco.g)
                .larguraLegivel()
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Tema.fundo.ignoresSafeArea())
        .anunciarErro(rascunho.aviso, tentativa: rascunho.tentativasComErro)
        // Gasto novo em outra moeda: pede a sugestão da cotação. Na edição a
        // cotação guardada já está fixada e nada é buscado (regra 4).
        .task { rascunho.prepararCotacao() }
        .safeAreaInset(edge: .bottom) {
            BotaoPrincipal(rascunho.editando ? "Salvar alterações" : "Salvar gasto", acao: salvar)
                .disabled(!rascunho.podeSalvar)
                .opacity(rascunho.podeSalvar ? 1 : 0.45)
                .padding(.horizontal, Espaco.g + 2)
                .padding(.vertical, Espaco.p)
                .larguraLegivel()
                .background(Tema.fundo)
        }
        .escolherComprovante(isPresented: $adicionandoComprovante) { resultado in
            // Gasto novo (pelo "+"): a foto anexada aqui também é lida (10/11: só o caminho da
            // câmera lia). Na edição, não: a leitura trocaria o que já foi salvo.
            if case .semFoto = resultado { return }
            if !rascunho.editando, Consentimento.leituraAutomatica == nil {
                fotoAguardandoConsentimento = resultado
            } else {
                anexar(resultado)
            }
        }
        .sheet(isPresented: Binding(get: { fotoAguardandoConsentimento != nil },
                                    set: { if !$0 { liberarFotoAguardando() } })) {
            ConsentimentoLeituraView { permitiu in
                Consentimento.leituraAutomatica = permitiu
                liberarFotoAguardando()
            }
            .presentationBackground(Tema.fundo)
        }
        .confirmationDialog("Comprovante", isPresented: $opcoesComprovante, titleVisibility: .hidden) {
            Button("Trocar comprovante") { adicionandoComprovante = true }
            Button("Remover comprovante", role: .destructive) { rascunho.removerComprovante() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    // MARK: Topo

    private var barraTopo: some View {
        HStack {
            Button(action: aoVoltar) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").fontWeight(.semibold)
                    Text(rotuloVoltar)
                }
                .frame(minHeight: 44)
            }
            .foregroundStyle(Tema.marcaTexto)
            Spacer()
        }
        .font(.body)
        .padding(.horizontal, Espaco.g + 2)
    }

    private var cabecalho: some View {
        HStack(alignment: .center, spacing: Espaco.m) {
            miniatura
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if rascunho.lendo {
                        ProgressView().controlSize(.mini)
                    }
                    Text(textoStatus)
                        .font(.subheadline)
                        .foregroundStyle(Tema.textoFraco)
                        .fixedSize(horizontal: false, vertical: true)
                }
                campoValor
            }
        }
        .padding(.top, Espaco.p)
    }

    private var textoStatus: String {
        // O consentimento aparece uma vez só; o aviso de para onde a foto vai fica em toda leitura (10/11).
        if rascunho.lendo { return "Lendo o comprovante com IA" }
        if rascunho.leuComprovante { return "Lido do comprovante. Confira." }
        if rascunho.editando { return "Editar gasto" }
        if rascunho.temComprovante { return "Comprovante anexado" }
        return "Novo gasto"
    }

    @ViewBuilder
    private var miniatura: some View {
        let forma = RoundedRectangle(cornerRadius: Raio.selo, style: .continuous)
        let altura = larguraMiniatura * 1.3
        Button {
            if rascunho.temComprovante { opcoesComprovante = true } else { adicionandoComprovante = true }
        } label: {
            Group {
                if let imagem = rascunho.imagem {
                    Image(uiImage: imagem).resizable().scaledToFill()
                } else if rascunho.temComprovante && rascunho.comprovanteEhPdf {
                    Tema.superficie2.overlay {
                        Image(systemName: "doc.fill").foregroundStyle(Tema.textoFraco)
                    }
                } else if rascunho.temComprovante, let url = rascunho.urlSalva.flatMap(URL.init(string:)) {
                    AsyncImage(url: url) { fase in
                        if let img = fase.image { img.resizable().scaledToFill() } else { Tema.superficie2 }
                    }
                } else {
                    Tema.superficie.overlay {
                        Image(systemName: "camera")
                            .foregroundStyle(Tema.textoFraco)
                    }
                }
            }
            .frame(width: larguraMiniatura, height: altura)
            .clipShape(forma)
            .overlay {
                forma.strokeBorder(Tema.borda, lineWidth: 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rascunho.temComprovante ? "Comprovante anexado. Trocar ou remover" : "Adicionar comprovante")
    }

    private var moedaAtual: GastoEmMoeda.Moeda? { GastoEmMoeda.moeda(codigo: rascunho.moeda) }

    private var campoValor: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            seletorMoeda
            TextField("0,00", text: Binding(
                get: { rascunho.valorTexto },
                set: { rascunho.valorTexto = $0; rascunho.marcarEditado(.valor) }
            ))
            .keyboardType(.decimalPad)
            .focused($foco, equals: .valor)
            .accessibilityLabel("Valor em \(moedaAtual?.nome.lowercased() ?? "reais")")
        }
        .font(.larga(tamanhoValor, .bold))
        .monospacedDigit()
        .minimumScaleFactor(0.6)
        .lineLimit(1)
        .foregroundStyle(Tema.texto)
    }

    /// Símbolo da moeda com o menu das moedas (vem marcada a da viagem; o
    /// Real fica sempre no topo: "lançar em reais" nunca some).
    private var seletorMoeda: some View {
        Menu {
            ForEach(GastoEmMoeda.moedas) { moeda in
                Button {
                    rascunho.trocarMoeda(moeda.codigo)
                } label: {
                    if moeda.codigo == rascunho.moeda {
                        Label(MoedaNaTela.rotulo(moeda), systemImage: "checkmark")
                    } else {
                        Text(MoedaNaTela.rotulo(moeda))
                    }
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(moedaAtual?.simbolo ?? "R$")
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Tema.textoFraco)
            }
            .frame(minWidth: MoedaNaTela.alvoToqueSeletorMoeda,
                   minHeight: MoedaNaTela.alvoToqueSeletorMoeda)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Moeda, \(moedaAtual?.nome ?? "Real")")
        .accessibilityHint("Toque para lançar em outra moeda")
    }

    // MARK: Cotação

    /// "Cotação 6,21 · = R$ 77,63": a cotação é editável com um toque; abaixo,
    /// o aviso de que ela não tem IOF (regra 6). A busca nunca mostra erro:
    /// sem sugestão, o campo fica vazio e o Salvar espera a cotação.
    @ViewBuilder
    private var linhaCotacao: some View {
        if !rascunho.emReais {
            let separarConversao = MoedaNaTela.conversaoEmLinhaSeparada(tamanho: dynamicTypeSize)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Cotação")
                        .foregroundStyle(Tema.textoFraco)
                    TextField("0,00", text: Binding(
                        get: { rascunho.cotacaoTexto },
                        set: { rascunho.editarCotacao($0) }
                    ))
                    .keyboardType(.decimalPad)
                    .focused($foco, equals: .cotacao)
                    .fixedSize()
                    .foregroundStyle(Tema.marcaTexto)
                    .accessibilityLabel("Cotação, reais por 1 \(moedaAtual?.nome.lowercased() ?? "unidade")")
                    if rascunho.buscandoCotacao {
                        ProgressView().controlSize(.mini)
                    }
                    if !separarConversao, let textoConvertido = textoConvertidoCotacao {
                        Text(textoConvertido)
                            .foregroundStyle(Tema.texto)
                    }
                    Spacer(minLength: 0)
                }
                .font(.body)
                .monospacedDigit()
                if separarConversao, let textoConvertido = textoConvertidoCotacao {
                    Text(textoConvertido)
                        .font(.body)
                        .monospacedDigit()
                        .foregroundStyle(Tema.texto)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !textoApoioCotacao.isEmpty {
                    Text(textoApoioCotacao)
                        .font(.footnote)
                        .foregroundStyle(Tema.textoFraco)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { foco = .cotacao }
        }
    }

    private var textoConvertidoCotacao: String? {
        guard rascunho.cotacao != nil else { return nil }
        return "· = \(formatarBRL(rascunho.valor))"
    }

    private var textoApoioCotacao: String {
        MoedaNaTela.textoApoioCotacao(
            origem: rascunho.origemCotacao,
            buscando: rascunho.buscandoCotacao,
            cotacaoTexto: rascunho.cotacaoTexto,
            simbolo: moedaAtual?.simbolo ?? ""
        )
    }

    // MARK: Campos

    private func anexar(_ resultado: ResultadoComprovante) {
        let ler = !rascunho.editando
        switch resultado {
        case .foto(let imagem): rascunho.receberImagem(imagem, ler: ler)
        case .arquivo(let url): rascunho.receberArquivo(url, ler: ler)
        case .semFoto: break
        }
    }

    /// Anexa a foto que esperava a resposta; se a folha fechou sem resposta, anexa sem ler.
    private func liberarFotoAguardando() {
        guard let foto = fotoAguardandoConsentimento else { return }
        fotoAguardandoConsentimento = nil
        anexar(foto)
    }

    private func caixa<C: View>(_ rotulo: String, @ViewBuilder conteudo: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(rotulo)
                .font(.subheadline)
                .foregroundStyle(Tema.textoFraco)
            conteudo()
                .font(.body)
                .foregroundStyle(Tema.texto)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    private var campoDescricao: some View {
        caixa("Descrição") {
            TextField("Ex.: almoço, táxi", text: Binding(
                get: { rascunho.titulo },
                set: { rascunho.titulo = LimiteTexto.cortarTitulo($0); rascunho.marcarEditado(.titulo) }
            ))
            .focused($foco, equals: .descricao)
            .submitLabel(.done)
        }
        .onTapGesture { foco = .descricao }
    }

    private var campoData: some View {
        Menu {
            ForEach(diasValidos(ciclo), id: \.id) { dia in
                Button {
                    rascunho.dia = dia
                } label: {
                    if dia.id == rascunho.dia?.id {
                        Label(diaComSemana(dia.diaCivil), systemImage: "checkmark")
                    } else {
                        Text(diaComSemana(dia.diaCivil))
                    }
                }
            }
        } label: {
            HStack(spacing: Espaco.p) {
                Text("Data")
                    .foregroundStyle(Tema.textoFraco)
                Spacer(minLength: Espaco.p)
                Text(rascunho.dia.map { diaComSemana($0.diaCivil) } ?? "Escolher")
                    .foregroundStyle(Tema.texto)
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Tema.textoFraco)
                    .accessibilityHidden(true)
            }
            .font(.body)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Data, \(rascunho.dia.map { diaPorExtenso($0.diaCivil) } ?? "não escolhida")")
    }

    /// "Quarta, 23/07".
    private func diaComSemana(_ dia: DiaCivil) -> String {
        "\(diaDaSemana(dia)), \(dataCurta(dia))"
    }

    private var categorias: some View {
        VStack(alignment: .leading, spacing: Espaco.p) {
            Text("Categoria")
                .font(.headline)
                .foregroundStyle(Tema.texto)
                .padding(.top, Espaco.p)
                .accessibilityAddTraits(.isHeader)
            FluxoQuebrado(espaco: Espaco.p) {
                ForEach(Categoria.allCases) { categoria in
                    chip(categoria)
                }
            }
        }
    }

    private func chip(_ categoria: Categoria) -> some View {
        let selecionada = categoria == rascunho.categoria
        return Button {
            rascunho.categoria = categoria
            rascunho.marcarEditado(.categoria)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: categoria.simboloContorno)
                    .accessibilityHidden(true)
                Text(categoria.localizedName)
            }
            .font(.body)
            .foregroundStyle(selecionada ? Tema.sobreCor : Tema.texto)
            .padding(.horizontal, Espaco.m + 2)
            .padding(.vertical, Espaco.p + 2)
            .background(selecionada ? categoria.cor : Tema.superficie2,
                        in: RoundedRectangle(cornerRadius: Raio.campo, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selecionada ? .isSelected : [])
    }

    // MARK: Quem pagou

    /// "Quem pagou" com as 4 opções (padrão "Não informado") e a ajuda embaixo.
    private var campoQuemPagou: some View {
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                ForEach(QuemPagouNaTela.opcoes, id: \.self) { opcao in
                    Button {
                        rascunho.quemPagou = opcao
                    } label: {
                        if opcao == rascunho.quemPagou {
                            Label(QuemPagouNaTela.rotulo(opcao), systemImage: "checkmark")
                        } else {
                            Text(QuemPagouNaTela.rotulo(opcao))
                        }
                    }
                }
            } label: {
                HStack(spacing: Espaco.p) {
                    Text(QuemPagouNaTela.tituloCampo)
                        .foregroundStyle(Tema.textoFraco)
                    Spacer(minLength: Espaco.p)
                    Text(QuemPagouNaTela.rotulo(rascunho.quemPagou))
                        .foregroundStyle(Tema.texto)
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Tema.textoFraco)
                        .accessibilityHidden(true)
                }
                .font(.body)
                .frame(minHeight: QuemPagouNaTela.alvoToque)
                .padding(.horizontal, Espaco.g)
                .padding(.vertical, Espaco.p)
                .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(QuemPagouNaTela.rotuloAcessivel(rascunho.quemPagou))
            .accessibilityHint("Toque para escolher quem pagou")
            Text(QuemPagouNaTela.ajuda)
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Espaco.p)
    }

    // MARK: Divisão (viagem com grupo)

    /// "Pagou" e "Dividir entre" (partes iguais ou valores). Não existe em
    /// viagem sem grupo; divisão que esta versão não lê só ganha um aviso.
    @ViewBuilder
    private var secaoDivisao: some View {
        if let divisao = rascunho.divisao {
            VStack(alignment: .leading, spacing: Espaco.p) {
                Text("Divisão")
                    .font(.headline)
                    .foregroundStyle(Tema.texto)
                    .padding(.top, Espaco.p)
                    .accessibilityAddTraits(.isHeader)
                campoPagou(divisao)
                Picker("Como dividir", selection: Binding(
                    get: { divisao.modo },
                    set: { novo in rascunho.divisao?.trocarModo(novo, valor: rascunho.valor) }
                )) {
                    Text("Partes iguais").tag(DivisaoDoGasto.Modo.igual)
                    Text("Valores").tag(DivisaoDoGasto.Modo.valores)
                }
                .pickerStyle(.segmented)
                Text("Dividir entre")
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(divisao.pessoas, id: \.id) { pessoa in
                        if pessoa.id != divisao.pessoas.first?.id {
                            Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
                        }
                        linhaPessoa(pessoa, divisao)
                    }
                }
                .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
                if divisao.selecionados.isEmpty {
                    Text("Marque ao menos uma pessoa.")
                        .font(.footnote)
                        .foregroundStyle(Tema.alertaTexto)
                } else if let soma = divisao.textoSoma(valor: rascunho.valor) {
                    Text(soma)
                        .font(.footnote)
                        .foregroundStyle(divisao.confere(valor: rascunho.valor) ? Tema.ok : Tema.alertaTexto)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if rascunho.divisaoIlegivel {
            Text("A divisão deste gasto foi feita numa versão mais nova do app. Ela fica como está.")
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Espaco.p)
        }
    }

    private func campoPagou(_ divisao: EdicaoDivisao) -> some View {
        Menu {
            ForEach(divisao.pessoas, id: \.id) { pessoa in
                Button {
                    rascunho.divisao?.pagoPor = pessoa.id
                } label: {
                    if pessoa.id == divisao.pagoPor {
                        Label(pessoa.nome, systemImage: "checkmark")
                    } else {
                        Text(pessoa.nome)
                    }
                }
            }
        } label: {
            HStack(spacing: Espaco.p) {
                Text("Pagou")
                    .foregroundStyle(Tema.textoFraco)
                Spacer(minLength: Espaco.p)
                Text(divisao.nome(divisao.pagoPor))
                    .foregroundStyle(Tema.texto)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Tema.textoFraco)
                    .accessibilityHidden(true)
            }
            .font(.body)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m)
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pagou, \(divisao.nome(divisao.pagoPor))")
        .accessibilityHint("Toque para escolher quem pagou")
    }

    /// Uma pessoa em "Dividir entre": marca/desmarca e, à direita, a parte
    /// dela (calculada em partes iguais, digitada em valores).
    private func linhaPessoa(_ pessoa: Participante, _ divisao: EdicaoDivisao) -> some View {
        let dentro = divisao.estaDentro(pessoa.id)
        let parteIgual = divisao.modo == .igual ? divisao.parte(de: pessoa.id, valor: rascunho.valor) : nil
        return HStack(spacing: Espaco.m) {
            Button {
                rascunho.divisao?.alternar(pessoa.id)
            } label: {
                HStack(spacing: Espaco.m) {
                    Image(systemName: dentro ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(dentro ? Tema.marcaTexto : Tema.textoFraco)
                        .accessibilityHidden(true)
                    Text(pessoa.nome)
                        .foregroundStyle(Tema.texto)
                    Spacer(minLength: Espaco.p)
                    if let parteIgual {
                        Text(formatarBRL(parteIgual))
                            .monospacedDigit()
                            .foregroundStyle(Tema.textoFraco)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(parteIgual.map { "\(pessoa.nome), \(formatarBRL($0))" } ?? pessoa.nome)
            .accessibilityAddTraits(dentro ? .isSelected : [])
            .accessibilityHint(dentro ? "Toque para tirar da divisão" : "Toque para incluir na divisão")

            if divisao.modo == .valores && dentro {
                HStack(spacing: 4) {
                    Text("R$")
                        .foregroundStyle(Tema.textoFraco)
                    TextField("0,00", text: Binding(
                        get: { rascunho.divisao?.texto(de: pessoa.id) ?? "" },
                        set: { rascunho.divisao?.editarValor(pessoa.id, $0) }
                    ))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($foco, equals: .parte(pessoa.id))
                    .frame(maxWidth: 110)
                    .accessibilityLabel("Valor de \(pessoa.nome), em reais")
                }
                .monospacedDigit()
            }
        }
        .font(.body)
        .padding(.horizontal, Espaco.g)
    }

    // MARK: Faixa da diária

    /// Só aparece quando o gasto é do dia de hoje, durante a viagem: os outros
    /// dias não têm "hoje ainda sobra".
    @ViewBuilder
    private var faixaSobra: some View {
        let resumo = ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: DiaDoCalendario.calendarioDoAparelho())
        let hojeDia = self.hojeDia
        if case .durante = resumo.estado,
           let dia = rascunho.dia, dia.diaCivil == hojeDia {
            // Na edição, o valor antigo já está no total de hoje. Tudo em
            // reais: `valor` já é o convertido quando o gasto é em outra moeda.
            let jaContado = rascunho.diaOriginal.map { $0.diaCivil == hojeDia } == true
                ? rascunho.valorAntesDaEdicao : 0
            let sobra = sobraDepois(de: rascunho.valor - jaContado, resumo: resumo)
            let passou = sobra < 0
            Group {
                if passou {
                    Text("Passa \(Text(formatarBRL(-sobra)).bold()) da diária")
                } else {
                    Text("Hoje ainda sobra \(Text(formatarBRL(sobra)).bold()) depois deste")
                }
            }
            .font(.body)
            .monospacedDigit()
            .foregroundStyle(passou ? Tema.alertaTexto : Tema.ok)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Espaco.g)
            .padding(.vertical, Espaco.m + 2)
            .background(passou ? Tema.alertaFundo : Tema.okFundo,
                        in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .padding(.top, Espaco.p)
        }
    }

#if DEBUG
    @ViewBuilder
    private var botaoCopiarLeitura: some View {
        if rascunho.imagem != nil {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    copiarLeituraParaAreaDeTransferencia()
                } label: {
                    HStack(spacing: 6) {
                        if copiandoLeitura {
                            ProgressView().controlSize(.mini)
                        }
                        Text("Copiar leitura (JSON)")
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Tema.marcaTexto)
                    .padding(.horizontal, Espaco.m)
                    .padding(.vertical, Espaco.p)
                    .background(Tema.marcaFundo, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(copiandoLeitura)
                .accessibilityHint("Copia os trechos do OCR para montar uma fixture local de nota real")

                if let avisoCopiaLeitura {
                    Text(avisoCopiaLeitura)
                        .font(.caption)
                        .foregroundStyle(Tema.textoFraco)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func copiarLeituraParaAreaDeTransferencia() {
        guard let imagem = rascunho.imagem, !copiandoLeitura else { return }
        copiandoLeitura = true
        avisoCopiaLeitura = nil

        Task {
            let leitura = await ComprovanteOCRLocal.lerCompleto(de: imagem)
            guard !leitura.trechos.isEmpty else {
                avisoCopiaLeitura = "A leitura no aparelho não encontrou texto para copiar."
                copiandoLeitura = false
                return
            }

            do {
                let nome = LeituraNotaJSON.nomeSugerido()
                let json = try LeituraNotaJSON.json(
                    nome: nome,
                    trechos: leitura.trechos,
                    linhas: leitura.linhas,
                    valor: nil,
                    data: nil,
                    lojaContem: nil
                )
                UIPasteboard.general.string = json
                avisoCopiaLeitura = "JSON copiado sem valor, data nem loja no gabarito; contém o texto da nota. Salve como \(nome).nota-real.json fora do repositório e complete o gabarito revisando a nota."
            } catch {
                avisoCopiaLeitura = "Não foi possível montar o JSON da leitura."
            }
            copiandoLeitura = false
        }
    }
#endif

    // MARK: Salvar

    private func salvar() {
        // Síncrono, antes da Task: um segundo toque não cria outro gasto.
        guard rascunho.iniciarSalvamento() else { return }
        foco = nil
        Task {
            do {
                // A releitura depois de um envio pode trocar o `atualCiclo`
                // antes desta tarefa; sem nenhum `await` entre este ajuste e
                // o `salvar`, o gasto fica na viagem desta tela.
                viewModel.garantirAtual(ciclo)
                // `salvando` volta a false dentro do `salvar` antes do dismiss.
                try await rascunho.salvar(em: viewModel)
                // Aviso de diária (tela 13): só quando o gasto é de hoje.
                if let dia = rascunho.dia, dia.diaCivil == hojeDia {
                    AvisoDiaria.verificar(ciclo: ciclo, hoje: hoje,
                                          calendario: DiaDoCalendario.calendarioDoAparelho())
                }
                // Lembrete de fim do dia (regra 7): o primeiro gasto salvo
                // numa viagem em andamento pede a permissão, se ainda não foi
                // perguntada; com a resposta, os lembretes são refeitos.
                // Lidos antes do `aoSalvar` (que fecha a tela): a tarefa não
                // toca no ambiente da view depois do dismiss.
                let cicloSalvo = ciclo
                let instante = hoje
                let vm = viewModel
                Task {
                    if await LembreteFimDoDiaApp.pedirPermissaoDepoisDoGasto(ciclo: cicloSalvo,
                                                                            hoje: instante) {
                        vm.replanejarLembretesAgora()
                    }
                }
                aoSalvar()
            } catch let erro as GastoApagado {
                rascunho.aviso = erro.localizedDescription
            } catch let erro as DiaApagado {
                rascunho.aviso = erro.localizedDescription
            } catch is FalhaComprovante {
                rascunho.aviso = "O gasto foi salvo, mas o comprovante não. Tente anexar de novo."
            } catch let erro as FotoNaoCodificou {
                // A foto ficou na tela, mas não virou JPEG: nada foi gravado;
                // o formulário fica aberto para trocar ou tirar a foto de novo.
                rascunho.aviso = erro.localizedDescription
            } catch let erro as CotacaoFaltando {
                rascunho.aviso = erro.localizedDescription
            } catch let erro as ErroDivisaoNaoFecha {
                rascunho.aviso = erro.localizedDescription
            } catch let erro as ErroSemEspaco {
                // Sem espaço + sem internet: o gasto não foi gravado e a
                // frase do erro explica o porquê; o formulário fica aberto.
                rascunho.aviso = erro.localizedDescription
            } catch {
                // A tela não tem o alerta do ErrorManager: o aviso aparece no próprio formulário.
                rascunho.aviso = "Não foi possível salvar o gasto. Tente novamente."
            }
        }
    }
}

extension Categoria {
    /// SF Symbol de contorno, para os chips de categoria.
    var simboloContorno: String {
        switch self {
        case .ALIMENTACAO: return "fork.knife"
        case .TRANSPORTE: return "car"
        case .LAZER: return "gamecontroller"
        case .COMPRAS: return "bag"
        case .OUTROS: return "ellipsis"
        }
    }
}

/// Itens lado a lado, quebrando linha quando não cabem.
struct FluxoQuebrado: Layout {
    var espaco: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let linhas = organizar(largura: proposal.width ?? .infinity, subviews: subviews)
        let altura = linhas.map(\.altura).reduce(0, +) + espaco * CGFloat(max(linhas.count - 1, 0))
        let largura = linhas.map(\.largura).max() ?? 0
        return CGSize(width: proposal.width ?? largura, height: altura)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for linha in organizar(largura: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for indice in linha.indices {
                let tamanho = subviews[indice].sizeThatFits(.unspecified)
                subviews[indice].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(tamanho))
                x += tamanho.width + espaco
            }
            y += linha.altura + espaco
        }
    }

    private struct Linha { var indices: [Int] = []; var largura: CGFloat = 0; var altura: CGFloat = 0 }

    private func organizar(largura: CGFloat, subviews: Subviews) -> [Linha] {
        var linhas: [Linha] = []
        var atual = Linha()
        for (i, sub) in subviews.enumerated() {
            let t = sub.sizeThatFits(.unspecified)
            let nova = atual.indices.isEmpty ? t.width : atual.largura + espaco + t.width
            if nova > largura, !atual.indices.isEmpty {
                linhas.append(atual)
                atual = Linha()
                atual.indices = [i]; atual.largura = t.width; atual.altura = t.height
            } else {
                atual.indices.append(i); atual.largura = nova; atual.altura = max(atual.altura, t.height)
            }
        }
        if !atual.indices.isEmpty { linhas.append(atual) }
        return linhas
    }
}
