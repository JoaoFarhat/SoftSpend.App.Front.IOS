//
//  MainView.swift
//  SoftexVamo
//
//  Created by Joao Victor on 06/04/26.
//

import SwiftUI
import SwiftData
import UIKit
import Combine

/// Abas da barra de baixo. O redesenho tinha tirado a barra e deixado tudo no menu do avatar, e o
/// usuário não achava as telas (decisão do usuário de 10/11: voltar com 3 abas).
enum Aba: Hashable, CaseIterable {
    case inicio, viagens, gastos

    var titulo: String {
        switch self {
        case .inicio: "Início"
        case .viagens: "Viagens"
        case .gastos: "Gastos"
        }
    }

    var simbolo: String {
        switch self {
        case .inicio: "house"
        case .viagens: "suitcase"
        case .gastos: "list.bullet"
        }
    }
}

/// Raiz do app autenticado: uma barra com 3 abas (Início, Viagens, Gastos), cada uma com a própria
/// `NavigationStack`. O avatar do início fica só com o que é da conta (Perfil e ajustes, Sair).
/// A barra é desenhada à mão, igual à do Safeel (pedido do usuário de 10/11): ícone, nome em negrito
/// na aba ativa e um traço embaixo dela.
struct MainView: View {
    @EnvironmentObject var viewModel: CiclosViewModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var syncManager = SyncManager.shared
    @ObservedObject private var authService = AuthService.shared
    @ObservedObject private var assinatura = AssinaturaViewModel.shared
    @ObservedObject private var rede = NetworkMonitor.shared

    /// "Hoje" fixo (modo de demonstração, DEBUG). `nil` = data atual, que
    /// acompanha a virada do dia e a volta do app para o primeiro plano.
    var hojeFixo: Date? = nil
    /// Desligado só no modo de demonstração, que não tem usuário nem rede.
    var sincronizar: Bool = true
    var origem: String? = nil
    var usuario: UsuarioMenu? = nil
    var menuInicial: Bool = false
    /// Pilha e lançamento abertos ao entrar (modo de demonstração, DEBUG).
    var caminhoInicial: [Rota] = []
    var lancamentoInicial: Lancamento? = nil

    @State private var aba: Aba = .inicio
    /// Abas já abertas ficam vivas (escondidas), preservando a pilha e a rolagem de cada uma.
    @State private var visitadas: Set<Aba> = [.inicio]
    /// Teclado na tela: a barra sai (10/11, no iPhone ela subia junto com o teclado e o "OK" do
    /// teclado numérico ficava por cima dela).
    @State private var tecladoAberto = false

    /// A barra some com o teclado aberto e na Nova viagem, que é um formulário com o próprio "Cancelar".
    private var mostrarBarra: Bool {
        !tecladoAberto && caminhos[aba]?.last != .novaViagem
    }
    /// Pilha de cada aba: trocar de aba não perde onde o usuário estava na outra.
    @State private var caminhos: [Aba: [Rota]] = [:]
    /// Relógio do início: atualizado na virada do dia e ao voltar para o app.
    @State private var agora: Date = .now

    private var hoje: Date { hojeFixo ?? agora }

    private var usuarioAtual: UsuarioMenu {
        if let usuario { return usuario }
        let u = authService.currentUser
        return UsuarioMenu(nome: u?.nome ?? "", email: u?.email ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                ForEach(Aba.allCases.filter(visitadas.contains), id: \.self) { item in
                    let ativa = item == aba
                    conteudo(item)
                        .opacity(ativa ? 1 : 0)
                        .allowsHitTesting(ativa)
                        .accessibilityHidden(!ativa)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if mostrarBarra {
                if let texto = assinatura.textoFaixa {
                    faixaAssinatura(texto)
                }
                if let texto = textoAvisoDeEnvio(semInternet: !rede.isConnected,
                                                 pendentes: syncManager.pendentesRestantes) {
                    avisoDeEnvio(texto)
                }

                Divider()

                HStack(spacing: 0) {
                    ForEach(Aba.allCases, id: \.self) { item in
                        BotaoAba(aba: item, selecionada: item == aba) { selecionar(item) }
                    }
                }
                .padding(.horizontal, Espaco.p)
                .padding(.top, Espaco.p)
                .larguraLegivel()
                .background {
                    Tema.superficie.ignoresSafeArea(edges: .bottom)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            tecladoAberto = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            tecladoAberto = false
        }
        .environment(\.abrirRota) { abrir($0) }
        .tint(Tema.marcaTexto)
        // Ação bloqueada pela assinatura, toque na faixa ou 403 direto: a
        // tela de planos abre em folha por cima de tudo (§3.5), inclusive
        // das capas de lançar gasto e de importar fatura.
        .sheet(isPresented: $assinatura.planosAbertos) {
            NavigationStack {
                PlanosAssinaturaView()
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Fechar") { assinatura.planosAbertos = false }
                        }
                    }
            }
        }
        .task {
            guard sincronizar else { return }
            viewModel.fetchCiclosResumo()
        }
        .onAppear {
            viewModel.modelContext = modelContext
            viewModel.configurarObservadorViagens(modelContainer: modelContext.container)
            if !caminhoInicial.isEmpty, caminhos.isEmpty { abrirInicial(caminhoInicial) }
            guard sincronizar else { return }
            // Partida a frio também é "a cena ficou ativa" (o `onChange` do
            // `scenePhase` não roda na primeira fase): os lembretes de fim
            // do dia são refeitos mesmo sem internet para ler o servidor.
            replanejarLembretesDoFimDoDia()
            syncManager.configure(container: modelContext.container)
            syncManager.limparDadosMortos(context: modelContext)
        }
        .onChange(of: scenePhase) { _, fase in
            if fase == .active { agora = .now }
            // Viagem compartilhada: a outra pessoa lança a qualquer hora e não
            // há push nesta versão. Ao voltar, relê a viagem aberta.
            if fase == .active, sincronizar {
                Task { await viewModel.releerViagemAberta() }
            }
            // O widget pode recarregar assim que o app sai: o resumo do App
            // Group sai daqui com as últimas alterações (gasto lançado sem
            // passar pelo `salvarLocal` também entra). O `atualizar` relê as
            // viagens do banco — `allCiclos` pode estar vazia ou paginada.
            if fase == .background {
                PainelHojeApp.atualizar(contexto: modelContext,
                                        userId: authService.currentUser?.id ?? "",
                                        hoje: hoje,
                                        calendario: DiaDoCalendario.calendarioDoAparelho())
            }
            // Lembretes de fim do dia: refeitos ao voltar (gasto que entrou
            // pelo atalho com o app fechado, permissão mudada nos Ajustes,
            // dia novo) e ao sair, sempre lendo as viagens do banco.
            if fase == .active || fase == .background {
                replanejarLembretesDoFimDoDia()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            agora = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in
            agora = .now
            replanejarLembretesDoFimDoDia()
        }
        .onChange(of: syncManager.isSyncing) { _, isSyncing in
            if sincronizar, !isSyncing {
                viewModel.fetchCiclosResumo()
            }
        }
    }

    private func replanejarLembretesDoFimDoDia() {
        guard sincronizar else { return }
        LembreteFimDoDiaApp.replanejar(contexto: modelContext,
                                       userId: authService.currentUser?.id ?? "")
    }

    /// Faixa da assinatura (§3.5): "Seu pagamento falhou" em alerta ou
    /// "Teste grátis até DD/MM" discreta, sobre a barra de abas como o
    /// aviso de pendências. O toque abre a tela de planos.
    private func faixaAssinatura(_ texto: String) -> some View {
        Button { assinatura.pedirPlanos() } label: {
            HStack(spacing: 5) {
                Image(systemName: assinatura.pagamentoFalhando
                      ? "exclamationmark.triangle.fill" : "sparkles")
                    .accessibilityHidden(true)
                Text(texto)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .accessibilityHidden(true)
            }
            .font(.caption)
            .foregroundStyle(assinatura.pagamentoFalhando ? Tema.alertaTexto : Tema.textoFraco)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, Espaco.p)
            .background(Tema.superficie)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Abre os planos")
    }

    /// Faixa discreta sobre a barra de abas: "Sem internet" (o app segue
    /// funcionando com o que está no iPhone) e/ou "N alterações aguardando
    /// envio" enquanto o sync ainda tem itens na fila (`textoAvisoDeEnvio`).
    private func avisoDeEnvio(_ texto: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: rede.isConnected ? "icloud.slash" : "wifi.slash")
                .accessibilityHidden(true)
            Text(texto)
        }
        .font(.caption)
        .foregroundStyle(Tema.textoFraco)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Tema.superficie)
    }

    @ViewBuilder
    private func conteudo(_ item: Aba) -> some View {
        switch item {
        case .inicio:
            pilha(.inicio) {
                InicioView(hoje: hoje, origem: origem, usuario: usuarioAtual, menuInicial: menuInicial,
                           lancamentoInicial: lancamentoInicial)
                    .navigationTitle("Início")
                    .toolbar(.hidden, for: .navigationBar)
            }
        case .viagens:
            pilha(.viagens) {
                ViagensView(hoje: hoje, origem: origem)
            }
        case .gastos:
            pilha(.gastos) {
                // Os gastos da viagem do início (a que o usuário está vendo), como o "Ver todos".
                TodosGastosView(cicloId: viewModel.cicloInicioEm(hoje)?.id, filtro: .todos, raiz: true)
            }
        }
    }

    /// Toque numa aba: abre a aba; tocar de novo na aba aberta volta para a raiz dela.
    private func selecionar(_ item: Aba) {
        if item == aba {
            caminhos[item] = []
        } else {
            aba = item
            visitadas.insert(item)
        }
    }

    /// Uma aba: a tela raiz numa `NavigationStack` com a pilha daquela aba.
    private func pilha<Raiz: View>(_ aba: Aba, @ViewBuilder raiz: () -> Raiz) -> some View {
        NavigationStack(path: Binding(get: { caminhos[aba] ?? [] }, set: { caminhos[aba] = $0 })) {
            raiz()
                .navigationDestination(for: Rota.self) { rota in
                    DestinoRota(rota: rota, hoje: hoje, origem: origem, usuario: usuarioAtual)
                }
        }
    }

    /// "Viagens" é uma aba: troca de aba em vez de empilhar a mesma lista de novo. O resto empilha
    /// na aba atual. "Nova viagem" é o bloqueio da §3.5: sem acesso, `permiteAbrir` pede os planos.
    private func abrir(_ rota: Rota) {
        if rota == .viagens {
            selecionar(.viagens)
        } else if assinatura.permiteAbrir(rota) {
            // Entrou com o código: a viagem toma o lugar da tela do código
            // (voltar leva para Viagens, não para o campo já usado).
            if case .viagem = rota, caminhos[aba]?.last == .entrarComCodigo {
                caminhos[aba]?.removeLast()
            }
            caminhos[aba, default: []].append(rota)
        }
    }

    /// Pilha de entrada do modo de demonstração: começando por Viagens, abre na aba Viagens.
    private func abrirInicial(_ rotas: [Rota]) {
        if rotas.first == .viagens {
            selecionar(.viagens)
            caminhos[.viagens] = Array(rotas.dropFirst())
        } else {
            caminhos[.inicio] = rotas
        }
    }
}

/// Botão da barra de abas, no desenho do Safeel: ícone, nome (negrito quando ativa) e um traço
/// embaixo da aba ativa.
private struct BotaoAba: View {
    let aba: Aba
    let selecionada: Bool
    let acao: () -> Void

    var body: some View {
        Button(action: acao) {
            VStack(spacing: 2) {
                Image(systemName: aba.simbolo)
                    .font(.body)
                Text(aba.titulo)
                    .font(.caption2)
                    .fontWeight(selecionada ? .bold : .regular)
                Capsule()
                    .fill(selecionada ? Tema.texto : .clear)
                    .frame(width: 24, height: 3)
            }
            .foregroundStyle(selecionada ? Tema.texto : Tema.textoFraco)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(aba.titulo)
        .accessibilityAddTraits(selecionada ? [.isButton, .isSelected] : .isButton)
    }
}

/// Tela de cada rota.
private struct DestinoRota: View {
    let rota: Rota
    let hoje: Date
    let origem: String?
    let usuario: UsuarioMenu

    @EnvironmentObject var viewModel: CiclosViewModel
    @Environment(\.formularioNovaViagem) private var formularioNovaViagem

    var body: some View {
        switch rota {
        case .novaViagem:
            // A tela tem o próprio "Cancelar"; esconde a barra do sistema.
            NewCicloView(formulario: formularioNovaViagem)
                .toolbar(.hidden, for: .navigationBar)
        case .viagens:
            ViagensView(hoje: hoje, origem: origem)
        case .viagem(let id):
            // Os gastos da viagem aberta, sem trocar o ciclo do início.
            DetalheViagemView(cicloId: id, hoje: hoje)
        case .compararViagens:
            CompararViagensView(hoje: hoje)
        case .todosGastos(let filtro, let cicloId):
            // Sem viagem indicada, a do início (a que o usuário está vendo).
            TodosGastosView(cicloId: cicloId ?? viewModel.cicloInicioEm(hoje)?.id, filtro: filtro)
        case .detalheGasto(let id):
            DetalheGastoView(gastoId: id, hoje: hoje)
        case .fecharViagem(let id):
            FecharViagemView(cicloId: id, hoje: hoje)
        case .dividirViagem(let id):
            DividirViagemView(cicloId: id)
        case .convidar(let id):
            ConvidarView(cicloId: id)
        case .entrarComCodigo:
            EntrarComCodigoView()
        case .quemEstaNaViagem(let id):
            QuemEstaNaViagemView(cicloId: id)
        case .perfil:
            PerfilView(usuario: usuario)
        }
    }
}

extension CiclosViewModel {
    /// Como `cicloInicio`, com o "hoje" injetável. Com o observador pronto, a
    /// escolha usa só os intervalos já resolvidos no resumo leve — como o
    /// `observarViagemDoInicio` do Android, uma alteração de gasto não faz a
    /// seleção reler os dias do histórico inteiro.
    func cicloInicioEm(_ hoje: Date) -> CicloSoftex? {
        // O fuso do aparelho lido agora, a cada escolha: quem viaja e muda de
        // fuso vê o "hoje" novo (`docs/fuso-horario.md` §3, item 3).
        let calendario = DiaDoCalendario.calendarioDoAparelho()
        if viagensObservadasProntas {
            guard let escolhida = viagemDoInicio(viagensObservadas, hoje: hoje, calendario: calendario) else { return nil }
            return ciclo(id: escolhida.id) ?? cicloDoInicio(allCiclos, hoje: hoje, calendario: calendario)
        }
        return cicloDoInicio(allCiclos, hoje: hoje, calendario: calendario)
    }

    /// As ações de gasto do ViewModel trabalham sobre `atualCiclo`; antes de
    /// lançar, editar ou exportar a partir de outra tela, aponta para o ciclo certo.
    func garantirAtual(_ ciclo: CicloSoftex) {
        if atualCiclo.id != ciclo.id {
            abrirViagem(ciclo)
        }
    }

    func ciclo(id: UUID?) -> CicloSoftex? {
        guard let id else { return nil }
        return allCiclos.first { $0.id == id }
    }
}

#Preview {
    MainView()
        .environmentObject(CiclosViewModel())
}
