//
//  PerfilView.swift
//  SoftSpend
//
//  Created by Gabriel fontes on 07/05/26.
//

import SwiftUI

/// Tela 17: perfil e ajustes. Conta (nome, e-mail, senha), preferências
/// (avisos de diária, leitura automática do comprovante, tema), sair e excluir
/// a conta. Sem estatísticas em cartões; "Ambiente API" só em build de desenvolvimento.
struct PerfilView: View {
    let usuario: UsuarioMenu

    @ObservedObject private var authService = AuthService.shared
    @ObservedObject private var assinatura = AssinaturaViewModel.shared
    @State private var mostrarGerenciarAssinatura = false
    /// "Bloquear o app" (docs/bloqueio-do-app.md, seção Perfil).
    @ObservedObject private var bloqueio = BloqueioDoApp.shared
    /// O iPhone tem código; relido ao abrir o Perfil e ao voltar dos Ajustes.
    @State private var aparelhoTemTrava = true
    @State private var confirmandoBloqueio = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var abrirURL

    /// Ausente = ligado (`AvisoDiaria.ativos`).
    @AppStorage(AvisoDiaria.chaveAtivos) private var avisosDiaria = true
    /// Ausente = ligado (`LembreteFimDoDiaApp.ativo`).
    @AppStorage(LembreteFimDoDiaApp.chaveAtivo) private var lembreteFimDoDia = true
    @State private var permissaoNotificacoes: PermissaoDeLembrete = .naoPerguntada
    @Environment(\.modelContext) private var modelContext
    /// `nil` = ainda não perguntado; `true` = permitiu; `false` = "Agora não".
    @AppStorage(Consentimento.chave) private var leituraAutomatica: Bool?
    @AppStorage(PreferenciaTema.chave) private var tema: PreferenciaTema = .automatico

    @State private var confirmarExclusao = false
    /// Cartões que já chegaram pela ação "Registrar gasto" (§1.10), cada um
    /// com a chave liga/desliga.
    @State private var cartoesApplePay: [CartaoApplePay] = []
    /// Frase mostrada no lugar do rodapé quando a escolha do cartão não grava.
    @State private var erroSalvarCartaoApplePay: String?

    #if DEBUG
    @State private var ambiente: APIEnvironment = APIConfig.shared.current
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                cabecalho
                // Sempre disponível, mesmo com BILLING_ENFORCEMENT=off: é por
                // aqui que a revisão da Apple chega à compra (§3.2 e §4).
                secao("Assinatura")
                grupo {
                    NavigationLink {
                        PlanosAssinaturaView()
                    } label: {
                        linhaLink("Assinatura", valor: assinatura.resumo)
                    }
                }
                secao("Conta")
                grupo {
                    linhaValor("Nome", usuario.nome.isEmpty ? "—" : usuario.nome)
                    divisoria
                    linhaValor("E-mail", usuario.email.isEmpty ? "—" : usuario.email)
                    divisoria
                    linhaValor("Senha", "••••••••")
                        .accessibilityValue("oculta")
                }
                secao("Preferências")
                grupo {
                    linhaBloqueio
                    divisoria
                    linhaToggle("Avisos de diária", isOn: Binding(
                        get: { avisosDiaria },
                        set: { alternarAvisosDiaria($0) }
                    ))
                    divisoria
                    linhaToggle("Lembrete de fim do dia", isOn: Binding(
                        get: { lembreteFimDoDia },
                        set: { alternarLembrete($0) }
                    ))
                    divisoria
                    linhaToggle("Leitura automática (comprovante e fatura)", isOn: Binding(
                        get: { leituraAutomatica == true },
                        set: { leituraAutomatica = $0 }
                    ))
                    divisoria
                    NavigationLink {
                        ComoLigarApplePayView()
                    } label: {
                        linhaLink("Apple Pay (atalho)")
                    }
                    divisoria
                    linhaTema
                }
                if mostrarAvisoNotificacoesDesligadas {
                    avisoNotificacoesDesligadas
                }
                Text("Ligada, a foto ou o arquivo (comprovante ou fatura do cartão) é enviado para um serviço de leitura (Claude (Anthropic)).")
                    .font(.footnote)
                    .foregroundStyle(Tema.textoFraco)
                    .padding(.horizontal, Espaco.g)
                    .padding(.top, Espaco.p)

                secao("Cartões do Apple Pay")
                if cartoesApplePay.isEmpty {
                    Text("Os cartões que chegarem pela automação aparecem aqui, cada um com uma chave liga/desliga.")
                        .font(.footnote)
                        .foregroundStyle(Tema.textoFraco)
                        .padding(.horizontal, Espaco.g)
                } else {
                    grupo {
                        ForEach(cartoesApplePay) { cartao in
                            if cartao.id != cartoesApplePay.first?.id { divisoria }
                            linhaToggle(cartao.nome, isOn: Binding(
                                get: { cartao.ligado },
                                set: { ligado in
                                    let salvou = CartoesApplePay.shared.definirLigado(
                                        nome: cartao.nome, userId: cartao.userId, ligado: ligado)
                                    if salvou {
                                        erroSalvarCartaoApplePay = nil
                                    } else {
                                        let texto = "Não foi possível salvar a escolha deste cartão. Tente de novo."
                                        erroSalvarCartaoApplePay = texto
                                        AccessibilityNotification.Announcement(texto).post()
                                    }
                                    recarregarCartoes()
                                }
                            ))
                        }
                    }
                    if let erro = erroSalvarCartaoApplePay {
                        Text(erro)
                            .font(.footnote)
                            .foregroundStyle(Tema.estouro)
                            .padding(.horizontal, Espaco.g)
                            .padding(.top, Espaco.p)
                    } else {
                        Text("Cartão desligado tem as compras ignoradas. Desligar não apaga os gastos já lançados.")
                            .font(.footnote)
                            .foregroundStyle(Tema.textoFraco)
                            .padding(.horizontal, Espaco.g)
                            .padding(.top, Espaco.p)
                    }
                }

                secao("Sobre")
                grupo {
                    Link(destination: LinksLegais.termos) {
                        linhaLink("Termos de Uso")
                    }
                    divisoria
                    Link(destination: LinksLegais.privacidade) {
                        linhaLink("Política de Privacidade")
                    }
                    divisoria
                    Link(destination: LinksLegais.suporte) {
                        linhaLink("Suporte")
                    }
                }
                // As páginas ainda não existem no site; cada linha só abre o Safari.
                Text("Termos, privacidade e ajuda abrem no Safari.")
                    .font(.footnote)
                    .foregroundStyle(Tema.textoFraco)
                    .padding(.horizontal, Espaco.g)
                    .padding(.top, Espaco.p)

                #if DEBUG
                if !CommandLine.arguments.contains("-demo") {
                    secao("Desenvolvimento")
                    ambienteAPI
                }
                #endif

                VStack(spacing: Espaco.g) {
                    Button("Sair da conta") { authService.logout() }
                        .font(.body)
                        .foregroundStyle(Tema.estouro)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    Button("Excluir conta") { confirmarExclusao = true }
                        .font(.footnote)
                        .foregroundStyle(Tema.textoFraco)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .disabled(authService.isLoading)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 28)
            }
            .padding(.horizontal, Espaco.g + 2)
            .padding(.bottom, Espaco.g + 8)
            .larguraLegivel()
        }
        .background(Tema.fundo.ignoresSafeArea())
        .navigationTitle("Perfil e ajustes")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            erroSalvarCartaoApplePay = nil
            recarregarCartoes()
            aparelhoTemTrava = bloqueio.aparelhoTemTrava()
        }
        .onChange(of: scenePhase) { _, fase in
            if fase == .active {
                aparelhoTemTrava = bloqueio.aparelhoTemTrava()
                Task { await relerPermissaoNotificacoes() }
            }
        }
        .task {
            await relerPermissaoNotificacoes()
            await assinatura.carregarEstado()
        }
        .confirmationDialog("Excluir conta permanentemente?", isPresented: $confirmarExclusao,
                            titleVisibility: .visible) {
            Button("Excluir minha conta", role: .destructive) {
                Task { await authService.deleteAccount() }
            }
            Button("Gerenciar assinatura") { mostrarGerenciarAssinatura = true }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Todos os seus dados, ciclos e gastos serão apagados. Esta ação não pode ser desfeita.\n\nExcluir a conta não cancela uma assinatura da App Store.")
        }
        .gerenciarAssinatura(isPresented: $mostrarGerenciarAssinatura)
    }

    // MARK: Partes

    /// Relê a lista de cartões do usuário logado (§1.10). `UsuarioSalvo`
    /// cobre o app acordado pela ação antes do `checkAuthentication` encher
    /// `currentUser`; sem usuário, a seção mostra só o texto de espera.
    private func recarregarCartoes() {
        guard let userId = authService.currentUser?.id ?? UsuarioSalvo.id() else {
            cartoesApplePay = []
            return
        }
        cartoesApplePay = CartoesApplePay.shared.ler(userId: userId)
    }

    private var mostrarAvisoNotificacoesDesligadas: Bool {
        AvisoNotificacoesDesligadas.mostrar(permissao: permissaoNotificacoes,
                                            avisosAtivos: avisosDiaria,
                                            lembreteAtivo: lembreteFimDoDia)
    }

    private var avisoNotificacoesDesligadas: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("As notificações estão desligadas nos Ajustes do iPhone.")
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
                .fixedSize(horizontal: false, vertical: true)
            Button("Abrir Ajustes", action: abrirAjustesDeNotificacoes)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Tema.marcaTexto)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, Espaco.g)
        .padding(.top, Espaco.p)
    }

    private func abrirAjustesDeNotificacoes() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        abrirURL(url)
    }

    private func relerPermissaoNotificacoes() async {
        permissaoNotificacoes = await CentralDeLembretesDoSistema.compartilhada.permissao()
    }

    private func alternarAvisosDiaria(_ ligar: Bool) {
        guard ligar != avisosDiaria else { return }
        avisosDiaria = ligar
        Task { await relerPermissaoNotificacoes() }
    }

    /// Ligar e desligar pedem antes o Face ID, o Touch ID ou o código;
    /// cancelou, fica como estava. Sem código no iPhone: desligada, a chave
    /// fica apagada; ligada, ela continua ligada e desliga sem pedido.
    private var linhaBloqueio: some View {
        VStack(alignment: .leading, spacing: 0) {
            linhaToggle("Bloquear o app", isOn: Binding(
                get: { bloqueio.ativo },
                set: { ligar in alternarBloqueio(ligar) }
            ))
            .disabled(confirmandoBloqueio || (!aparelhoTemTrava && !bloqueio.ativo))
            Text(apoioBloqueio)
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Espaco.g)
                .padding(.bottom, Espaco.m)
        }
    }

    private var apoioBloqueio: String {
        if aparelhoTemTrava {
            return "Pede o Face ID, o Touch ID ou o código do iPhone ao abrir o SoftSpend."
        }
        if bloqueio.ativo {
            return "O iPhone está sem código: o SoftSpend abre sem pedir até você ligar de novo."
        }
        return "Ligue o código do iPhone para usar esta opção."
    }

    /// "Lembrete de fim do dia": grava a chave e refaz os lembretes lendo o
    /// banco. Ligar pede a permissão de notificação se ela ainda não foi
    /// perguntada (regra 7) e só replaneja depois da resposta; desligar
    /// tira todos os `lembrete-` pendentes.
    private func alternarLembrete(_ ligar: Bool) {
        guard ligar != lembreteFimDoDia else { return }
        lembreteFimDoDia = ligar
        let userId = authService.currentUser?.id ?? ""
        let contexto = modelContext
        Task {
            if ligar { await LembreteFimDoDiaApp.pedirPermissaoAoLigar() }
            LembreteFimDoDiaApp.replanejar(contexto: contexto, userId: userId)
            await relerPermissaoNotificacoes()
        }
    }

    private func alternarBloqueio(_ ligar: Bool) {
        guard !confirmandoBloqueio, ligar != bloqueio.ativo else { return }
        let temTravaAgora = bloqueio.aparelhoTemTrava()
        aparelhoTemTrava = temTravaAgora
        if !temTravaAgora {
            // Não há o que conferir: ligar não abre pedido e desligar grava direto.
            if !ligar { bloqueio.desligar() }
            return
        }
        confirmandoBloqueio = true
        Task {
            if ligar {
                await bloqueio.ligarComConfirmacao()
            } else {
                await bloqueio.desligarComConfirmacao()
            }
            confirmandoBloqueio = false
            aparelhoTemTrava = bloqueio.aparelhoTemTrava()
        }
    }

    private var cabecalho: some View {
        VStack(spacing: Espaco.p) {
            Text(usuario.iniciais)
                .font(.title2.weight(.bold))
                .foregroundStyle(Tema.marcaTexto)
                .frame(width: 80, height: 80)
                .background(Tema.marcaFundo, in: Circle())
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text(usuario.nome.isEmpty ? "Usuário" : usuario.nome)
                .font(.title3.weight(.bold))
                .foregroundStyle(Tema.texto)
                .multilineTextAlignment(.center)
            if !usuario.email.isEmpty {
                Text(usuario.email)
                    .font(.subheadline)
                    .foregroundStyle(Tema.textoFraco)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Espaco.p)
        .accessibilityElement(children: .combine)
    }

    private func secao(_ titulo: String) -> some View {
        Text(titulo)
            .font(.title3.weight(.bold))
            .foregroundStyle(Tema.texto)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Espaco.p)
            .padding(.top, 28)
            .padding(.bottom, Espaco.m)
    }

    private func grupo<C: View>(@ViewBuilder _ conteudo: () -> C) -> some View {
        VStack(spacing: 0) { conteudo() }
            .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }

    private var divisoria: some View {
        Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, Espaco.g)
    }

    private func linhaValor(_ titulo: String, _ valor: String) -> some View {
        HStack(spacing: Espaco.m) {
            Text(titulo)
                .foregroundStyle(Tema.texto)
            Spacer(minLength: Espaco.p)
            Text(valor)
                .foregroundStyle(Tema.textoFraco)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.body)
        .padding(.horizontal, Espaco.g)
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
    }

    private func linhaToggle(_ titulo: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(titulo)
                .font(.body)
                .foregroundStyle(Tema.texto)
                .fixedSize(horizontal: false, vertical: true)
        }
        .tint(Tema.marcaBotao)
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, Espaco.p)
        .frame(minHeight: 50)
    }

    private func linhaLink(_ titulo: String, valor: String? = nil) -> some View {
        HStack(spacing: Espaco.m) {
            Text(titulo)
                .font(.body)
                .foregroundStyle(Tema.texto)
            Spacer(minLength: Espaco.p)
            if let valor {
                Text(valor)
                    .font(.body)
                    .foregroundStyle(Tema.textoFraco)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Tema.textoFraco)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, Espaco.g)
        .frame(minHeight: 50)
    }

    private var linhaTema: some View {
        HStack(spacing: Espaco.m) {
            Text("Tema")
                .font(.body)
                .foregroundStyle(Tema.texto)
            Spacer(minLength: Espaco.p)
            Menu {
                Picker("Tema", selection: $tema) {
                    ForEach(PreferenciaTema.allCases) { opcao in
                        Text(opcao.nome).tag(opcao)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(tema.nome)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.body)
                .foregroundStyle(Tema.textoFraco)
            }
            .accessibilityLabel("Tema, \(tema.nome)")
        }
        .padding(.horizontal, Espaco.g)
        .frame(minHeight: 50)
    }

    #if DEBUG
    private var ambienteAPI: some View {
        VStack(alignment: .leading, spacing: Espaco.p) {
            Text("Ambiente API (só em desenvolvimento)")
                .font(.footnote)
                .foregroundStyle(Tema.textoFraco)
            Picker("Ambiente API", selection: $ambiente) {
                ForEach(APIEnvironment.allCases, id: \.self) { env in
                    Text(env.displayName).tag(env)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: ambiente) { _, novo in
                APIConfig.shared.current = novo
            }
        }
        .padding(Espaco.g)
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
    }
    #endif
}

#Preview("Claro") {
    NavigationStack {
        PerfilView(usuario: UsuarioMenu(nome: "João Victor Farhat", email: "joao@empresa.com"))
    }
    .preferredColorScheme(.light)
}

#Preview("Escuro") {
    NavigationStack {
        PerfilView(usuario: UsuarioMenu(nome: "João Victor Farhat", email: "joao@empresa.com"))
    }
    .preferredColorScheme(.dark)
}
