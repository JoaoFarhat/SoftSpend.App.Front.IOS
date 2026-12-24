//
//  PoliticaDeReenvio.swift
//  SoftexVamo
//
//  A regra de reenvio do sync, sem rede nem banco: como cada erro é
//  classificado, quanto o item espera e em que estado ele fica. É a mesma
//  fronteira do Android (`PoliticaDeReenvio.kt`), com a mesma tabela de casos
//  (ver `docs/sync-em-partes.md` e `SoftSpendTests/PoliticaDeReenvioTests.swift`).
//
//  O motor (`SyncActor`) só decide QUAL desfecho vale em cada etapa (um 404 no
//  POST do gasto descarta; no PUT vira falha com `erroGastoNaoEncontrado`; no
//  DELETE conta como feito) e chama `aplicar`.
//

import Foundation

/// Que tipo de erro voltou de uma chamada à API.
nonisolated enum ClasseDoErro: Equatable, Sendable {
    /// `429` do limite por minuto (slowapi): esperar 60 s resolve.
    case limitePorMinuto
    /// `APIError.chaveIndisponivel`: o token não pôde ser lido (iPhone
    /// trancado) e o pedido nem saiu.
    case tokenTrancado
    /// `403 subscription_required` (§3.4 de `docs/assinatura.md`).
    case assinaturaNecessaria
    /// Qualquer outro `403` vindo da API (com `request_id`): na viagem compartilhada, "Só quem criou a
    /// viagem pode fazer isso" — o convidado tentou o que só o dono pode.
    /// Insistir não muda a resposta: a alteração local é desfeita, sem
    /// contar tentativa e sem virar falha (`Desfecho.desfeito`).
    case semPermissao
    /// `404` **vindo da API** (com `request_id`): o item ou o pai sumiu lá.
    case naoEncontrado
    /// Todo o resto — rede, 5xx, `429 daily_ai_limit`, 404 sem `request_id`
    /// (rota inexistente: deploy quebrado, não prova que o item sumiu).
    case falha(String)

    /// Todo pedido seguinte daria o mesmo erro: o `sync` inteiro para (as
    /// etapas não chamam mais a API e as passadas restantes não rodam).
    var paraOSync: Bool {
        switch self {
        case .limitePorMinuto, .tokenTrancado: return true
        case .assinaturaNecessaria, .semPermissao, .naoEncontrado, .falha: return false
        }
    }
}

/// Em que estado o item fica depois de uma tentativa.
nonisolated enum Desfecho: Equatable, Sendable {
    /// Enviado e igual ao que o servidor recebeu.
    case sucesso
    /// Enviado, mas o usuário mexeu no meio: sobe de novo na passada seguinte.
    case mudouDuranteEnvio
    /// Falha comum: conta tentativa e espera crescente (60 s … 1 h).
    case falha(String)
    /// 429 por minuto ou token trancado: espera 60 s sem contar tentativa.
    case aguardandoLimite
    /// Nota trancada (chave das notas indisponível): espera 60 s sem contar
    /// tentativa e sem mensagem — "nota não abre" levaria a tela a oferecer
    /// "Descartar nota" numa nota que pode estar boa.
    case aguardandoDesbloqueio
    /// Viagem nova recusada por falta de assinatura: espera a compra, sem
    /// contar tentativa e sem prazo (o `sync(forcar: true)` da compra a sobe).
    case aguardandoAssinatura
    /// Viagem compartilhada: o convidado tentou o que só o dono pode (`403`,
    /// ou o app barrou antes de enviar). A alteração foi desfeita e o item
    /// volta a valer o que o servidor tem: `.synced`, sem mensagem e sem
    /// prazo, `tentativas` como estava (não conta tentativa nem vira falha).
    case desfeito
    /// P4: gasto recusado pelo conteúdo pela 3ª vez. Conta a tentativa, fica
    /// `.failed` sem prazo e com `erroParouDeEnviar`; o motor não o tenta
    /// mais (nem com `forcar`) até "Tentar de novo", editar ou apagar.
    case parouDeEnviar

    /// Só a falha comum (e a última dela, a que para o gasto) conta
    /// tentativa. 429, sem assinatura e nota trancada não contam: não são
    /// defeito do item.
    var contaTentativa: Bool {
        switch self {
        case .falha, .parouDeEnviar: return true
        case .sucesso, .mudouDuranteEnvio, .aguardandoLimite, .aguardandoDesbloqueio, .aguardandoAssinatura, .desfeito: return false
        }
    }
}

nonisolated enum PoliticaDeReenvio {
    /// Primeira espera depois de uma falha comum.
    static let esperaBase: TimeInterval = 60
    /// Teto da espera crescente.
    static let esperaMaxima: TimeInterval = 3600
    /// Espera fixa dos casos que não são falha (429, token e nota trancados).
    static let esperaSemFalha: TimeInterval = 60

    /// Versões anteriores marcavam com este `syncError` o dia ou gasto que
    /// recebia 404 (pai ou o próprio item apagado em outro aparelho) e o
    /// guardavam no aparelho. Hoje o item é descartado na hora; o texto só
    /// serve para achar e descartar os que ficaram de antes.
    static let erroApagadoEmOutroAparelho = "O dia ou a viagem foi apagado em outro aparelho"

    /// `syncError` do 404 da API no PUT de um gasto que já tem `backendId`.
    /// Como esse 404 também pode ser do dia de destino, o gasto não é descartado
    /// na hora: a leitura completa da viagem confirma se ele sumiu do servidor.
    static let erroGastoNaoEncontrado = "O gasto não foi encontrado no servidor"

    /// `syncError` da viagem nova recusada com `403 subscription_required`.
    static let erroAssinaturaNecessaria = "Assinatura necessária para enviar esta viagem"

    /// `syncError` da nota guardada que a chave atual não abre.
    static let erroNotaNaoAbre = "Nota não abre com a chave atual"

    /// `syncError` de um erro de transporte, letra por letra igual à do
    /// Android.
    static let mensagemSemConexao = "Sem conexão com o servidor. O app tenta de novo sozinho."

    /// `syncError` de um erro sem frase própria para a tela, letra por
    /// letra igual à do Android.
    static let mensagemGenericaDeEnvio = "Não foi possível enviar. O app tenta de novo sozinho."

    /// `syncError` do gasto que parou de ser enviado (P4 de
    /// `docs/tratamento-erros-rede.md`), letra por letra igual à do Android
    /// (`ERRO_PAROU_DE_ENVIAR`). É também o marcador do estado (sem coluna
    /// nova no banco): `.failed` com este texto = parado.
    static let erroParouDeEnviar = "Não foi possível enviar este gasto"

    /// Na falha de conteúdo que leva `tentativas` a este número (ou mais),
    /// o gasto para. A conta é `tentativas`, como no Android: um gasto que já
    /// tinha falhado antes por outro motivo para no primeiro erro de conteúdo
    /// que o leve a 3.
    static let falhasParaPararGasto = 3

    /// Status de "o servidor recusou o conteúdo": repetir o mesmo pedido dá o
    /// mesmo erro. Nenhum outro (403, 404, 429, 5xx, rede) para o gasto.
    static let statusDeConteudo: Set<Int> = [400, 409, 413, 422]

    /// Quantas falhas seguidas de transporte/`5xx`, em itens diferentes,
    /// caracterizam servidor ou rede fora nesta rodada.
    static let falhasSeguidasParaServidorFora = 3

    /// O alvo de um pedido para a contagem do freio "servidor fora". O lote
    /// de dias é um alvo só: quando o pedido inteiro falha, conta 1, não uma
    /// falha por dia.
    nonisolated enum AlvoDoEnvio: Hashable, Sendable {
        case item(UUID)
        case loteDias(cicloId: Int, ids: [UUID])
    }

    /// Conta as falhas seguidas de transporte/`5xx` de uma rodada.
    ///
    /// A sequência é de itens diferentes: a mesma viagem/dia/gasto falhando de
    /// novo (numa passada forçada, ou no POST de recuperação seguido do DELETE)
    /// não aumenta a conta. Qualquer sucesso zera; erro que não é transporte
    /// nem `5xx` não conta nem zera.
    nonisolated struct ContadorDeServidorFora: Equatable, Sendable {
        private(set) var seguidas = 0
        private var alvosNaSequencia: Set<AlvoDoEnvio> = []

        var servidorFora: Bool {
            seguidas >= PoliticaDeReenvio.falhasSeguidasParaServidorFora
        }

        mutating func registrarSucesso() {
            seguidas = 0
            alvosNaSequencia.removeAll()
        }

        /// Registra uma falha de transporte/`5xx` e devolve `true` quando ela
        /// completa a 3ª seguida. Outros erros não alteram a sequência.
        @discardableResult
        mutating func registrarFalha(_ error: Error, no alvo: AlvoDoEnvio) -> Bool {
            guard PoliticaDeReenvio.ehFalhaDeServidorOuTransporte(error) else { return false }
            guard !alvosNaSequencia.contains(alvo) else { return false }
            alvosNaSequencia.insert(alvo)
            seguidas += 1
            return servidorFora
        }
    }

    // MARK: - Classificar o erro

    static func classificar(_ error: Error) -> ClasseDoErro {
        if case APIError.chaveIndisponivel = error { return .tokenTrancado }
        if let apiError = error as? APIError {
            if apiError.assinaturaNecessaria { return .assinaturaNecessaria }
            if case .serverError(_, let requestId, let statusCode) = apiError {
                if statusCode == 429 && !apiError.limiteDiarioIA { return .limitePorMinuto }
                // Como o 404: só o 403 **da API** (com `request_id`). Um 403 de
                // proxy ou firewall no caminho não prova nada sobre a viagem
                // e segue como falha comum.
                if statusCode == 403 && requestId != "-" { return .semPermissao }
                if statusCode == 404 && requestId != "-" { return .naoEncontrado }
            }
        }
        return .falha(textoDaFalha(error))
    }

    /// O texto do erro que vai no `syncError`, sem o texto cru do sistema
    /// (costuma ser técnico e em inglês): transporte vira a frase de conexão,
    /// `APIError` com frase própria a mantém e todo o resto vira a genérica.
    /// A identificação técnica (tipo, domínio e código) vai só ao log.
    static func textoDaFalha(_ error: Error) -> String {
        if error is URLError { return mensagemSemConexao }
        if let apiError = error as? APIError,
           let frase = apiError.errorDescription,
           !frase.isEmpty {
            return frase
        }
        return mensagemGenericaDeEnvio
    }

    /// Falha que indica servidor ou rede fora: erro de transporte (`URLError`,
    /// inclusive timeout) ou resposta `5xx`. Erros `4xx` — inclusive 404 e 429 —
    /// não contam para o freio da rodada, mas também não zera a sequência.
    static func ehFalhaDeServidorOuTransporte(_ error: Error) -> Bool {
        if error is URLError { return true }
        if case APIError.serverError(_, _, let statusCode) = error {
            return (500...599).contains(statusCode)
        }
        return false
    }

    /// Erro de conteúdo (P4): `APIError.serverError` com 400, 409, 413 ou 422.
    static func ehErroDeConteudo(_ error: Error) -> Bool {
        if case APIError.serverError(_, _, let statusCode) = error {
            return statusDeConteudo.contains(statusCode)
        }
        return false
    }

    /// Desfecho da falha de um **gasto** (POST, PUT ou comprovante). Erro de
    /// conteúdo que leva `tentativasAntes + 1` a 3 ou mais para o gasto; o
    /// resto (e as falhas 1 e 2 de conteúdo) é falha comum com `mensagem`.
    /// Viagem e dia não passam por aqui: seguem sempre a falha comum.
    ///
    /// `mudou`: o usuário mexeu no gasto durante o envio. Uma recusa de
    /// conteúdo foi da versão antiga: o gasto não para nem conta a falha —
    /// é "mudou durante o envio" e a versão nova sobe na passada seguinte,
    /// contando do zero. Os outros erros seguem a falha comum, como sempre.
    static func desfechoDaFalhaDoGasto(erroDeConteudo: Bool, mudou: Bool = false, tentativasAntes: Int, mensagem: String) -> Desfecho {
        guard erroDeConteudo else { return .falha(mensagem) }
        if mudou { return .mudouDuranteEnvio }
        if tentativasAntes + 1 >= falhasParaPararGasto { return .parouDeEnviar }
        return .falha(mensagem)
    }

    /// "Tentar de novo" e editar/apagar um gasto parado: volta para a fila do
    /// zero — `.pending`, sem erro, sem tentativas e sem prazo.
    static func recomecar(_ item: any Syncavel) {
        item.tentativas = 0
        item.proximaTentativaEm = nil
        item.syncStatus = .pending
        item.syncError = nil
    }

    // MARK: - Espera

    /// Espera depois da falha número `tentativas`: 60 s × 2^tentativas ×
    /// (1 + `sorteio`), com o teto de 1 h aplicado depois do acréscimo.
    /// `sorteio` (0 a 0,2) espalha as retentativas de itens que falharam juntos.
    static func espera(tentativas: Int, sorteio: Double = 0) -> TimeInterval {
        min(esperaBase * pow(2.0, Double(tentativas)) * (1 + sorteio), esperaMaxima)
    }

    /// O item já pode ser tentado? `forcar` (puxar para atualizar, rede
    /// voltando, compra da assinatura) ignora qualquer espera. O gasto parado
    /// (P4) nunca é tentado, nem com `forcar`: o "sem prazo" dele não quer
    /// dizer "tentar já" — só sai daí pelo "Tentar de novo", editar ou apagar.
    static func deveTentar(_ item: any Syncavel, agora: Date, forcar: Bool) -> Bool {
        if item.parouDeEnviar { return false }
        if forcar { return true }
        guard let proxima = item.proximaTentativaEm else { return true }
        return proxima <= agora
    }

    // MARK: - Estado do item

    /// Grava o desfecho no item. `agora` é o início do `sync` (as esperas fixas
    /// contam dele); a espera crescente da falha conta do `relogio`, como
    /// sempre contou.
    static func aplicar(_ desfecho: Desfecho, em item: any Syncavel, agora: Date, relogio: Date = Date(), sorteio: @autoclosure () -> Double = 0) {
        switch desfecho {
        case .sucesso, .mudouDuranteEnvio:
            item.tentativas = 0
            item.proximaTentativaEm = nil
            item.syncStatus = desfecho == .sucesso ? .synced : .pending
            item.syncError = nil
        case .falha(let mensagem):
            item.tentativas += 1
            item.proximaTentativaEm = relogio.addingTimeInterval(espera(tentativas: item.tentativas, sorteio: sorteio()))
            item.syncStatus = .failed
            item.syncError = mensagem
        case .aguardandoLimite, .aguardandoDesbloqueio:
            item.proximaTentativaEm = agora.addingTimeInterval(esperaSemFalha)
            item.syncStatus = .pending
            item.syncError = nil
        case .aguardandoAssinatura:
            item.proximaTentativaEm = nil
            item.syncStatus = .pending
            item.syncError = erroAssinaturaNecessaria
        case .desfeito:
            item.proximaTentativaEm = nil
            item.syncStatus = .synced
            item.syncError = nil
        case .parouDeEnviar:
            item.tentativas += 1
            item.proximaTentativaEm = nil
            item.syncStatus = .failed
            item.syncError = erroParouDeEnviar
        }
    }
}

// MARK: - Itens que sobem

nonisolated protocol Syncavel: AnyObject {
    var tentativas: Int { get set }
    var proximaTentativaEm: Date? { get set }
    var syncStatus: SyncStatus { get set }
    var syncError: String? { get set }
}

nonisolated extension Syncavel {
    /// P4: o gasto parou de ser enviado (`.failed` com `erroParouDeEnviar`).
    var parouDeEnviar: Bool {
        syncStatus == .failed && syncError == PoliticaDeReenvio.erroParouDeEnviar
    }

    /// T7: um item **sem `backendId`** pode já existir no servidor — o POST foi
    /// processado e a resposta se perdeu (timeout, app fechado). Sinal disso: já
    /// houve tentativa (`tentativas > 0`), falha ou erro registrado. Item que
    /// nunca foi enviado (`tentativas == 0` e sem `syncError`) não pode estar lá.
    ///
    /// A falha final por 404 do T4 (de versões anteriores, ainda não
    /// descartada) não conta: o pai não existe no servidor, e o item (se chegou
    /// a ser criado) foi apagado junto, em cascata.
    ///
    /// A viagem recusada por falta de assinatura (§3.3 de `docs/assinatura.md`)
    /// também não: o 403 só vem quando o `client_id` não existe no servidor,
    /// mesmo que uma tentativa anterior tenha contado em `tentativas`.
    var podeTerSidoCriadoNoServidor: Bool {
        if syncError == PoliticaDeReenvio.erroApagadoEmOutroAparelho { return false }
        if syncError == PoliticaDeReenvio.erroAssinaturaNecessaria { return false }
        return tentativas > 0 || syncStatus == .failed || syncError != nil
    }
}

nonisolated extension CicloSoftex: Syncavel {}
nonisolated extension DiaSoftex: Syncavel {}
nonisolated extension GastosDia: Syncavel {}
