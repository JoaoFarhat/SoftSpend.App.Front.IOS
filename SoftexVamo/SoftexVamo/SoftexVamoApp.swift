//
//  SoftexVamoApp.swift
//  SoftexVamo
//
//  Created by Gabriel fontes on 25/03/26.
//

import SwiftUI
import SwiftData
import UserNotifications

@main
struct SoftexVamoApp: App {
    @StateObject var listViewModel: CiclosViewModel
    @StateObject var authService = AuthService.shared
    @StateObject private var networkMonitor = NetworkMonitor.shared
    @StateObject var errorManager = ErrorManager()
    /// Bloqueio do app (docs/bloqueio-do-app.md): a cortina é uma janela
    /// própria por cima da cena (`CortinaNaCena`), ligada pelo próprio bloqueio.
    @StateObject private var bloqueio = BloqueioDoApp.shared
    /// Tema de Perfil e ajustes (Automático segue o iPhone).
    @AppStorage(PreferenciaTema.chave) private var tema: PreferenciaTema = .automatico
    @Environment(\.scenePhase) private var scenePhase

    let modelContainer: ModelContainer

    init() {
        // Container único (`BancoLocal`): o app e o App Intent "Registrar gasto"
        // (Apple Pay) usam o mesmo — ver Models/BancoLocal.swift.
        self.modelContainer = BancoLocal.container
        let viewModel = CiclosViewModel()
        let errorManager = ErrorManager()
        viewModel.errorManager = errorManager
        // Mesmo ErrorManager do alerta da raiz (`errorAlert` em `raiz`).
        AuthService.shared.errorManager = errorManager
        self._listViewModel = StateObject(wrappedValue: viewModel)
        self._errorManager = StateObject(wrappedValue: errorManager)
        // Avisos de diária aparecem também com o app aberto.
        UNUserNotificationCenter.current().delegate = AvisosNotificacaoDelegate.compartilhado
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if VitrineView.ativa {
                    VitrineView()
                } else if let estado = DemoInicioView.pedido {
                    DemoInicioView(estado: estado)
                } else {
                    raiz
                }
                #else
                raiz
                #endif
            }
            .preferredColorScheme(tema.esquema)
            // Toque fora de um campo fecha o teclado, no app inteiro (no lugar do botão "OK", 10/11).
            .task { FecharTeclado.shared.instalar() }
            .onChange(of: tema, initial: true) { _, novo in
                // `preferredColorScheme(nil)` nem sempre desfaz um tema forçado
                // antes; a janela segue a escolha (Automático = do iPhone).
                let estilo: UIUserInterfaceStyle = switch novo {
                case .automatico: .unspecified
                case .claro: .light
                case .escuro: .dark
                }
                for cena in UIApplication.shared.connectedScenes {
                    (cena as? UIWindowScene)?.windows.forEach { $0.overrideUserInterfaceStyle = estilo }
                }
            }
            .onChange(of: scenePhase) { _, fase in
                // A ação "Registrar gasto" (Apple Pay) pode acordar o app com o
                // iPhone trancado: o token (WhenUnlockedThisDeviceOnly) fica
                // ilegível e o `AuthService` nasce com isAuthenticated == false.
                // Reler ao ativar evita um falso logout; checkAuthentication só
                // lê, nunca apaga nada. Ver docs/cartao-sem-open-finance.md §1.3.
                if fase == .active, !authService.isAuthenticated {
                    authService.checkAuthentication()
                }
                // Par de tokens renovado que o Keychain recusou gravar
                // (ex.: o iPhone trancou na ida e volta): a volta para o
                // primeiro plano é uma das horas de tentar gravar de novo
                // (docs/keychain-login.md §1.1, regra 4). Sem pendente o
                // custo é zero.
                if fase == .active {
                    NetworkManager.shared.tentarGravarParPendente()
                }
                // Estado da assinatura relido ao voltar para o primeiro plano,
                // reenviando as compras pendentes (só com login; sem login não
                // faz nada).
                if fase == .active {
                    Task { await AssinaturaViewModel.shared.voltouAoPrimeiroPlano() }
                }
                // Alterações feitas sem internet sobem ao voltar para o app,
                // não só ao abri-lo do zero (o `configure` só roda na partida).
                if fase == .active, authService.isAuthenticated {
                    Task { await SyncManager.shared.sync(forcar: true) }
                }
            }
            // Bloqueio do app: `initial` porque a primeira abertura (a fase
            // inicial) é a partida a frio, que tranca com sessão. Ativa =
            // volta à frente; segundo plano = saída (conta os 30 s).
            .onChange(of: scenePhase, initial: true) { _, fase in
                bloqueio.mudouFase(fase)
                // Conta excluída cuja limpeza local não terminou (banco
                // ocupado, arquivo travado): tenta de novo a cada vez que o
                // app fica ativo, até concluir (docs/exclusao-de-conta.md).
                // Sem marcador o custo é uma leitura do UserDefaults.
                if fase == .active {
                    authService.retomarLimpezasPendentes()
                }
            }
        }
        .modelContainer(modelContainer)
    }

    private var raiz: some View {
        Group {
            if authService.isAuthenticated {
                MainView()
                    .environmentObject(listViewModel)
                    .id(authService.currentUser?.id)
            } else {
                LoginView()

            }
        }
        // Faixa só quando o banco abriu em memória por falta de espaço; na
        // abertura normal a raiz fica como antes do #251.
        .safeAreaInset(edge: .top) {
            if BancoLocal.semEspacoNoDisco {
                avisoSemEspaco
            }
        }
        // iPhone sem código: o pedido respondeu "sem trava" e o bloqueio
        // desligou para a pessoa não ficar presa fora do app.
        .alert("Bloqueio desligado", isPresented: $bloqueio.avisoSemTrava) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(BloqueioDoApp.mensagemSemTrava)
        }
        .environmentObject(authService)
        .environmentObject(errorManager)
        // Único alerta de erro do app: CiclosViewModel, AuthService e as telas
        // que usam `errorManager` (exportar, excluir viagem, apagar gasto...).
        .errorAlert(errorManager: errorManager)
        // Assinatura (docs/assinatura.md §3.2): `Transaction.updates` ouvido
        // desde a abertura do app, e as compras ainda não aceitas pelo
        // servidor reenviadas. Transação sem login fica sem `finish()`.
        .task { AssinaturaViewModel.shared.iniciar() }
        .onChange(of: authService.currentUser?.id) { _, _ in
            // Com userId nos models, não precisa limpar dados no logout —
            // cada usuário só vê os próprios dados via filtro por userId.
            // Dados offline pendentes de sync são preservados para quando
            // o usuário original logar novamente.
            listViewModel.reset()
            // Esquece o estado da conta anterior; com login, relê e reenvia
            // as compras pendentes com o token desta conta.
            Task { await AssinaturaViewModel.shared.trocouUsuario() }
        }
    }

    /// Faixa fixa no topo quando o banco só abriu em memória por falta de
    /// espaço (`BancoLocal.semEspacoNoDisco`): nada é gravado até o usuário
    /// liberar espaço e reabrir o app. Aparece logado ou não.
    private var avisoSemEspaco: some View {
        HStack(spacing: 5) {
            Image(systemName: "internaldrive")
                .accessibilityHidden(true)
            Text(BancoLocal.avisoSemEspaco)
        }
        .font(.caption)
        .foregroundStyle(Tema.alertaTexto)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .padding(.horizontal, Espaco.p)
        .background(Tema.superficie)
    }

}
