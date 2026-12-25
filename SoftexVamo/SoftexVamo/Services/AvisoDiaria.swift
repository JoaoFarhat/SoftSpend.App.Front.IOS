import Foundation
import UserNotifications
import os

/// "Segunda", "Terça", ..., sempre em português. Data de calendário: não
/// depende de fuso.
nonisolated func diaDaSemana(_ dia: DiaCivil) -> String {
    let nomes = ["Domingo", "Segunda", "Terça", "Quarta", "Quinta", "Sexta", "Sábado"]
    let indice = dia.diaDaSemana - 1
    return nomes.indices.contains(indice) ? nomes[indice] : ""
}

/// Aviso local de diária (tela 13): ao chegar a 80% da diária do dia e ao
/// passar dela. No máximo um de cada por dia **e por viagem** (chaves guardadas
/// em `UserDefaults`): viagens sobrepostas ou contas diferentes no mesmo
/// aparelho não dividem a chave — sem o `cicloId`, o aviso da segunda viagem do
/// dia nunca sairia. O `cicloId` é opcional para os usos sem viagem (demo).
enum AvisoDiaria: Equatable {
    /// `data` é a data de calendário de hoje (`docs/fuso-horario.md`).
    case oitentaPorCento(livre: Decimal, cicloId: UUID? = nil, data: DiaCivil)
    case passou(valor: Decimal, cicloId: UUID? = nil, data: DiaCivil)

    /// Preferência "Avisos de diária" (Ajustes, Tarefa 9). Ausente = ligada.
    static let chaveAtivos = "avisosDiariaAtivos"
    /// Chaves dos avisos já enviados ("80-<id>-yyyy-MM-dd", "passou-<id>-yyyy-MM-dd";
    /// a data fica no fim porque `registrar` ordena por `suffix(10)`).
    static let chaveEnviados = "avisosDiariaEnviados"

    private static let logger = Logger(subsystem: "br.com.softspend", category: "AvisoDiaria")
    /// Chaves cuja permissão/agendamento ainda está sendo resolvido. Como a
    /// gravação definitiva agora acontece só depois do caminho da notificação,
    /// esta memória impede que dois lançamentos colados agendem o mesmo aviso.
    @MainActor private static var chavesEmAgendamento: Set<String> = []

    /// O que fazer depois de ler a permissão de notificação do aparelho.
    nonisolated enum DecisaoAgendamento: Equatable, Sendable {
        /// A permissão já permite mostrar o aviso.
        case agendar
        /// Ainda não foi perguntada e este fluxo pode abrir o pedido do sistema.
        case pedirAntes
        /// Ainda não foi perguntada e este fluxo não pode abrir o pedido do sistema.
        case aindaNaoPerguntado
        /// Negada.
        case naoAgendar
    }

    /// Decisão pura da permissão. `podePedirPermissao == false` é o caminho
    /// das automações (como o Apple Pay): sem tela, uma permissão nunca
    /// perguntada não vira pedido do sistema — e o aviso não é agendado.
    nonisolated static func decidir(status: UNAuthorizationStatus,
                                    podePedirPermissao: Bool) -> DecisaoAgendamento {
        switch status {
        case .notDetermined:
            return podePedirPermissao ? .pedirAntes : .aindaNaoPerguntado
        case .denied:
            return .naoAgendar
        case .authorized, .provisional, .ephemeral:
            return .agendar
        @unknown default:
            // Como antes: qualquer permissão não-negada passa; uma futura
            // limitada continua podendo mostrar o que o sistema permitir.
            return .agendar
        }
    }

    /// A chave só fica gravada quando o aviso teve caminho para sair. Com a
    /// permissão negada ela também fica — a pessoa escolheu não receber; com
    /// a permissão ainda não perguntada num fluxo sem tela, não fica: o próximo
    /// lançamento com tela ainda pode pedir e avisar.
    nonisolated static func deveRegistrar(decisao: DecisaoAgendamento, agendou: Bool) -> Bool {
        switch decisao {
        case .aindaNaoPerguntado: return false
        case .naoAgendar: return true
        case .agendar, .pedirAntes: return agendou
        }
    }

    // MARK: Regra

    /// Avisos que o gasto de hoje pede e que ainda não foram dados hoje nesta
    /// viagem (`cicloId` entra na chave).
    /// Passar da diária também conta como ter chegado a 80% (as duas chaves são gravadas).
    static func avaliar(gastoHoje: Decimal, diaria: Decimal, jaAvisados: Set<String>, cicloId: UUID, hoje: DiaCivil) -> [AvisoDiaria] {
        guard diaria > 0 else { return [] }
        var avisos: [AvisoDiaria] = []
        let oitenta = AvisoDiaria.oitentaPorCento(livre: max(0, diaria - gastoHoje), cicloId: cicloId, data: hoje)
        if gastoHoje * 10 >= diaria * 8, !jaAvisados.contains(oitenta.chave) {
            avisos.append(oitenta)
        }
        let passou = AvisoDiaria.passou(valor: gastoHoje - diaria, cicloId: cicloId, data: hoje)
        if gastoHoje > diaria, !jaAvisados.contains(passou.chave) {
            avisos.append(passou)
        }
        return avisos
    }

    var data: DiaCivil {
        switch self {
        case .oitentaPorCento(_, _, let data), .passou(_, _, let data): return data
        }
    }

    var cicloId: UUID? {
        switch self {
        case .oitentaPorCento(_, let cicloId, _), .passou(_, let cicloId, _): return cicloId
        }
    }

    /// "80-<id>-yyyy-MM-dd" / "passou-<id>-yyyy-MM-dd"; sem `cicloId`,
    /// "80-yyyy-MM-dd" / "passou-yyyy-MM-dd" como antes. A data é o texto
    /// gregoriano da data de calendário, qualquer que seja o calendário ou o
    /// idioma do aparelho (budista, árabe...).
    var chave: String {
        let dia = data.texto
        let id = cicloId.map { "\($0.uuidString)-" } ?? ""
        switch self {
        case .oitentaPorCento: return "80-\(id)\(dia)"
        case .passou: return "passou-\(id)\(dia)"
        }
    }

    /// O identificador é de um aviso de diária. Só estes pendentes saem na
    /// saída da conta; os `lembrete-` seguem com o `LembreteFimDoDiaApp`.
    nonisolated static func ehIdDeAviso(_ id: String) -> Bool {
        id.hasPrefix("80-") || id.hasPrefix("passou-")
    }

    /// Título e texto da notificação, como na tela 13. Com "Bloquear o app"
    /// ligado (`bloqueado`, docs/bloqueio-do-app.md) a notificação não
    /// mostra valor nem cidade — os mesmos textos do Android.
    func conteudo(cidade: String, diaria: Decimal, bloqueado: Bool = false) -> (titulo: String, corpo: String) {
        if bloqueado {
            switch self {
            case .oitentaPorCento:
                return ("Você usou 80% da diária de hoje",
                        "Abra o SoftSpend para ver quanto ainda dá para gastar.")
            case .passou:
                return ("Você passou da diária de hoje",
                        "Abra o SoftSpend para ver os detalhes.")
            }
        }
        switch self {
        case .oitentaPorCento(let livre, _, _):
            return ("Você usou 80% da diária de hoje",
                    "Ainda dá para gastar \(formatarBRL(livre)) em \(cidade).")
        case .passou(let valor, _, let data):
            return ("Passou \(formatarBRL(valor)) da diária",
                    "\(diaDaSemana(data)), \(dataCurta(data)). Os próximos dias continuam com \(formatarBRLCurto(diaria)).")
        }
    }

    // MARK: Preferências

    static func ativos(em defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: chaveAtivos) as? Bool ?? true
    }

    static func avisados(em defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: chaveEnviados) ?? [])
    }

    /// Grava as chaves, guardando só as 120 chaves mais recentes
    /// (ordenadas pela data no fim da chave).
    static func registrar(_ chaves: Set<String>, em defaults: UserDefaults = .standard) {
        guard !chaves.isEmpty else { return }
        let todas = avisados(em: defaults).union(chaves)
        let recentes = todas.sorted { $0.suffix(10) > $1.suffix(10) }.prefix(120)
        defaults.set(Array(recentes), forKey: chaveEnviados)
    }

    /// Tira só as chaves dadas, mantendo as demais como estavam.
    static func esquecer(_ chaves: Set<String>, em defaults: UserDefaults = .standard) {
        guard !chaves.isEmpty else { return }
        let restantes = (defaults.stringArray(forKey: chaveEnviados) ?? [])
            .filter { !chaves.contains($0) }
        defaults.set(restantes, forKey: chaveEnviados)
    }

    // MARK: Disparo

    /// Avisos que o ciclo pede hoje, já passando pelo `ResumoViagem` — em
    /// viagem com grupo o `gastoHoje` é a sua parte, não o valor inteiro.
    /// Devolve também a diária usada no texto do aviso; `nil` fora da viagem.
    static func avaliar(ciclo: CicloSoftex, hoje: Date, calendario: Calendar,
                        jaAvisados: Set<String>) -> (diaria: Decimal, avisos: [AvisoDiaria])? {
        let resumo = ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: calendario)
        guard case .durante = resumo.estado else { return nil }
        return (resumo.diaria, avaliar(gastoHoje: resumo.gastoHoje, diaria: resumo.diaria,
                                       jaAvisados: jaAvisados, cicloId: ciclo.id,
                                       hoje: DiaCivil(instante: hoje, fuso: calendario.timeZone)))
    }

    /// Confere o dia de hoje do ciclo depois de salvar ou editar um gasto de hoje
    /// e agenda os avisos que faltam. Não faz nada com a preferência desligada.
    /// `hoje` é o instante de agora; o `calendario` (fuso de quem chama, sem
    /// padrão) acha a data de hoje.
    /// `podePedirPermissao == false` nunca abre o pedido do sistema (automação
    /// sem tela); se a permissão ainda não foi perguntada, o aviso não sai e as
    /// chaves não são gravadas, para uma próxima verificação com tela perguntar.
    /// Devolve a tarefa que resolve a permissão e mostra o aviso (os testes a
    /// aguardam), ou `nil` quando não há aviso novo.
    @MainActor
    @discardableResult
    static func verificar(ciclo: CicloSoftex, hoje: Date, calendario: Calendar,
                          central: CentralDeAvisos = CentralDeAvisosDoSistema.compartilhada,
                          defaults: UserDefaults = .standard,
                          podePedirPermissao: Bool = true) -> Task<Void, Never>? {
        guard ativos(em: defaults) else { return nil }
        guard let avaliacao = avaliar(ciclo: ciclo, hoje: hoje, calendario: calendario,
                                      jaAvisados: avisados(em: defaults).union(chavesEmAgendamento)) else { return nil }
        let avisos = avaliacao.avisos
        guard !avisos.isEmpty else { return nil }
        let chavesRegistradas = Set(avisos.map(\.chave))
        chavesEmAgendamento.formUnion(chavesRegistradas)

        // Chegou direto acima da diária: o "ainda dá para gastar R$ 0,00" não ajuda,
        // vai só o de passou (a chave dos 80% fica gravada quando o de passou sai).
        let passou = avisos.contains { if case .passou = $0 { true } else { false } }
        let enviar = passou ? avisos.filter { if case .passou = $0 { true } else { false } } : avisos
        let cidade = nomeCidade(ciclo.titulo)
        let diaria = avaliacao.diaria
        return Task {
            defer { chavesEmAgendamento.subtract(chavesRegistradas) }
            for aviso in enviar {
                await agendar(aviso, cidade: cidade, diaria: diaria,
                              podePedirPermissao: podePedirPermissao, central: central,
                              registrarChaves: chavesRegistradas, defaults: defaults)
            }
        }
    }

    /// Mostra a notificação na hora. Pede a permissão na primeira vez, a menos
    /// que `podePedirPermissao` seja `false` (o fluxo veio de uma automação sem
    /// tela): neste caso, `.notDetermined` não pede nem agenda. Devolve a
    /// decisão que valeu para o aviso (`.pedirAntes` vira `.agendar` ou
    /// `.naoAgendar` conforme a resposta da pessoa). `registrarChaves` só vai
    /// para o defaults quando o aviso teve caminho para sair — nunca antes do
    /// agendamento, para uma automação sem tela não queimar o aviso do dia.
    @discardableResult
    static func agendar(_ aviso: AvisoDiaria, cidade: String, diaria: Decimal,
                        podePedirPermissao: Bool = true,
                        central: CentralDeAvisos = CentralDeAvisosDoSistema.compartilhada,
                        registrarChaves chaves: Set<String> = [],
                        defaults: UserDefaults = .standard) async -> DecisaoAgendamento {
        let status = await central.status()
        let decisao = decidir(status: status, podePedirPermissao: podePedirPermissao)
        switch decisao {
        case .aindaNaoPerguntado:
            return decisao
        case .naoAgendar:
            registrar(chaves, em: defaults)
            return decisao
        case .pedirAntes:
            let permitiu: Bool
            do {
                permitiu = try await central.pedirPermissao()
            } catch {
                // Erro do sistema não é recusa da pessoa: a chave fica livre
                // para a próxima verificação tentar perguntar de novo.
                logger.error("Falha ao pedir permissão de aviso de diária: \(error.localizedDescription, privacy: .public)")
                return .naoAgendar
            }
            guard permitiu else {
                registrar(chaves, em: defaults)
                return .naoAgendar
            }
        case .agendar:
            break
        }

        // A chave do bloqueio mora no App Group (`BloqueioSalvo`).
        let grupo = PainelHojeApp.userDefaults
        let (titulo, corpo) = aviso.conteudo(cidade: cidade, diaria: diaria,
                                             bloqueado: PainelHoje.bloqueioAtivo(em: grupo))
        var agendou = false
        do {
            try await central.mostrarAgora(id: aviso.chave, titulo: titulo, corpo: corpo)
            agendou = true
        } catch {
            logger.error("Falha ao agendar aviso de diária: \(error.localizedDescription, privacy: .public)")
        }
        if deveRegistrar(decisao: decisao, agendou: agendou) {
            registrar(chaves, em: defaults)
        }
        return .agendar
    }

    /// Tira da Central o que a conta que saiu deixou visível ou a caminho:
    /// todas as notificações entregues do app e os pendentes de diária. Os
    /// `lembrete-` pendentes não entram aqui — o `LembreteFimDoDiaApp` os
    /// remove pela fila dele. As chaves de avisos já dados no `UserDefaults`
    /// ficam como estão.
    @discardableResult
    static func removerDaCentral() -> Task<Void, Never> {
        let central = UNUserNotificationCenter.current()
        central.removeAllDeliveredNotifications()
        return Task { @MainActor in
            let ids = await central.pendingNotificationRequests()
                .map(\.identifier)
                .filter { ehIdDeAviso($0) }
            if !ids.isEmpty {
                central.removePendingNotificationRequests(withIdentifiers: ids)
            }
            // Um aviso que era pendente na leitura pode ter sido entregue
            // durante o `await`: a segunda limpeza cobre essa janela.
            central.removeAllDeliveredNotifications()
        }
    }
}

/// Mostra os avisos de diária também com o app aberto (é quando o gasto é salvo).
final class AvisosNotificacaoDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let compartilhado = AvisosNotificacaoDelegate()

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
