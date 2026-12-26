//
//  RegistrarGastoIntent.swift
//  SoftexVamo
//
//  Ação "Registrar gasto" do atalho do Apple Pay (§1.3 de
//  docs/cartao-sem-open-finance.md).
//

import AppIntents
import Foundation
import os
import SwiftData

/// Grava o gasto da compra do Apple Pay **sem abrir o app e sem perguntar
/// nada**. A automação do app Atalhos (gatilho "Transação"/"Carteira") entrega
/// valor, estabelecimento e cartão como texto.
///
/// Roda no `mainContext` do `BancoLocal.container` — o mesmo container do app —
/// e só grava no SwiftData (gravação local não exige token, que é ilegível com
/// o iPhone trancado). Se o `SyncManager` já estiver configurado (app aberto),
/// pede `sync(forcar: true)`; com o app fechado, quem sobe o gasto é o
/// `onAppear` do `MainView`, como qualquer gasto pendente.
nonisolated struct RegistrarGastoIntent: AppIntent {
    static let title: LocalizedStringResource = "Registrar gasto"
    static let description = IntentDescription(
        "Grava a compra do Apple Pay no dia de hoje da viagem aberta."
    )
    static let openAppWhenRun = false

    /// Texto da variável "Valor" da automação ("R$ 12,34", "12,34"...).
    @Parameter(title: "Valor")
    var valor: String

    /// Vira o título do gasto.
    @Parameter(title: "Estabelecimento")
    var estabelecimento: String

    /// Aparece no diálogo de resposta, na fila "sem viagem" e alimenta a
    /// lista de cartões do Perfil (§1.10); **não** é gravado no gasto (§1.8).
    @Parameter(title: "Cartão")
    var cartao: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Registrar gasto de \(\.$valor) em \(\.$estabelecimento) com \(\.$cartao)")
    }

    init() {}

    init(valor: String, estabelecimento: String, cartao: String? = nil) {
        self.valor = valor
        self.estabelecimento = estabelecimento
        self.cartao = cartao
    }

    private static let logger = Logger(subsystem: "br.com.softspend", category: "RegistrarGastoIntent")

    /// Com o banco aberto só em memória (`BancoLocal.motivoSoEmMemoria`:
    /// iPhone sem espaço ou erro passageiro, como o arquivo protegido antes
    /// do primeiro desbloqueio): o gasto gravado agora sumiria ao fechar o
    /// app e a resposta "registrado" faria a pessoa achar que entrou. Neste
    /// caso a ação responde a verdade e não grava nada — nem na fila
    /// `ComprasAguardandoViagem`. Decisão pura para teste
    /// (`SoftSpendTests/FaltaDeEspacoBancoTests.swift` e
    /// `ErroPassageiroBancoTests.swift`): `nil` segue o fluxo normal.
    static func respostaSoEmMemoria(_ motivo: BancoLocal.MotivoSoEmMemoria?) -> String? {
        motivo?.respostaDoAtalho
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let resposta = Self.respostaSoEmMemoria(BancoLocal.motivoSoEmMemoria) {
            return .result(dialog: IntentDialog(stringLiteral: resposta))
        }
        let resultado: ResultadoRegistro
        do {
            resultado = try RegistroApplePay.registrar(
                valor: valor,
                estabelecimento: estabelecimento,
                cartao: cartao,
                userId: UsuarioSalvo.id(),
                em: BancoLocal.container.mainContext,
                calendario: DiaDoCalendario.calendarioDoAparelho()
            )
        } catch {
            Self.logger.error("Falha ao gravar gasto do Apple Pay: \(error.localizedDescription, privacy: .public)")
            return .result(dialog: "Não consegui gravar a compra. Lance no app.")
        }

        if case .gravado = resultado {
            // Se o SyncManager já está configurado (app aberto) sobe agora; sem
            // conexão ou sem configurar, o pedido é ignorado sem erro.
            Task { await SyncManager.shared.sync(forcar: true) }
        }
        let bloqueado = PainelHoje.bloqueioAtivo(em: PainelHojeApp.userDefaults)
        return .result(dialog: IntentDialog(stringLiteral:
            Self.resposta(para: resultado, cartao: cartao, bloqueado: bloqueado)))
    }

    /// O texto que o Atalhos mostra (inclusive como notificação na tela
    /// bloqueada do iPhone). Com "Bloquear o app" ligado
    /// (docs/bloqueio-do-app.md) a compra é gravada do mesmo jeito — a
    /// automação do Apple Pay roda sem abrir o app e não pode pedir o Face
    /// ID —, mas a resposta não mostra valor, estabelecimento, viagem, dia
    /// nem cartão.
    static func resposta(para resultado: ResultadoRegistro, cartao: String?, bloqueado: Bool) -> String {
        let sufixoCartao = (cartao?.isEmpty == false) ? " (\(cartao!))" : ""
        switch resultado {
        case .gravado(let titulo, let valor, let viagem, let dia):
            if bloqueado { return "Compra registrada no SoftSpend." }
            // `dia` é a data de calendário do dia da viagem: o número não
            // depende do fuso do aparelho.
            let numero = dia.dia
            return "Gasto de \(formatarBRL(valor)) em \(titulo) registrado em \(viagem), dia \(numero)." + sufixoCartao

        case .guardadoSemViagem(let titulo, let valor):
            if bloqueado { return "Compra guardada: abra o SoftSpend para lançar numa viagem." }
            return "Gasto de \(formatarBRL(valor)) em \(titulo) guardado: abra o SoftSpend para lançar numa viagem." + sufixoCartao

        case .ignoradoCartaoDesligado(let cartao):
            if bloqueado { return "Compra ignorada (cartão desligado no SoftSpend)." }
            return "Compra do cartão “\(cartao)” ignorada (desligado no SoftSpend)."

        case .duplicado:
            return "Essa compra já estava registrada."

        case .recusado(.semUsuario):
            return "Abra o SoftSpend e entre na sua conta."

        case .recusado(.moedaEstrangeira):
            return "Compra em outra moeda: lance no app."

        case .recusado(.valorInvalido):
            return "Não entendi o valor da compra. Lance no app."
        }
    }
}
