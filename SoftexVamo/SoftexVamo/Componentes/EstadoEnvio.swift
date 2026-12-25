import SwiftUI

/// Estado de envio de um gasto ao servidor, derivado de `syncStatus` e
/// `syncError`. `de(_:)` é só leitura: nunca muta o `@Model`, então pode ser
/// chamado no `body` da view (armadilha 2 do `AGENTS.md`).
nonisolated enum EstadoEnvio: Equatable, Sendable {
    /// Chegou no servidor.
    case enviado
    /// Na fila: nunca enviado, enviando agora ou com mudança local nova.
    case aguardando
    /// A última tentativa falhou (o texto é o `syncError`); a fila ainda tenta de novo.
    case falhou(String)
    /// Falha final por 404 (T4) gravada por versões anteriores: o dia/a viagem
    /// (ou o próprio gasto) foi apagado em outro aparelho. Hoje esse gasto é
    /// descartado no começo do próximo `sync`; o caso só cobre o intervalo até lá.
    case apagadoEmOutroAparelho
    /// A viagem foi recusada pelo servidor por falta de assinatura (§3.4 de
    /// `docs/assinatura.md`): o gasto espera na fila, não é falha. Sobe depois
    /// da compra. Conta como pendente no aviso da `MainView`.
    case aguardandoAssinatura
    /// P4: o servidor recusou o conteúdo 3 vezes e o app parou de enviar. A
    /// tela de detalhe oferece "Tentar de novo" e "Apagar".
    case parouDeEnviar

    static func de(_ gasto: GastosDia) -> EstadoEnvio {
        // O texto fixo do `syncError` é o identificador da falha final por 404.
        if gasto.syncError == PoliticaDeReenvio.erroApagadoEmOutroAparelho {
            return .apagadoEmOutroAparelho
        }
        // `.failed` com o marcador fixo: parou de enviar (sem coluna nova).
        if gasto.parouDeEnviar {
            return .parouDeEnviar
        }
        // Gasto ainda não enviado de uma viagem bloqueada pela assinatura: o
        // marcador fica no ciclo (o gasto nem chega a ser enviado).
        if gasto.syncStatus != .synced,
           gasto.dia?.ciclo?.syncError == PoliticaDeReenvio.erroAssinaturaNecessaria {
            return .aguardandoAssinatura
        }
        switch gasto.syncStatus {
        case .synced: return .enviado
        case .failed: return .falhou(gasto.syncError ?? "Não foi possível enviar")
        case .pending, .syncing: return .aguardando
        }
    }
}

nonisolated extension EstadoEnvio {
    /// SF Symbol do indicador nas listas; `nil` quando enviado (nada a mostrar).
    var simbolo: String? {
        switch self {
        case .enviado: nil
        case .aguardando: "icloud.slash"
        case .aguardandoAssinatura: "lock"
        case .falhou, .apagadoEmOutroAparelho, .parouDeEnviar: "exclamationmark.triangle"
        }
    }

    /// Frase do VoiceOver; `nil` quando enviado (nada a dizer).
    var rotuloAcessivel: String? {
        switch self {
        case .enviado: nil
        case .aguardando: "Aguardando envio"
        case .aguardandoAssinatura: "Assinatura necessária"
        case .falhou: "Falha ao enviar"
        case .apagadoEmOutroAparelho: PoliticaDeReenvio.erroApagadoEmOutroAparelho
        case .parouDeEnviar: PoliticaDeReenvio.erroParouDeEnviar
        }
    }

    /// Texto do estado na linha "Envio" do detalhe do gasto.
    var rotulo: String {
        switch self {
        case .enviado: "Enviado"
        case .aguardando: "Aguardando envio"
        case .aguardandoAssinatura: "Assinatura necessária"
        case .falhou: "Falha ao enviar"
        case .apagadoEmOutroAparelho: "Apagado em outro aparelho"
        case .parouDeEnviar: PoliticaDeReenvio.erroParouDeEnviar
        }
    }

    /// Detalhe da falha (o `syncError`) mostrado embaixo do `rotulo` no detalhe.
    /// O gasto parado não tem detalhe: o rótulo já é a frase inteira.
    var detalhe: String? {
        switch self {
        case .falhou(let erro): erro
        case .apagadoEmOutroAparelho: PoliticaDeReenvio.erroApagadoEmOutroAparelho
        case .aguardandoAssinatura: PoliticaDeReenvio.erroAssinaturaNecessaria
        case .enviado, .aguardando, .parouDeEnviar: nil
        }
    }

    /// Falha que pinta o estado de alerta (triângulo).
    var ehFalha: Bool {
        switch self {
        case .falhou, .apagadoEmOutroAparelho, .parouDeEnviar: true
        case .enviado, .aguardando, .aguardandoAssinatura: false
        }
    }
}

/// Os dois botões do gasto parado (P4), na ordem da tela. Título e rótulo do
/// VoiceOver são as frases fixas da spec — nenhuma outra.
nonisolated enum AcaoGastoParado: CaseIterable, Sendable {
    case tentarDeNovo
    case apagar

    var titulo: String {
        switch self {
        case .tentarDeNovo: "Tentar de novo"
        case .apagar: "Apagar"
        }
    }

    var rotuloAcessivel: String { titulo }
}

/// "Tentar de novo" e "Apagar" do gasto parado, na tela de detalhe. Lado a
/// lado no tamanho comum; com letra grande (tamanhos de acessibilidade) um
/// embaixo do outro, com o texto quebrando em linhas em vez de cortar.
/// `aoTocar` recebe a ação; o "Apagar" da tela abre a confirmação de sempre.
struct BotoesGastoParado: View {
    let aoTocar: (AcaoGastoParado) -> Void
    var desabilitado = false

    @Environment(\.dynamicTypeSize) private var tamanhoDaLetra

    /// Com letra de acessibilidade os botões vão um embaixo do outro.
    nonisolated static func empilhar(_ tamanho: DynamicTypeSize) -> Bool {
        tamanho.isAccessibilitySize
    }

    var body: some View {
        let layout = Self.empilhar(tamanhoDaLetra)
            ? AnyLayout(VStackLayout(spacing: Espaco.p))
            : AnyLayout(HStackLayout(spacing: Espaco.p))
        layout {
            ForEach(AcaoGastoParado.allCases, id: \.self) { acao in
                Button(role: acao == .apagar ? .destructive : nil) {
                    aoTocar(acao)
                } label: {
                    Text(acao.titulo)
                        .font(.body.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(acao == .apagar ? Tema.estouro : Tema.marcaTexto)
                .accessibilityLabel(acao.rotuloAcessivel)
            }
        }
        .disabled(desabilitado)
    }
}

/// "1 alteração aguardando envio" / "N alterações aguardando envio" (aviso da `MainView`).
nonisolated func textoAlteracoesAguardando(_ quantidade: Int) -> String {
    quantidade == 1 ? "1 alteração aguardando envio" : "\(quantidade) alterações aguardando envio"
}

/// Ícone pequeno que marca o gasto ainda não enviado: `icloud.slash`
/// aguardando, cadeado sem assinatura, triângulo nas falhas. Nada quando enviado.
struct IconeEstadoEnvio: View {
    let estado: EstadoEnvio

    var body: some View {
        if let simbolo = estado.simbolo {
            Image(systemName: simbolo)
                .font(.caption)
                .foregroundStyle(cor)
                .accessibilityLabel(estado.rotuloAcessivel ?? "")
        }
    }

    private var cor: Color {
        estado.ehFalha ? Tema.alertaTexto : Tema.textoFraco
    }
}
