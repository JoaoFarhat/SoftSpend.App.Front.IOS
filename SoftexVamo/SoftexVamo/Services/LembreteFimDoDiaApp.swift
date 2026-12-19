//
//  LembreteFimDoDiaApp.swift
//  SoftSpend
//
//  Agenda de verdade os lembretes de fim do dia calculados por
//  `LembreteFimDoDia.planejar` (só contas). Lado do app: lê a chave do
//  Perfil, a permissão e a central de notificações (`CentralDeLembretes`).
//

import Foundation
import SwiftData
import os

/// Fica no isolamento padrão (`MainActor`), como o `PainelHojeApp`: quem chama
/// (`CiclosViewModel`, `RegistroApplePay`, `MainView`, `AuthService`) já está lá
/// e os modelos são lidos no contexto principal.
enum LembreteFimDoDiaApp {
    /// Todo lembrete de fim do dia começa assim (`LembreteFimDoDia.planejar`).
    /// Só pedidos com este prefixo são removidos: os avisos de diária
    /// (`80-`/`passou-`) nunca saem por aqui.
    static let prefixo = "lembrete-"
    /// Chave "Lembrete de fim do dia" do Perfil. Ausente = ligada.
    static let chaveAtivo = "lembreteFimDoDiaAtivo"
    /// Título com "Bloquear o app" ligado: a notificação aparece na tela
    /// bloqueada e não mostra a cidade (docs/bloqueio-do-app.md).
    static let tituloBloqueado = "Você não lançou nada hoje"

    private static let logger = Logger(subsystem: "br.com.softspend", category: "LembreteFimDoDia")

    static var centralPadrao: CentralDeLembretes { CentralDeLembretesDoSistema.compartilhada }

    static func ativo(em defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: chaveAtivo) as? Bool ?? true
    }

    // MARK: Replanejar

    /// Refaz a lista de lembretes pendentes (regra 5 do plano):
    ///
    /// - sem espaço no iPhone (banco só em memória) não mexe em nada;
    /// - chave desligada, `userId` vazio ou permissão que não seja
    ///   `.permitida`: só remove os `lembrete-` pendentes (nunca pede a
    ///   permissão);
    /// - senão remove os `lembrete-` que não estão em `planejar` e agenda os
    ///   planejados (mesmo `id` substitui, então repetir não duplica).
    ///
    /// `ciclos` vem sempre do banco (`CiclosLocais`), nunca da lista da tela.
    /// O trabalho na central entra numa fila: cada chamada espera a anterior,
    /// para duas chamadas seguidas não se misturarem. Devolve a tarefa (os
    /// testes a aguardam) ou `nil` quando não fez nada.
    @discardableResult
    static func replanejar(ciclos: [CicloSoftex], userId: String, agora: Date = .now,
                           central: CentralDeLembretes? = nil,
                           defaults: UserDefaults = .standard,
                           semEspaco: Bool = BancoLocal.semEspacoNoDisco,
                           bloqueado: Bool? = nil,
                           calendario: Calendar = .current) -> Task<Void, Never>? {
        guard !semEspaco else { return nil }
        let central = central ?? centralPadrao
        var planejados: [PedidoDeLembrete] = []
        if ativo(em: defaults), !userId.isEmpty {
            let semCidade = bloqueado ?? PainelHoje.bloqueioAtivo(em: PainelHojeApp.userDefaults)
            planejados = LembreteFimDoDia.planejar(ciclos: ciclos, userId: userId, agora: agora,
                                                   calendario: calendario)
                .map { lembrete in
                    PedidoDeLembrete(id: lembrete.id, quando: lembrete.quando,
                                     titulo: semCidade ? tituloBloqueado : lembrete.titulo,
                                     corpo: lembrete.corpo)
                }
        }
        return enfileirar { await aplicar(planejados, em: central) }
    }

    /// Mesmo `replanejar`, lendo as viagens vivas do usuário no banco. Se a
    /// leitura falhar, não mexe em nada: uma lista vazia por erro apagaria
    /// os lembretes certos. O log leva só o tipo do erro.
    @discardableResult
    static func replanejar(contexto: ModelContext, userId: String, agora: Date = .now,
                           central: CentralDeLembretes? = nil,
                           defaults: UserDefaults = .standard,
                           semEspaco: Bool = BancoLocal.semEspacoNoDisco,
                           bloqueado: Bool? = nil,
                           calendario: Calendar = .current,
                           buscarCiclos: @MainActor (String, ModelContext) throws -> [CicloSoftex] = {
                               try CiclosLocais.vivosOuErro(userId: $0, em: $1)
                           }) -> Task<Void, Never>? {
        guard !semEspaco else { return nil }
        let ciclos: [CicloSoftex]
        do {
            ciclos = try buscarCiclos(userId, contexto)
        } catch {
            logger.error("Lembretes mantidos; falha ao ler as viagens (\(String(describing: type(of: error)), privacy: .public))")
            return nil
        }
        return replanejar(ciclos: ciclos, userId: userId, agora: agora, central: central,
                          defaults: defaults, semEspaco: semEspaco, bloqueado: bloqueado,
                          calendario: calendario)
    }

    /// Remove todos os `lembrete-` pendentes, sem olhar chave nem espaço:
    /// sair da conta, trocar de conta ou excluir a conta (regra 6) não pode
    /// deixar o nome da cidade de quem saiu agendado no aparelho.
    @discardableResult
    static func removerTodos(central: CentralDeLembretes? = nil) -> Task<Void, Never> {
        let central = central ?? centralPadrao
        return enfileirar { await aplicar([], em: central) }
    }

    // MARK: Permissão (regra 7)

    /// Ligar a chave no Perfil: pede a permissão só se ainda não foi
    /// perguntada. Devolve `true` quando abriu o pedido do sistema.
    @discardableResult
    static func pedirPermissaoAoLigar(central: CentralDeLembretes? = nil) async -> Bool {
        let central = central ?? centralPadrao
        guard await central.permissao() == .naoPerguntada else { return false }
        _ = await central.pedirPermissao()
        return true
    }

    /// Depois de salvar um gasto numa viagem em andamento: pede a permissão
    /// se a chave está ligada e ela ainda não foi perguntada. Fora da viagem
    /// (futura ou encerrada) não pede. Devolve `true` quando abriu o pedido.
    @discardableResult
    static func pedirPermissaoDepoisDoGasto(ciclo: CicloSoftex, hoje: Date = .now,
                                            central: CentralDeLembretes? = nil,
                                            defaults: UserDefaults = .standard,
                                            calendario: Calendar = .current) async -> Bool {
        guard ativo(em: defaults) else { return false }
        guard case .durante = ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: calendario).estado else {
            return false
        }
        let central = central ?? centralPadrao
        guard await central.permissao() == .naoPerguntada else { return false }
        _ = await central.pedirPermissao()
        return true
    }

    // MARK: Central

    /// Última tarefa da fila; a próxima espera por ela.
    private static var ultimaTarefa: Task<Void, Never>?

    private static func enfileirar(_ trabalho: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let anterior = ultimaTarefa
        let tarefa = Task { @MainActor in
            await anterior?.value
            await trabalho()
        }
        ultimaTarefa = tarefa
        return tarefa
    }

    /// Deixa na central exatamente `planejados` entre os `lembrete-`. Lista
    /// vazia só remove e nem consulta a permissão.
    private static func aplicar(_ planejados: [PedidoDeLembrete], em central: CentralDeLembretes) async {
        var agendar = planejados
        if !agendar.isEmpty, await central.permissao() != .permitida {
            agendar = []
        }
        let manter = Set(agendar.map(\.id))
        let sobrando = await central.idsPendentes().filter { $0.hasPrefix(prefixo) && !manter.contains($0) }
        await central.remover(ids: sobrando)
        for pedido in agendar {
            do {
                try await central.adicionar(pedido)
            } catch {
                logger.error("Falha ao agendar lembrete de fim do dia: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
