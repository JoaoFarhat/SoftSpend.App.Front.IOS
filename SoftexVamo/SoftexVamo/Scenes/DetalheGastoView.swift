import SwiftUI
import SwiftData

/// Tela 11: foto do comprovante grande (com ampliar), nome, valor, data,
/// categoria e comprovante; "Editar" reabre o confirmar e "Apagar gasto" pede confirmação.
struct DetalheGastoView: View {
    let gastoId: UUID
    /// "Hoje" do início (o demo fixa uma data), para a faixa da diária na edição.
    let hoje: Date

    @EnvironmentObject private var viewModel: CiclosViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var gastos: [GastosDia]

    @State private var editando: RascunhoGasto?
    @State private var copiando: CopiaDeGasto?
    @State private var ampliada = false
    @State private var confirmandoApagar = false
    @State private var confirmandoDescarte = false
    @State private var adicionandoComprovante = false
    @State private var apagando = false
    /// "Tentar de novo" do gasto parado em andamento (evita o toque duplo).
    @State private var tentandoDeNovo = false
    /// Falha ao apagar ou anexar. A tela não tem o alerta do ErrorManager, então avisa aqui.
    @State private var erro: String?
    /// Leitura da nota feita uma vez em segundo plano; `nil` enquanto não chegou.
    @State private var leituraDaNota: LeituraComprovanteLocal?
    @State private var carregadorDaNota = CarregadorComprovante()
    /// Troca de comprovante com a codificação em segundo plano: uma preparação
    /// antiga não pode gravar por cima do anexo escolhido depois.
    @State private var geracaoAnexo: UInt64 = 0

    init(gastoId: UUID, hoje: Date = .now) {
        self.gastoId = gastoId
        self.hoje = hoje
        _gastos = Query(filter: #Predicate<GastosDia> { $0.id == gastoId })
    }

    var body: some View {
        Group {
            if let gasto = gastos.first, gasto.deletadoEm == nil, let ciclo = gasto.dia?.ciclo {
                conteudo(gasto, ciclo: ciclo)
            } else {
                Text("Gasto não encontrado")
                    .foregroundStyle(Tema.textoFraco)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }

    private func conteudo(_ gasto: GastosDia, ciclo: CicloSoftex) -> some View {
        // A nota pode não abrir por dois motivos. Chave indisponível agora
        // (`keyNotAvailable`, iPhone trancado): a nota pode estar boa e não se
        // oferece "Descartar nota" por uma leitura que nem aconteceu. Bytes
        // guardados que a chave atual não abre (cifrados por outra chave ou
        // corrompidos; `lerComprovante` devolve `nil`) ou chave inválida: não
        // há foto para mostrar nem bytes para enviar — a saída é descartar.
        // A leitura em si já veio pronta do `CarregadorComprovante`; repetir aqui
        // faria AES-GCM e a decodificação do JPEG na thread principal a cada render.
        let imagemLocal = leituraDaNota?.imagem
        // Remoção feita offline (pendente de sync) não conta como anexado.
        let temComprovante = temComprovanteValido(gasto)
        let carregandoNota = leituraDaNota == nil && gasto.comprovanteDataCriptografado != nil
        let notaIlegivel = gasto.comprovanteDataCriptografado != nil && leituraDaNota?.situacao == .ilegivel
        let idDoGasto = gasto.id
        let dadosCriptografados = gasto.comprovanteDataCriptografado

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if carregandoNota {
                    carregandoFoto
                } else if notaIlegivel {
                    notaIlegivelView
                } else if temComprovante {
                    foto(gasto, imagemLocal: imagemLocal)
                } else {
                    semFoto
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(gasto.titulo)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Tema.texto)
                        .accessibilityAddTraits(.isHeader)
                    ValorMonetario(gasto.valor, destaque: true)
                        .foregroundStyle(Tema.texto)
                    // Gasto em outra moeda: o valor original e a cotação
                    // guardada, menor ("€ 12,50 a 6,21").
                    if let conversao = MoedaNaTela.textoConversao(gasto) {
                        Text(conversao)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Tema.textoFraco)
                    }
                    // Quem pagou ("Pago: Do próprio bolso"); sem marca, nada.
                    if let pago = QuemPagouNaTela.textoDetalhe(gasto.quemPagou) {
                        Text(pago)
                            .font(.subheadline)
                            .foregroundStyle(Tema.textoFraco)
                            .padding(.top, 2)
                    }
                    // Viagem compartilhada: quem lançou ("Lançado por Ana" ou
                    // "por você"). Sem quem lançou, ou viagem só do dono, nada.
                    if let lancadoPor = MembrosNaTela.textoLancadoPor(
                        lancadoPor: gasto.lancadoPor, membros: ciclo.membros,
                        userIdLogado: viewModel.idDoUsuarioLogado
                    ) {
                        Text(lancadoPor)
                            .font(.subheadline)
                            .foregroundStyle(Tema.textoFraco)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, Espaco.g + 2)
                .padding(.top, Espaco.g + 4)

                lista(gasto, temComprovante: temComprovante, notaIlegivel: notaIlegivel)
                    .padding(.top, Espaco.g)

                Button("Lançar de novo") { lancarDeNovo(gasto) }
                    .font(.body)
                    .foregroundStyle(Tema.marcaTexto)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.top, Espaco.g)
                    .disabled(apagando)

                Button("Apagar gasto", role: .destructive) { confirmandoApagar = true }
                    .font(.body)
                    .foregroundStyle(Tema.estouro)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.top, Espaco.p)
                    .disabled(apagando)
            }
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .task(id: gasto.id) {
            await carregarNota(gastoId: idDoGasto, dadosCriptografados: dadosCriptografados)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Editar") { editando = RascunhoGasto(editando: gasto, imagemComprovante: imagemLocal) }
                    .foregroundStyle(Tema.marcaTexto)
            }
        }
        .confirmationDialog("Apagar este gasto?", isPresented: $confirmandoApagar, titleVisibility: .visible) {
            Button("Apagar gasto", role: .destructive) { apagar(gasto, ciclo: ciclo) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("\(gasto.titulo), \(formatarBRL(gasto.valor)). O gasto sai da viagem.")
        }
        .confirmationDialog("Descartar a nota?", isPresented: $confirmandoDescarte, titleVisibility: .visible) {
            Button("Descartar nota", role: .destructive) { descartarNota(gasto) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A nota guardada não abre neste aparelho e sai do gasto. Não tem desfazer.")
        }
        .escolherComprovante(isPresented: $adicionandoComprovante) { resultado in
            anexar(resultado, gasto: gasto)
        }
        .fullScreenCover(item: $editando) { rascunho in
            ConfirmarGastoView(rascunho: rascunho, ciclo: ciclo, hoje: hoje,
                               rotuloVoltar: "Cancelar",
                               aoVoltar: { editando = nil },
                               aoSalvar: {
                                   editando = nil
                                   if let leitura = leituraDepoisDaEdicao(rascunho) {
                                       Task { await guardarLeituraDaNota(leitura, gastoId: gasto.id) }
                                   }
                               })
                .environmentObject(viewModel)
        }
        .fullScreenCover(item: $copiando) { copia in
            ConfirmarGastoView(rascunho: copia.rascunho, ciclo: copia.ciclo, hoje: hoje,
                               rotuloVoltar: "Cancelar",
                               aoVoltar: {
                                   copia.rascunho.cancelarLeitura()
                                   copiando = nil
                               },
                               aoSalvar: { copiando = nil })
                .environmentObject(viewModel)
                .onDisappear { copia.rascunho.cancelarLeitura() }
        }
        .alert("Não deu certo", isPresented: Binding(get: { erro != nil }, set: { if !$0 { erro = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(erro ?? "")
        }
        .fullScreenCover(isPresented: $ampliada) {
            FotoAmpliadaView(imagem: imagemLocal, url: gasto.comprovanteUrl.flatMap(URL.init(string:)))
        }
    }

    // MARK: Foto

    @ScaledMetric(relativeTo: .body) private var alturaFoto: CGFloat = 230

    private func carregarNota(gastoId: UUID, dadosCriptografados: Data?) async {
        leituraDaNota = nil
        let leitura = await carregadorDaNota.carregar(id: gastoId, dadosCriptografados: dadosCriptografados)
        guard !Task.isCancelled else { return }
        leituraDaNota = leitura
    }

    private func guardarLeituraDaNota(_ leitura: LeituraComprovanteLocal, gastoId: UUID) async {
        await carregadorDaNota.guardar(leitura, id: gastoId)
        leituraDaNota = leitura
    }

    private var carregandoFoto: some View {
        Tema.superficie
            .overlay { ProgressView() }
            .frame(maxWidth: .infinity)
            .frame(height: alturaFoto)
            .clipShape(RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .padding(.horizontal, Espaco.g + 2)
            .padding(.top, Espaco.p)
            .accessibilityLabel("Abrindo nota")
    }

    private func foto(_ gasto: GastosDia, imagemLocal: UIImage?) -> some View {
        let forma = RoundedRectangle(cornerRadius: Raio.lista, style: .continuous)
        let ehPdf = gasto.comprovanteEhPdf
        return Button { if !ehPdf { ampliada = true } } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if ehPdf {
                        Tema.superficie.overlay {
                            Label("PDF anexado", systemImage: "doc.fill")
                                .foregroundStyle(Tema.textoFraco)
                        }
                    } else if let imagemLocal {
                        Image(uiImage: imagemLocal).resizable().scaledToFill()
                    } else if let url = gasto.comprovanteUrl.flatMap(URL.init(string:)) {
                        AsyncImage(url: url) { fase in
                            if let img = fase.image {
                                img.resizable().scaledToFill()
                            } else if fase.error != nil {
                                Tema.superficie.overlay {
                                    Image(systemName: "doc.text.image").font(.title2).foregroundStyle(Tema.textoFraco)
                                }
                            } else {
                                Tema.superficie.overlay { ProgressView() }
                            }
                        }
                    }
                }
                // Comprovante alinhado pelo topo, onde ficam loja, data e total.
                .frame(maxWidth: .infinity)
                .frame(height: alturaFoto, alignment: .top)
                .clipped()

                if !ehPdf {
                    Text("Ampliar")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, Espaco.p)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: Raio.selo, style: .continuous))
                        .padding(Espaco.m)
                }
            }
            .clipShape(forma)
            .contentShape(forma)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Espaco.g + 2)
        .padding(.top, Espaco.p)
        .accessibilityLabel(ehPdf ? "Comprovante em PDF" : "Foto do comprovante. Ampliar")
    }

    private var semFoto: some View {
        Button { adicionandoComprovante = true } label: {
            VStack(spacing: Espaco.p) {
                Image(systemName: "camera")
                    .font(.title2)
                    .accessibilityHidden(true)
                Text("Adicionar comprovante")
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(Tema.marcaTexto)
            .frame(maxWidth: .infinity)
            .frame(height: 140)
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Raio.lista, style: .continuous)
                    .strokeBorder(Tema.borda, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Espaco.g + 2)
        .padding(.top, Espaco.p)
    }

    /// Nota guardada que a chave atual não abre: aviso no lugar da foto e a
    /// saída ("Descartar nota"), que destrava o envio do gasto.
    private var notaIlegivelView: some View {
        VStack(spacing: Espaco.p) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(Tema.alertaTexto)
                .accessibilityHidden(true)
            Text("A nota não abre neste aparelho")
                .font(.body.weight(.semibold))
                .foregroundStyle(Tema.texto)
            Button("Descartar nota", role: .destructive) { confirmandoDescarte = true }
                .font(.body.weight(.semibold))
                .foregroundStyle(Tema.estouro)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Espaco.g)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding(.horizontal, Espaco.g + 2)
        .padding(.top, Espaco.p)
    }

    // MARK: Lista

    private func lista(_ gasto: GastosDia, temComprovante: Bool, notaIlegivel: Bool) -> some View {
        let fuso = DiaDoCalendario.fusoDoAparelho()
        let data = gasto.dia.map { "\(dataCurta($0.diaCivil)), \(horaCurta(gasto.criadoEm, fuso: fuso))" }
            ?? horaCurta(gasto.criadoEm, fuso: fuso)
        return VStack(spacing: 0) {
            linha("Data") {
                Text(data).monospacedDigit().foregroundStyle(Tema.texto)
            }
            divisoria
            linha("Categoria") {
                Text(gasto.categoria.localizedName).foregroundStyle(Tema.texto)
            }
            divisoria
            linha("Comprovante") {
                if notaIlegivel {
                    Text("não abre").foregroundStyle(Tema.estouro)
                } else if temComprovante {
                    Label("anexado", systemImage: "checkmark")
                        .labelStyle(RotuloCompacto())
                        .foregroundStyle(Tema.ok)
                } else {
                    Button("Adicionar comprovante") { adicionandoComprovante = true }
                        .foregroundStyle(Tema.marcaTexto)
                }
            }
            divisoria
            linha("Envio") { envio(gasto) }
            // P4: fora da `linha` (que junta tudo num elemento só do
            // VoiceOver), para cada botão ser um elemento próprio.
            if EstadoEnvio.de(gasto) == .parouDeEnviar {
                BotoesGastoParado(aoTocar: { tocar($0, gasto: gasto) }, desabilitado: apagando || tentandoDeNovo)
                    .padding(.horizontal, Espaco.g)
                    .padding(.bottom, Espaco.m)
            }
        }
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding(.horizontal, Espaco.g + 2)
    }

    /// Estado de envio ao servidor; na falha, o texto do `syncError` embaixo.
    @ViewBuilder
    private func envio(_ gasto: GastosDia) -> some View {
        let estado = EstadoEnvio.de(gasto)
        let cor: Color = switch estado {
        case .enviado: Tema.texto
        case .aguardando, .aguardandoAssinatura: Tema.textoFraco
        case .falhou, .apagadoEmOutroAparelho, .parouDeEnviar: Tema.estouro
        }
        VStack(alignment: .trailing, spacing: 2) {
            if let simbolo = estado.simbolo {
                Label(estado.rotulo, systemImage: simbolo)
                    .labelStyle(RotuloCompacto())
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(cor)
            } else {
                Text(estado.rotulo)
                    .foregroundStyle(cor)
            }
            if let detalhe = estado.detalhe {
                Text(detalhe)
                    .font(.caption)
                    .foregroundStyle(Tema.textoFraco)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private var divisoria: some View {
        Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
    }

    private func linha<V: View>(_ rotulo: String, @ViewBuilder valor: () -> V) -> some View {
        HStack {
            Text(rotulo).foregroundStyle(Tema.textoFraco)
            Spacer(minLength: Espaco.p)
            valor()
        }
        .font(.body)
        .padding(.horizontal, Espaco.g)
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
    }

    // MARK: Ações

    /// Abre o formulário de gasto novo preenchido a partir deste gasto. Nada
    /// grava aqui: a cópia só existe se a pessoa salvar no formulário.
    private func lancarDeNovo(_ gasto: GastosDia) {
        guard let cicloDoGasto = gasto.dia?.ciclo else {
            erro = LancarDeNovo.avisoSemViagemHoje
            return
        }
        do {
            // A lista paginada do ViewModel não basta: a viagem que contém
            // hoje pode estar fora dela. A leitura é feita no banco local na
            // hora do toque, como nas outras telas que escolhem viagem.
            let ciclos = try CiclosLocais.vivosOuErro(userId: cicloDoGasto.userId, em: modelContext)
            guard let destino = LancarDeNovo.destino(
                gasto: gasto, ciclos: ciclos, hoje: hoje,
                calendario: DiaDoCalendario.calendarioDoAparelho()
            ) else {
                erro = LancarDeNovo.avisoSemViagemHoje
                return
            }
            copiando = CopiaDeGasto(
                rascunho: RascunhoGasto(copiando: gasto, dia: destino.dia),
                ciclo: destino.ciclo
            )
        } catch {
            erro = LancarDeNovo.avisoErroLeituraViagens
        }
    }

    /// Comprovante mexido na edição: troca tem os dados/imagem no rascunho;
    /// remoção vira `semNota`. Sem mexer no comprovante, o cache continua valendo.
    private func leituraDepoisDaEdicao(_ rascunho: RascunhoGasto) -> LeituraComprovanteLocal? {
        if rascunho.dadosComprovante != nil {
            return LeituraComprovanteLocal(situacao: .legivel, imagem: rascunho.imagem)
        }
        if rascunho.removerSalvo {
            return LeituraComprovanteLocal(situacao: .semNota, imagem: nil)
        }
        return nil
    }

    /// Botões do gasto parado (P4). "Apagar" abre a mesma confirmação do
    /// "Apagar gasto" do fim da tela; nada é apagado sem ela.
    private func tocar(_ acao: AcaoGastoParado, gasto: GastosDia) {
        switch acao {
        case .tentarDeNovo:
            let id = gasto.id
            tentandoDeNovo = true
            Task {
                do {
                    try await viewModel.tentarDeNovoGasto(gastoId: id)
                    tentandoDeNovo = false
                } catch {
                    tentandoDeNovo = false
                    // `GastoApagado` e a falha de gravação local já trazem a
                    // frase de sempre: nenhuma frase nova aqui.
                    erro = error.localizedDescription
                }
            }
        case .apagar:
            confirmandoApagar = true
        }
    }

    private func apagar(_ gasto: GastosDia, ciclo: CicloSoftex) {
        let id = gasto.id
        apagando = true
        Task {
            do {
                // A releitura depois de um envio pode trocar o `atualCiclo`
                // antes desta tarefa; sem nenhum `await` entre este ajuste e
                // o `deleteGasto`, a exclusão vale para a viagem desta tela.
                viewModel.garantirAtual(ciclo)
                try await viewModel.deleteGasto(gastoID: id)
                // Estado da tela resetado antes de sair da pilha.
                apagando = false
                dismiss()
            } catch {
                apagando = false
                erro = "Não foi possível apagar o gasto. Tente novamente."

            }
        }
    }

    /// "Descartar nota": a mesma remoção do comprovante — limpa os bytes que
    /// não abrem e marca a remoção para subir (o DELETE do servidor vale
    /// mesmo quando a nota nunca chegou lá: o 404 é tratado como removido).
    private func descartarNota(_ gasto: GastosDia) {
        let id = gasto.id
        Task {
            do {
                try await viewModel.removerComprovante(gastoId: id)
                await guardarLeituraDaNota(
                    LeituraComprovanteLocal(situacao: .semNota, imagem: nil),
                    gastoId: id
                )
            } catch {
                erro = "Não foi possível descartar a nota. Tente novamente."
            }
        }
    }

    private func anexar(_ resultado: ResultadoComprovante, gasto: GastosDia) {
        switch resultado {
        case .foto(let imagem):
            codificarEAnexar(imagem, gastoId: gasto.id, geracao: novaGeracaoDeAnexo())
        case .arquivo(let url):
            let id = gasto.id
            let geracao = novaGeracaoDeAnexo()
            Task {
                switch await NotaFiscal.abrirEmSegundoPlano(url) {
                case .imagem(let imagem):
                    guard geracaoAnexo == geracao else { return }
                    codificarEAnexar(imagem, gastoId: id, geracao: geracao)
                case .pdf(let pdf):
                    await anexarDados(pdf, mime: "application/pdf", imagemAnexada: nil,
                                      gastoId: id, geracao: geracao)
                case .erro(let mensagem):
                    if geracaoAnexo == geracao {
                        erro = mensagem
                    }
                }
            }
        case .semFoto:
            return
        }
    }

    private func novaGeracaoDeAnexo() -> UInt64 {
        geracaoAnexo += 1
        return geracaoAnexo
    }

    /// A foto chega na thread principal, mas o JPEG de uma imagem grande é
    /// codificado em um filho detached; só o resultado (os bytes) volta para
    /// esta tela chamar o ViewModel.
    private func codificarEAnexar(_ imagem: UIImage, gastoId: UUID, geracao: UInt64) {
        let imagemParaCodificar = NotaFiscal.ImagemParaProcessamento(imagem: imagem)
        Task {
            guard let dados = await NotaFiscal.codificarEmSegundoPlano(imagemParaCodificar) else {
                if geracaoAnexo == geracao {
                    erro = "Não foi possível ler a imagem do comprovante."
                }
                return
            }
            await anexarDados(dados, mime: "image/jpeg", imagemAnexada: imagem,
                              gastoId: gastoId, geracao: geracao)
        }
    }

    private func anexarDados(_ dados: Data, mime: String, imagemAnexada: UIImage?,
                             gastoId: UUID, geracao: UInt64) async {
        guard geracaoAnexo == geracao else { return }
        do {
            try await viewModel.anexarComprovante(gastoId: gastoId, imageData: dados, mime: mime)
            await guardarLeituraDaNota(
                LeituraComprovanteLocal(situacao: .legivel, imagem: imagemAnexada),
                gastoId: gastoId
            )
        } catch {
            // ErroSemEspaco (sem espaço + sem internet) já traz a frase
            // exata do motivo; os outros erros seguem com o texto de hoje.
            erro = error is ErroSemEspaco
                ? error.localizedDescription
                : "Não foi possível anexar o comprovante. Tente novamente."
        }
    }
}

/// A cópia aberta pelo "Lançar de novo": o rascunho novo e a viagem de hoje
/// em que ele será salvo.
private struct CopiaDeGasto: Identifiable {
    let id = UUID()
    let rascunho: RascunhoGasto
    let ciclo: CicloSoftex
}

extension RascunhoGasto: Identifiable {
    var id: ObjectIdentifier { ObjectIdentifier(self) }
}

/// "✓ anexado": ícone e texto juntos, no tamanho do texto.
private struct RotuloCompacto: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.fontWeight(.semibold)
            configuration.title
        }
    }
}

// MARK: - Foto ampliada

/// Comprovante em tela cheia, com pinça e toque duplo para ampliar.
struct FotoAmpliadaView: View {
    let imagem: UIImage?
    let url: URL?

    @Environment(\.dismiss) private var dismiss
    @State private var escala: CGFloat = 1
    @State private var escalaBase: CGFloat = 1
    @State private var deslocamento: CGSize = .zero
    @State private var deslocamentoBase: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            Group {
                if let imagem {
                    Image(uiImage: imagem).resizable().scaledToFit()
                } else if let url {
                    AsyncImage(url: url) { fase in
                        if let img = fase.image { img.resizable().scaledToFit() } else { ProgressView().tint(.white) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(escala)
            .offset(deslocamento)
            .gesture(
                MagnifyGesture()
                    .onChanged { escala = max(1, min(escalaBase * $0.magnification, 6)) }
                    .onEnded { _ in escalaBase = escala; if escala == 1 { centralizar() } }
                    .simultaneously(with: DragGesture()
                        .onChanged { valor in
                            guard escala > 1 else { return }
                            deslocamento = CGSize(width: deslocamentoBase.width + valor.translation.width,
                                                  height: deslocamentoBase.height + valor.translation.height)
                        }
                        .onEnded { _ in deslocamentoBase = deslocamento })
            )
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if escala > 1 { escala = 1; escalaBase = 1; centralizar() } else { escala = 2.5; escalaBase = 2.5 }
                }
            }
            .accessibilityLabel("Foto do comprovante")

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.5), in: Circle())
            }
            .accessibilityLabel("Fechar")
            .padding(Espaco.g)
        }
    }

    private func centralizar() {
        deslocamento = .zero
        deslocamentoBase = .zero
    }
}
