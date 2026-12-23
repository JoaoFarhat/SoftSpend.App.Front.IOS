//
//  NewCicloView.swift
//  SoftexVamo
//
//  Created by Gabriel fontes on 26/03/26.
//

import SwiftUI
import SwiftData

nonisolated private struct ChaveFormularioNovaViagem: EnvironmentKey {
    static var defaultValue: FormularioViagem? { nil }
}

extension EnvironmentValues {
    /// Formulário com que "Nova viagem" abre pela rota `.novaViagem` (modo de demonstração).
    var formularioNovaViagem: FormularioViagem? {
        get { self[ChaveFormularioNovaViagem.self] }
        set { self[ChaveFormularioNovaViagem.self] = newValue }
    }
}

/// Tela 4: Nova viagem (e Editar viagem). Destino, ida, volta e os campos
/// ligados total ⇅ diária. O backend continua recebendo o total.
struct NewCicloView: View {
    private enum Foco: Hashable { case destino, total, diaria, pessoa(String), novaPessoa }
    private enum DataAberta { case ida, volta }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject var cicloViewModel: CiclosViewModel

    @State private var form: FormularioViagem
    @State private var sugestaoDiaria = SugestaoDiariaNovaViagem()
    @State private var dataAberta: DataAberta?
    @State private var erroSalvar: String?
    @State private var tentativasComErro = 0
    @State private var salvando = false
    @State private var confirmandoEncurtar = false
    @State private var gastosEmRisco = 0
    /// "Grupo" da edição da viagem (plano "Dividir a viagem"). `nil` na
    /// criação e quando o grupo gravado não é legível nesta versão.
    @State private var grupo: EdicaoGrupo?
    @State private var grupoIlegivel = false
    @FocusState private var foco: Foco?

    var ciclo: CicloSoftex?
    var onBack: (() -> Void)? = nil

    private var isEditing: Bool { ciclo != nil }

    /// Editar viagem: começa pelo total do ciclo e pelas datas dos dias
    /// (sem dias carregados, pelo `periodo`; nunca por "hoje + 7").
    init(ciclo: CicloSoftex, onBack: (() -> Void)? = nil) {
        self.ciclo = ciclo
        self.onBack = onBack
        // O `DatePicker` trabalha com instantes: cada data da viagem vira o
        // início dela no fuso do aparelho, e volta a ser data de calendário
        // ao salvar (`FormularioViagem.idaDia`/`voltaDia`).
        let calendario = DiaDoCalendario.calendarioDoAparelho()
        let fuso = calendario.timeZone
        let intervalo = intervaloViagem(ciclo, calendario: calendario)
        let idaDia = intervalo?.ini ?? DiaCivil(instante: Date(), fuso: fuso)
        let ida = idaDia.inicio(no: fuso)
        let volta = (intervalo?.fim ?? idaDia).inicio(no: fuso)
        _form = State(initialValue: FormularioViagem(ida: ida, volta: volta, total: ciclo.valor_total,
                                                     destino: ciclo.titulo, moeda: ciclo.moeda, calendario: calendario,
                                                     datasOriginais: (ida: ida, volta: volta)))
        let ilegivel = GrupoDaViagem.grupoIlegivel(ciclo)
        _grupoIlegivel = State(initialValue: ilegivel)
        // Os ids que estão em gastos são lidos no `.task` (não no `init`,
        // que o `State(initialValue:)` repete).
        _grupo = State(initialValue: ilegivel ? nil : EdicaoGrupo(participantes: ciclo.participantes ?? []))
    }

    init(formulario: FormularioViagem? = nil) {
        let calendario = DiaDoCalendario.calendarioDoAparelho()
        let hojeDia = DiaCivil(instante: Date(), fuso: calendario.timeZone)
        let hoje = hojeDia.inicio(no: calendario.timeZone)
        let volta = hojeDia.somando(dias: 7).inicio(no: calendario.timeZone)
        _form = State(initialValue: formulario ?? FormularioViagem(ida: hoje, volta: volta,
                                                                   calendario: calendario, hoje: hoje))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Espaco.p) {
                campoDestino
                datas
                textoDias
                campoValor(.total)
                Label("um calcula o outro", systemImage: "arrow.up.arrow.down")
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .accessibilityLabel("Total e diária ligados: um calcula o outro")
                campoValor(.diaria)
                if let textoSugestao = sugestaoDiaria.texto(criando: !isEditing,
                                                            diariaTexto: form.diariaTexto) {
                    linhaSugestao(textoSugestao)
                }
                campoMoeda
                if isEditing {
                    secaoGrupo
                }

                if let erroSalvar {
                    Text(erroSalvar)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Tema.estouro)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, Espaco.p)
                }
            }
            .padding(.horizontal, Espaco.g + 10)
            .padding(.top, Espaco.p)
            .padding(.bottom, Espaco.g)
            .larguraLegivel()
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top) { barraTopo }
        .safeAreaInset(edge: .bottom) {
            BotaoPrincipal(isEditing ? "Salvar alterações" : "Criar viagem", acao: salvar)
                .disabled(salvando)
                .overlay { if salvando { ProgressView().tint(Tema.sobreCor) } }
                .padding(.horizontal, Espaco.g + 2)
                .padding(.top, Espaco.p)
                .padding(.bottom, Espaco.p)
                .larguraLegivel()
                .background(Tema.fundo.ignoresSafeArea())
        }
        .background(Tema.fundo.ignoresSafeArea())
        .anunciarErro(erroSalvar, tentativa: tentativasComErro)
        .onChange(of: foco) { anterior, _ in
            if anterior == .total || anterior == .diaria { form.formatarCampos() }
        }
        .onAppear {
            // Viagem sincronizada sem dias locais: pede os dias ao servidor,
            // que `salvar` exige para editar sem corromper a viagem.
            if let ciclo, ciclo.backendId != nil, !(ciclo.dias ?? []).contains(where: { $0.deletadoEm == nil }) {
                cicloViewModel.abrirViagem(ciclo)
            }
        }
        .task {
            carregarSugestaoDiaria()
            lerQuemEstaEmGasto()
        }
        .navigationBarHidden(true)
        .confirmationDialog("Encurtar a viagem?", isPresented: $confirmandoEncurtar,
                            titleVisibility: .visible) {
            Button("Salvar e excluir", role: .destructive) { confirmarEncurtar() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(gastosEmRisco == 1
                ? "1 gasto de dia fora das novas datas será excluído."
                : "\(gastosEmRisco) gastos de dias fora das novas datas serão excluídos.")
        }
    }

    // MARK: Campos

    private var campoDestino: some View {
        CampoFormulario(rotulo: "Destino") {
            TextField("Cidade, UF", text: Binding(
                get: { form.destino },
                set: { form.destino = LimiteTexto.cortarTitulo($0) }
            ))
                .font(.body)
                .foregroundStyle(Tema.texto)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($foco, equals: .destino)
                .onSubmit { foco = .total }
        }
        .onTapGesture { foco = .destino }
        .onChange(of: form.destino) { _, _ in erroSalvar = nil }
    }

    private var datas: some View {
        VStack(spacing: Espaco.p) {
            HStack(spacing: Espaco.p) {
                botaoData("Ida", form.idaDia, .ida)
                botaoData("Volta", form.voltaDia, .volta)
            }
            if let dataAberta {
                calendario(dataAberta)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func botaoData(_ rotulo: String, _ data: DiaCivil, _ qual: DataAberta) -> some View {
        Button {
            foco = nil
            withAnimation(.easeInOut(duration: 0.2)) { dataAberta = dataAberta == qual ? nil : qual }
        } label: {
            CampoFormulario(rotulo: rotulo) {
                Text(dataCurta(data))
                    .font(.body)
                    .monospacedDigit()
                    .foregroundStyle(Tema.texto)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(rotulo), \(diaPorExtenso(data))")
        .accessibilityHint("Toque para escolher a data")
    }

    private func calendario(_ qual: DataAberta) -> some View {
        let selecao = Binding<Date>(
            get: { qual == .ida ? form.ida : form.volta },
            set: { nova in
                if qual == .ida { form.mudarIda(nova) } else { form.mudarVolta(nova) }
                erroSalvar = nil
                withAnimation(.easeInOut(duration: 0.2)) { dataAberta = nil }
            }
        )
        return Group {
            if qual == .volta {
                // A volta continua começando na ida; o teto cobre a volta
                // original quando ela já está fora da janela.
                DatePicker("Volta", selection: selecao, in: form.intervaloVolta,
                           displayedComponents: .date)
            } else {
                // `intervaloIda` estende a janela até a ida original, senão a
                // edição de viagem antiga abriria com a seleção fora do `in:`.
                DatePicker("Ida", selection: selecao, in: form.intervaloIda, displayedComponents: .date)
            }
        }
        .datePickerStyle(.graphical)
        .labelsHidden()
        .tint(Tema.marcaTexto)
        .environment(\.locale, Locale(identifier: "pt_BR"))
        .padding(Espaco.p)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    private var textoDias: some View {
        let n = form.dias
        let texto: String
        if n < 1 {
            texto = "A volta precisa ser no dia da ida ou depois"
        } else if n == 1 {
            texto = "1 dia"
        } else {
            texto = "\(n) dias, contando ida e volta"
        }
        return Text(texto)
            .font(.subheadline)
            .foregroundStyle(n < 1 ? Tema.estouro : Tema.textoFraco)
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
    }

    private func campoValor(_ campo: FormularioViagem.Campo) -> some View {
        let total = campo == .total
        let texto = Binding<String>(
            get: { total ? form.totalTexto : form.diariaTexto },
            set: { novo in
                // Só a digitação do usuário passa aqui: recalcular o outro campo
                // não chama este `set`, então não há laço.
                if total { form.editarTotal(novo) } else { form.editarDiaria(novo) }
                erroSalvar = nil
            }
        )
        // A borda da marca acompanha o campo em edição (10/11: ficava presa no Total).
        return CampoFormulario(rotulo: total ? "Total da viagem" : "Diária",
                               destacado: foco == (total ? .total : .diaria)) {
            HStack(spacing: 6) {
                Text("R$")
                TextField("0,00", text: texto)
                    .keyboardType(.decimalPad)
                    .focused($foco, equals: total ? .total : .diaria)
                    .accessibilityLabel(total ? "Total da viagem, em reais" : "Diária, em reais")
            }
            .font(total ? .title2.weight(.bold) : .body)
            .monospacedDigit()
            .foregroundStyle(Tema.texto)
        }
        .onTapGesture { foco = total ? .total : .diaria }
    }

    /// Linha da sugestão de diária, só na criação e só com o campo vazio.
    /// O botão fica com alvo de 44 pt sem virar um botão grande de formulário.
    private func linhaSugestao(_ texto: String) -> some View {
        HStack(alignment: .center, spacing: Espaco.m) {
            Text(texto)
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Espaco.p)
            Button("Usar") {
                usarSugestaoDiaria()
            }
            .buttonStyle(.plain)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Tema.marcaTexto)
            .frame(minWidth: SugestaoDiariaNovaViagem.alvoToqueBotaoUsar,
                   minHeight: SugestaoDiariaNovaViagem.alvoToqueBotaoUsar)
            .contentShape(Rectangle())
            .accessibilityHint("Preenche a diária com a sugestão")
        }
        .padding(.horizontal, 2)
    }

    /// "Moeda da viagem" (padrão Real): só escolhe a moeda que vem marcada ao
    /// lançar um gasto. Trocar não mexe nos gastos já lançados.
    private var campoMoeda: some View {
        let atual = GastoEmMoeda.moeda(codigo: form.moeda)
        return VStack(alignment: .leading, spacing: 4) {
            Menu {
                ForEach(GastoEmMoeda.moedas) { moeda in
                    Button {
                        form.moeda = moeda.codigo
                        erroSalvar = nil
                    } label: {
                        if moeda.codigo == form.moeda {
                            Label(MoedaNaTela.rotulo(moeda), systemImage: "checkmark")
                        } else {
                            Text(MoedaNaTela.rotulo(moeda))
                        }
                    }
                }
            } label: {
                CampoFormulario(rotulo: "Moeda da viagem") {
                    HStack(spacing: Espaco.p) {
                        Text(atual.map(MoedaNaTela.rotulo) ?? "Real (R$)")
                            .font(.body)
                            .foregroundStyle(Tema.texto)
                        Spacer(minLength: Espaco.p)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Tema.textoFraco)
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Moeda da viagem, \(atual?.nome ?? "Real")")
            .accessibilityHint("Toque para escolher a moeda que vem marcada ao lançar um gasto")
            Text("Vem marcada ao lançar um gasto. Total e diária ficam em reais.")
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
                .padding(.horizontal, 2)
        }
        .padding(.top, Espaco.p)
    }

    // MARK: Grupo

    /// "Grupo" (só na edição): "Você" fixo e os nomes da viagem. Renomear
    /// mantém o id; só sai quem não está em nenhum gasto.
    @ViewBuilder
    private var secaoGrupo: some View {
        VStack(alignment: .leading, spacing: Espaco.p) {
            Text("Grupo")
                .font(.headline)
                .foregroundStyle(Tema.texto)
                .padding(.top, Espaco.m)
                .accessibilityAddTraits(.isHeader)
            if let grupo {
                Text("Com mais gente no grupo, cada gasto pode dizer quem pagou e entre quem se divide.")
                    .font(.footnote)
                    .foregroundStyle(Tema.textoFraco)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
                VStack(spacing: 0) {
                    linhaVoce
                    ForEach(grupo.participantes, id: \.id) { pessoa in
                        Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
                        linhaPessoa(pessoa, podeTirar: grupo.podeTirar(pessoa.id))
                    }
                    if grupo.cabeMais {
                        Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
                        linhaAdicionar(grupo)
                    }
                }
                .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
                if let motivo = grupo.motivoNaoAdiciona {
                    Text(motivo)
                        .font(.footnote)
                        .foregroundStyle(Tema.alertaTexto)
                        .padding(.horizontal, 2)
                }
                if grupo.participantes.contains(where: { !grupo.podeTirar($0.id) }) {
                    Text("Quem está em algum gasto não pode sair do grupo.")
                        .font(.footnote)
                        .foregroundStyle(Tema.textoFraco)
                        .padding(.horizontal, 2)
                }
            } else if grupoIlegivel {
                Text("O grupo desta viagem foi criado numa versão mais nova do app. Atualize o app para mudar.")
                    .font(.footnote)
                    .foregroundStyle(Tema.textoFraco)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
        .padding(.top, Espaco.p)
    }

    private var linhaVoce: some View {
        HStack {
            Text(AcertoDaViagem.nomeDono)
                .foregroundStyle(Tema.texto)
            Spacer(minLength: Espaco.p)
            Text("sempre no grupo")
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
        }
        .font(.body)
        .frame(minHeight: 44)
        .padding(.horizontal, Espaco.g)
        .accessibilityElement(children: .combine)
    }

    private func linhaPessoa(_ pessoa: Participante, podeTirar: Bool) -> some View {
        HStack(spacing: Espaco.m) {
            TextField("Nome", text: Binding(
                get: { grupo?.participantes.first { $0.id == pessoa.id }?.nome ?? "" },
                set: { novo in
                    grupo?.renomear(pessoa.id, para: novo)
                    erroSalvar = nil
                }
            ))
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .focused($foco, equals: .pessoa(pessoa.id))
            .foregroundStyle(Tema.texto)
            .accessibilityLabel("Nome de \(pessoa.nome)")
            .accessibilityHint("Edite para renomear")
            Button {
                tirarDoGrupo(pessoa.id)
            } label: {
                Image(systemName: podeTirar ? "minus.circle.fill" : "lock.fill")
                    .font(.title3)
                    .foregroundStyle(podeTirar ? Tema.estouro : Tema.textoFraco)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!podeTirar)
            .accessibilityLabel("Tirar \(pessoa.nome) do grupo")
            .accessibilityHint(podeTirar ? "" : "\(pessoa.nome) está em algum gasto e não pode sair")
        }
        .font(.body)
        .padding(.leading, Espaco.g)
        .padding(.trailing, Espaco.p)
    }

    private func linhaAdicionar(_ grupo: EdicaoGrupo) -> some View {
        HStack(spacing: Espaco.m) {
            TextField("Adicionar pessoa", text: Binding(
                get: { self.grupo?.novoNome ?? "" },
                set: { self.grupo?.novoNome = EdicaoGrupo.cortar($0) }
            ))
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($foco, equals: .novaPessoa)
            .onSubmit { adicionarAoGrupo() }
            .accessibilityLabel("Nome da pessoa para adicionar ao grupo")
            Button("Adicionar") { adicionarAoGrupo() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(grupo.podeAdicionar ? Tema.marcaTexto : Tema.textoFraco)
                .buttonStyle(.plain)
                .disabled(!grupo.podeAdicionar)
                .frame(minHeight: 44)
        }
        .font(.body)
        .padding(.horizontal, Espaco.g)
    }

    private func adicionarAoGrupo() {
        guard grupo?.adicionar() == true else { return }
        erroSalvar = nil
        foco = .novaPessoa
    }

    /// Relê os gastos na hora de tirar: os dias podem ter chegado do
    /// servidor depois de a tela abrir.
    private func tirarDoGrupo(_ id: String) {
        lerQuemEstaEmGasto()
        guard grupo?.tirar(id) == true else { return }
        erroSalvar = nil
    }

    private func lerQuemEstaEmGasto() {
        guard let ciclo, grupo != nil else { return }
        grupo?.idsEmGasto = GrupoDaViagem.idsEmGasto(ciclo)
    }

    // MARK: Ações

    /// Barra fixa no topo: "Cancelar" à esquerda e o título pequeno no meio, como nos formulários do
    /// iPhone. O título grande empurrava os campos para baixo e "Criar viagem" colava no teclado (10/11).
    private var barraTopo: some View {
        ZStack {
            Text(isEditing ? "Editar viagem" : "Nova viagem")
                .font(.headline)
                .foregroundStyle(Tema.texto)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: fechar) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").fontWeight(.semibold)
                        Text("Cancelar")
                    }
                    .font(.body)
                    .foregroundStyle(Tema.marcaTexto)
                }
                .buttonStyle(.plain)
                Spacer()
            }
        }
        .padding(.horizontal, Espaco.g + 2)
        .padding(.vertical, Espaco.m)
        .background(Tema.fundo.ignoresSafeArea(edges: .top))
    }

    private func fechar() {
        foco = nil
        if let onBack { onBack() } else { dismiss() }
    }

    /// O `FormularioViagem` é um valor: o `usar` trabalha numa cópia e a
    /// cópia aplicada volta ao `@State` — o mesmo caminho da digitação.
    private func usarSugestaoDiaria() {
        var formulario = form
        sugestaoDiaria.usar(em: &formulario)
        form = formulario
        erroSalvar = nil
    }

    /// Uma leitura só dos ciclos locais, no `.task` (nunca no `init`, que o
    /// `State(initialValue:)` monta várias vezes). Edição não calcula; erro de
    /// leitura só esconde a sugestão, sem aviso no formulário.
    private func carregarSugestaoDiaria() {
        guard !isEditing else { return }
        let userId = AuthService.shared.currentUser?.id ?? UsuarioSalvo.id() ?? ""
        sugestaoDiaria.carregar(hoje: form.hoje, calendario: form.calendario) {
            try CiclosLocais.vivosOuErro(userId: userId, em: modelContext)
        }
    }

    private func mostrarErroSalvar(_ texto: String) {
        erroSalvar = texto
        tentativasComErro += 1
    }

    private func salvar() {
        guard !salvando else { return }
        foco = nil
        form.formatarCampos()
        if let erro = form.erro {
            mostrarErroSalvar(erro)
            return
        }
        guard let total = form.total else { return }
        grupo?.aparar()
        if let erro = grupo?.erro {
            mostrarErroSalvar(erro)
            return
        }
        erroSalvar = nil
        let titulo = form.destino.trimmingCharacters(in: .whitespacesAndNewlines)
        let ida = form.idaDia
        let volta = form.voltaDia

        // Encurtar a viagem apaga, sem aviso, os dias fora das novas datas e os
        // gastos deles (editCiclo): com gastos em risco, confirma antes.
        if let ciclo {
            let emRisco = EncurtarViagem.gastosForaDoPeriodo(dias: ciclo.dias ?? [], ida: ida, volta: volta)
            if emRisco > 0 {
                gastosEmRisco = emRisco
                confirmandoEncurtar = true
                return
            }
        }

        gravar(titulo: titulo, ida: ida, volta: volta, total: total)
    }

    /// "Salvar e excluir" do aviso: o formulário não muda com o diálogo aberto,
    /// então os mesmos valores validados em `salvar` seguem valendo.
    private func confirmarEncurtar() {
        guard let total = form.total else { return }
        gravar(titulo: form.destino.trimmingCharacters(in: .whitespacesAndNewlines),
               ida: form.idaDia, volta: form.voltaDia, total: total)
    }

    /// Salva de fato — direto, ou depois do "Salvar e excluir" do aviso de
    /// encurtar a viagem.
    private func gravar(titulo: String, ida: DiaCivil, volta: DiaCivil, total: Decimal) {
        salvando = true
        let moeda = form.moeda
        // `nil` sem mudança no grupo: a viagem sem grupo não manda nada.
        let participantes = grupo?.paraSalvar
        Task {
            if let ciclo {
                // Viagem que ainda não subiu (sem `backendId`) também edita: o
                // `editCiclo` a acha pelo id local e o envio sobe a versão nova.
                guard (ciclo.dias ?? []).contains(where: { $0.deletadoEm == nil }) else {
                    // Sem os dias locais, `editCiclo` recriaria todos os dias com clientIds novos:
                    // a viagem ficaria com dias duplicados ou em datas erradas.
                    salvando = false
                    mostrarErroSalvar("Os dias da viagem ainda estão carregando. Tente de novo em instantes.")
                    return
                }
                let novosDias = cicloViewModel.createAllDiasLoteRequest(de: ida, ate: volta)
                // Portador fora do contexto (o `editCiclo` só lê os campos):
                // mexer no `ciclo` antes da chamada deixaria a viagem alterada
                // em memória quando o envio é recusado (ErroSemEspaco).
                let cicloEditado = CicloSoftex(userId: ciclo.userId, valor_total: total,
                                             gasto_total: ciclo.gasto_total,
                                             periodo: periodoCurto(ida, volta),
                                             diaria: ValoresViagem.diaria(total: total, dias: novosDias.count),
                                             titulo: titulo, dias: nil)
                do {
                    try await cicloViewModel.editCiclo(id: ciclo.id, ciclo: cicloEditado, dias: novosDias,
                                                       moeda: moeda, participantes: participantes)
                } catch {
                    salvando = false
                    // Mesmo aviso do ramo de criação: ErroSemEspaco e
                    // ErroGrupoComGasto já trazem a frase exata; o formulário
                    // fica aberto.
                    mostrarErroSalvar(error is ErroSemEspaco || error is ErroGrupoComGasto || error is ViagemApagada
                        ? error.localizedDescription
                        : "Não foi possível salvar a viagem. Tente novamente.")
                    return
                }
            } else {
                do {
                    try await cicloViewModel.createNewCiclo(inicio: ida, fim: volta,
                                                            totalValue: total, titulo: titulo, moeda: moeda)
                } catch {
                    salvando = false
                    // Aviso no próprio formulário: o alerta da raiz não aparece
                    // sobre esta tela (fullScreenCover) e seria um aviso em dobro.
                    // ErroSemEspaco (sem espaço + sem internet) já traz a frase
                    // exata do motivo; o formulário fica aberto.
                    mostrarErroSalvar(error is ErroSemEspaco
                        ? error.localizedDescription
                        : "Não foi possível criar a viagem. Tente novamente.")
                    return
                }
            }
            // Estado da tela zerado antes de fechar (AGENTS.md, armadilha 4).
            salvando = false
            fechar()
        }
    }

    private func periodoCurto(_ ida: DiaCivil, _ volta: DiaCivil) -> String {
        "\(dataCurta(ida)) - \(dataCurta(volta))"
    }
}

/// Campo agrupado da tela: rótulo pequeno sobre o valor, superfície sem borda;
/// `destacado` desenha a borda da marca (o campo em edição).
private struct CampoFormulario<Conteudo: View>: View {
    let rotulo: String
    var destacado: Bool = false
    @ViewBuilder let conteudo: Conteudo

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(rotulo)
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
                .accessibilityHidden(true)
            conteudo
        }
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .overlay {
            if destacado {
                RoundedRectangle(cornerRadius: Raio.lista, style: .continuous)
                    .strokeBorder(Tema.marca, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
    }
}

#Preview {
    NewCicloView()
        .environmentObject(CiclosViewModel())
        .environmentObject(ErrorManager())
}

struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
