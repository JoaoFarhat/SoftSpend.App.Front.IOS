//
//  BloqueioView.swift
//  SoftSpend
//
//  A cortina do bloqueio do app (docs/bloqueio-do-app.md). Vive numa janela
//  própria por cima de cada cena (`CortinaNaCena`), acima de folhas, capas e
//  alertas: nada do app aparece por trás dela, nem na foto do seletor de apps.
//  O app de baixo continua montado — rascunhos e telas abertas voltam como
//  estavam ao desbloquear.
//

import SwiftUI
import UIKit

/// Conteúdo da cortina. Trancada: "SoftSpend bloqueado", "Desbloquear" e
/// "Sair da conta". Só privacidade (seletor de apps, segundo plano): a marca.
struct BloqueioView: View {
    @ObservedObject var bloqueio: BloqueioDoApp
    var sairDaConta: () -> Void = { AuthService.shared.logout() }

    var body: some View {
        ZStack {
            Tema.fundo.ignoresSafeArea()
            VStack(spacing: Espaco.g) {
                Spacer()
                Image(systemName: "lock.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(Tema.marcaTexto)
                    .accessibilityHidden(true)
                Text(bloqueio.cortina == .trancada ? "SoftSpend bloqueado" : "SoftSpend")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Tema.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if bloqueio.cortina == .trancada {
                    VStack(spacing: Espaco.m) {
                        BotaoPrincipal("Desbloquear") {
                            Task { await bloqueio.desbloquear() }
                        }
                        // Quem perdeu o acesso ao desbloqueio não fica preso:
                        // sair desliga o bloqueio e leva ao "Entrar".
                        Button("Sair da conta", action: sairDaConta)
                            .font(.body)
                            .foregroundStyle(Tema.estouro)
                            .frame(minHeight: 44)
                    }
                    .padding(.horizontal, Espaco.g)
                    .padding(.bottom, Espaco.g)
                }
            }
            .larguraLegivel()
        }
    }
}

/// Mostra e esconde a janela da cortina em cada cena conectada. A janela fica
/// acima dos alertas (`.alert + 1`) e é modal para o VoiceOver: nenhum gasto
/// é lido por baixo dela.
@MainActor
final class CortinaNaCena {
    static let shared = CortinaNaCena()

    private var janelas: [ObjectIdentifier: UIWindow] = [:]

    func aplicar(_ cortina: EstadoDaCortina, soltarTeclado: Bool) {
        let cenas = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        janelas = janelas.filter { $0.value.windowScene != nil }
        guard cortina != .aberta else {
            esconder()
            return
        }
        if soltarTeclado {
            // O teclado vive numa janela do sistema acima de qualquer uma do app.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
        }
        for cena in cenas {
            let chave = ObjectIdentifier(cena)
            let janela = janelas[chave] ?? criarJanela(em: cena)
            janelas[chave] = janela
            if janela.isHidden {
                // Mesmo tema da janela do app (Perfil > Tema).
                let doApp = cena.windows.first { $0 !== janela && $0.windowLevel == .normal }
                janela.overrideUserInterfaceStyle = doApp?.overrideUserInterfaceStyle ?? .unspecified
                janela.makeKeyAndVisible()
            }
        }
    }

    private func criarJanela(em cena: UIWindowScene) -> UIWindow {
        let janela = UIWindow(windowScene: cena)
        janela.windowLevel = .alert + 1
        let host = UIHostingController(rootView: BloqueioView(bloqueio: .shared))
        host.view.accessibilityViewIsModal = true
        janela.rootViewController = host
        return janela
    }

    private func esconder() {
        for janela in janelas.values where !janela.isHidden {
            janela.isHidden = true
            janela.windowScene?.windows
                .first { $0 !== janela && !$0.isHidden && $0.windowLevel == .normal }?
                .makeKey()
        }
    }
}

#Preview("Trancada") {
    BloqueioView(bloqueio: BloqueioDoApp(
        guarda: BloqueioEmMemoria(ativo: true),
        agora: { 0 },
        temSessao: { true },
        pedidor: { .cancelou }
    ))
}
