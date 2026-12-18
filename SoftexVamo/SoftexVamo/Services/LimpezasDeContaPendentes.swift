//
//  LimpezasDeContaPendentes.swift
//  SoftexVamo
//
//  Marcador "apagar os dados de <userId> pendente" da exclusão de conta
//  (docs/exclusao-de-conta.md). Gravado ANTES do DELETE /auth/conta e só
//  tirado quando a limpeza local terminou.
//

import Foundation
import os

/// Onde os marcadores ficam guardados: o valor bruto (o que o
/// `UserDefaults` devolve para a chave), sem interpretar. O app usa o
/// `UserDefaults`; os testes usam `ArmazemDeMarcadoresEmMemoria`
/// (`SoftSpendTests`), para nunca tocar nos marcadores de verdade do
/// aparelho.
protocol ArmazemDeMarcadores: AnyObject {
    func ler() -> Any?
    /// `nil` apaga.
    func gravar(_ valor: Any?)
}

/// O armazém do app: a chave `limpezas_de_conta_pendentes` do
/// `UserDefaults`. A gravação chega ao `cfprefsd` na hora, então o
/// marcador sobrevive ao app fechado logo depois — o que importa, porque o
/// DELETE sai em seguida.
final class ArmazemDeMarcadoresDefaults: ArmazemDeMarcadores {
    private let defaults: UserDefaults
    private let chave: String

    init(defaults: UserDefaults = .standard, chave: String = LimpezasDeContaPendentes.chave) {
        self.defaults = defaults
        self.chave = chave
    }

    func ler() -> Any? { defaults.object(forKey: chave) }

    func gravar(_ valor: Any?) {
        if let valor {
            defaults.set(valor, forKey: chave)
        } else {
            defaults.removeObject(forKey: chave)
        }
    }
}

/// Lembra, entre aberturas do app, quais contas excluídas ainda têm dados
/// no aparelho. Sem ele, uma limpeza que falhava (banco ocupado pelo envio,
/// arquivo travado) ou um DELETE aplicado com a resposta perdida deixavam
/// notas e fotos de uma conta que já não existe, sem ninguém para apagar.
///
/// Dois estados por `userId`:
///
/// - `aguardandoServidor`: o DELETE foi (ou vai ser) enviado e ainda não se
///   sabe se o servidor aplicou. Vira `confirmada` quando o DELETE dá certo
///   ou quando o servidor recusa o refresh dessa conta; sai quando o
///   servidor recusa o DELETE com uma resposta clara (4xx), quando a mesma
///   conta entra de novo ou renova a sessão (prova de que ela existe) ou
///   num logout comum.
/// - `confirmada`: a conta não existe mais. `AuthService.retomarLimpezasPendentes`
///   tenta apagar a cada abertura e só tira o marcador quando tudo saiu.
///
/// Entrada ilegível (valor que não é um `Estado` conhecido — de uma versão
/// futura do app, por exemplo): a leitura a ignora e registra no log (só a
/// quantidade, nunca o `userId`), e gravar ou remover OUTRA conta a mantém
/// exatamente como estava. Antes ela sumia na primeira gravação, e com ela
/// a pendência de apagar os dados daquela conta.
final class LimpezasDeContaPendentes {
    nonisolated enum Estado: String, Equatable, Sendable {
        case aguardandoServidor
        case confirmada
    }

    /// O marcador não ficou gravado: o DELETE não pode sair, senão uma
    /// limpeza que falhasse não seria retomada.
    nonisolated struct ErroAoGravar: Error, Equatable {}

    static let chave = "limpezas_de_conta_pendentes"

    /// Onde vai o valor inteiro que não é um dicionário (não dá para ler
    /// conta nenhuma dele): guardado à parte, nunca sobrescrito.
    static let chaveIlegivel = "limpezas_de_conta_pendentes.ilegivel"

    static let shared = LimpezasDeContaPendentes(defaults: .standard)

    private static let logger = Logger(subsystem: "br.com.softspend", category: "LimpezasDeContaPendentes")

    private let armazem: ArmazemDeMarcadores
    /// Só para o valor inteiro ilegível (`chaveIlegivel`).
    private let armazemIlegivel: ArmazemDeMarcadores?
    /// Relógio de parede: o carimbo do `aguardandoServidor` precisa valer
    /// entre aberturas do app, então o relógio monotônico não serve.
    private let agora: () -> Date
    private var jaLogouEntradasIlegiveis = false
    private var jaLogouValorIlegivelInteiro = false

    /// Um refresh recusado só confirma a exclusão enquanto o marcador é
    /// recente. Passado disso, a recusa pode ser de uma conta viva cuja
    /// tentativa de DELETE falhou por rede semanas antes.
    static let validadeDoAguardandoServidor: TimeInterval = 24 * 60 * 60

    init(armazem: ArmazemDeMarcadores, armazemIlegivel: ArmazemDeMarcadores? = nil,
         agora: @escaping () -> Date = { Date() }) {
        self.armazem = armazem
        self.armazemIlegivel = armazemIlegivel
        self.agora = agora
    }

    convenience init(defaults: UserDefaults) {
        self.init(
            armazem: ArmazemDeMarcadoresDefaults(defaults: defaults),
            armazemIlegivel: ArmazemDeMarcadoresDefaults(defaults: defaults, chave: Self.chaveIlegivel)
        )
    }

    func estado(de userId: String) -> Estado? {
        todas()[userId]
    }

    /// Os marcadores legíveis. Entrada ilegível fica de fora, com log.
    func todas() -> [String: Estado] {
        var resultado: [String: Estado] = [:]
        var ilegiveis = 0
        for (userId, valor) in bruto() {
            if let estado = Self.estado(de: valor) {
                resultado[userId] = estado
            } else {
                ilegiveis += 1
            }
        }
        if ilegiveis > 0, !jaLogouEntradasIlegiveis {
            jaLogouEntradasIlegiveis = true
            Self.logger.error("Marcadores de exclusão ilegíveis mantidos como estavam: \(ilegiveis, privacy: .public)")
        }
        return resultado
    }

    /// Contas confirmadas como excluídas, em ordem estável.
    func confirmadas() -> [String] {
        todas().filter { $0.value == .confirmada }.map(\.key).sorted()
    }

    /// Antes do DELETE. Relê o que gravou e **lança** se não ficou: quem chama
    /// não manda o DELETE sem o marcador. Uma conta já `confirmada` continua
    /// confirmada (não volta a esperar o servidor).
    func marcarAguardandoServidor(_ userId: String) throws {
        if estado(de: userId) == .confirmada { return }
        gravar(userId, .aguardandoServidor)
        guard estado(de: userId) == .aguardandoServidor else { throw ErroAoGravar() }
    }

    func marcarConfirmada(_ userId: String) {
        gravar(userId, .confirmada)
    }

    /// O refresh recusado só é prova da exclusão enquanto o marcador é novo.
    /// Marcador antigo (ou dos app que não gravavam a hora) não confirma:
    /// apagar ali poderia levar dados ainda não enviados de uma conta viva.
    func aguardandoServidorDentroDaValidade(_ userId: String) -> Bool {
        guard let valor = bruto()[userId],
              Self.estado(de: valor) == .aguardandoServidor,
              let marcadoEm = Self.marcadoEm(valor) else { return false }
        let idade = agora().timeIntervalSince1970 - marcadoEm
        return idade >= 0 && idade < Self.validadeDoAguardandoServidor
    }

    /// Tira só a entrada de `userId`; as outras, legíveis ou não, ficam como
    /// estavam.
    func remover(_ userId: String) {
        var atual = bruto()
        guard atual.removeValue(forKey: userId) != nil else { return }
        salvar(atual)
    }

    private static func estado(de valor: Any) -> Estado? {
        if let texto = valor as? String { return Estado(rawValue: texto) }
        guard let dicionario = valor as? [String: Any],
              let texto = dicionario["estado"] as? String else { return nil }
        return Estado(rawValue: texto)
    }

    /// Segundos desde 1970 do carimbo do marcador, quando ele existe.
    private static func marcadoEm(_ valor: Any) -> TimeInterval? {
        guard let dicionario = valor as? [String: Any],
              let milissegundos = dicionario["marcadoEmMs"] as? NSNumber else { return nil }
        return milissegundos.doubleValue / 1000
    }

    /// O dicionário como está guardado, com as entradas ilegíveis. Valor
    /// inteiro que não é um dicionário vai para `chaveIlegivel` (uma vez só,
    /// sem sobrescrever o que já estava lá) e conta como vazio.
    private func bruto() -> [String: Any] {
        guard let valor = armazem.ler() else { return [:] }
        if let dicionario = valor as? [String: Any] { return dicionario }
        if !jaLogouValorIlegivelInteiro {
            jaLogouValorIlegivelInteiro = true
            Self.logger.error("Marcadores de exclusão ilegíveis por inteiro; guardados à parte")
        }
        if let armazemIlegivel, armazemIlegivel.ler() == nil {
            armazemIlegivel.gravar(valor)
            armazem.gravar(nil)
        }
        return [:]
    }

    private func gravar(_ userId: String, _ estado: Estado) {
        var atual = bruto()
        if estado == .aguardandoServidor {
            atual[userId] = [
                "estado": estado.rawValue,
                "marcadoEmMs": Int(agora().timeIntervalSince1970 * 1000),
            ] as [String: Any]
        } else {
            atual[userId] = estado.rawValue
        }
        salvar(atual)
    }

    private func salvar(_ marcadores: [String: Any]) {
        // Sem como guardar o valor ilegível à parte, ele não é sobrescrito: a
        // gravação não acontece e o `marcarAguardandoServidor` lança.
        if let valor = armazem.ler(), !(valor is [String: Any]) {
            Self.logger.error("Marcadores de exclusão não gravados: o valor ilegível não pôde ser guardado à parte")
            return
        }
        armazem.gravar(marcadores.isEmpty ? nil : marcadores)
    }
}
