import Foundation
@testable import SoftSpend

/// Servidor falso para testar o `SyncActor` sem rede.
///
/// - Guarda ciclos, dias e gastos em memória, com ids sequenciais e
///   deduplicação por `client_id` (como o backend).
/// - `segurar(_:)` devolve um `Portao`: a chamada àquele endpoint fica parada
///   até `liberar()`. Dá para esperar a chamada chegar (`aguardarChegada()`),
///   mexer no banco local "durante" a requisição e só então liberar.
/// - `falhar(_:)` faz o endpoint lançar erro (depois do portão, se houver) até
///   `pararDeFalhar(_:)`.
///
/// Os métodos são `nonisolated` e rodam no executor de quem chama (o
/// `SyncActor`). O estado fica atrás de um lock, nunca segurado durante `await`.
nonisolated final class FakeSyncAPI: SyncAPI, @unchecked Sendable {

    nonisolated enum Endpoint: Hashable, Sendable {
        case postCiclo, putCiclo, deleteCiclo, getCiclo
        case postDiasLote, deleteDia
        case postGasto, putGasto, deleteGasto
        case uploadComprovante, deleteComprovante
    }

    nonisolated struct CicloRemoto: Sendable {
        let id: Int
        let clientId: String?
        var titulo: String
        var valorTotal: Decimal
        var diaria: Decimal
        var periodo: String
        var moeda: String = "BRL"
        /// `ciclos.participantes`; `nil` sem grupo.
        var participantes: JSONLivre? = nil
        /// Papel de quem chama (viagem compartilhada): a viagem semeada como
        /// `"convidado"` responde 403 no `PUT`/`DELETE` dela e no `POST` de
        /// dia, como o servidor.
        var papel: String = "dono"
        /// `membros` da resposta; `nil` = "não carregado" (`null`).
        var membros: JSONLivre? = nil
        /// `criado_em` recebido no `POST` (o servidor o guarda e devolve);
        /// `nil` = o pedido veio sem a hora (a resposta também vem sem).
        var criadoEm: Date? = nil
    }

    nonisolated struct DiaRemoto: Sendable {
        let id: Int
        let clientId: String?
        let cicloId: Int
        var data: Date
        /// O `data_local` recebido no pedido (o servidor o guarda como a data
        /// de calendário do dia e o devolve na resposta — `docs/data-do-dia.md`).
        var dataLocal: String?
        var saldo: Decimal
    }

    nonisolated struct GastoRemoto: Sendable {
        let id: Int
        let clientId: String?
        var diaId: Int
        var titulo: String
        var valor: Decimal
        var categoria: Categoria
        var comprovanteUrl: String?
        /// Bytes do último comprovante recebido (nil depois do delete).
        var comprovante: Data? = nil
        var moedaOriginal: String? = nil
        var valorOriginal: Decimal? = nil
        var cotacao: Decimal? = nil
        /// `gastos.divisao`; `nil` no gasto só do dono.
        var divisao: JSONLivre? = nil
        /// `gastos.pago_por` (texto cru); `nil` = "não informado".
        var pagoPor: String? = nil
        /// `lancado_por`: quem fez o `POST` (`contaLogada`).
        var lancadoPor: String? = nil
        /// `criado_em` recebido no `POST` (o `PUT` nunca o muda).
        var criadoEm: Date? = nil
    }

    /// Pedido de gasto recebido (POST ou PUT), na ordem das chamadas.
    nonisolated enum PedidoGasto: Sendable {
        case criar(GastoCreateRequest)
        case editar(gastoId: Int, GastoUpdateRequest)
    }

    /// Pedido de viagem recebido (POST ou PUT), na ordem das chamadas.
    nonisolated enum PedidoCiclo: Sendable {
        case criar(CicloCreateRequest)
        case editar(cicloId: Int, CicloUpdateRequest)
    }

    static let erroSimulado = APIError.serverError(message: "Falha simulada", requestId: "-", statusCode: 500)
    static let naoEncontrado = APIError.serverError(message: "Não encontrado", requestId: "req-teste", statusCode: 404)
    /// 404 de rota inexistente (deploy quebrado, app novo contra servidor
    /// velho): o FastAPI responde só `{"detail": "Not Found"}`, sem
    /// `request_id`, e o `NetworkManager.execute` monta `serverError` com
    /// `requestId "-"` — não pode descartar item nenhum no aparelho.
    static let rotaInexistente = APIError.serverError(message: "Erro no servidor", requestId: "-", statusCode: 404)
    /// O 403 do servidor quando o convidado tenta o que só o dono pode.
    static let soODono = APIError.serverError(
        message: "Só quem criou a viagem pode fazer isso", requestId: "req-403", statusCode: 403)

    /// Id da conta que "faz" os pedidos: vai no `lancado_por` do gasto criado.
    var contaLogada: String? {
        get { lock.withLock { _contaLogada } }
        set { lock.withLock { _contaLogada = newValue } }
    }
    private var _contaLogada: String? = nil

    private let lock = NSLock()
    private var _chamadas: [Endpoint] = []
    private var _lotesDias: [[DiaLoteRequest]] = []
    private var _pedidosGasto: [PedidoGasto] = []
    private var _pedidosCiclo: [PedidoCiclo] = []
    private var _ciclos: [CicloRemoto] = []
    private var _dias: [DiaRemoto] = []
    private var _gastos: [GastoRemoto] = []
    private var proximoId = 1
    private var portoes: [Endpoint: Portao] = [:]
    private var falhas: [Endpoint: any Error] = [:]
    private var roteiros: [Endpoint: [(any Error)?]] = [:]
    private var respostasPerdidas: Set<Endpoint> = []
    private var omitidosDaResposta: Set<String> = []
    private var _comoServidorAntigo = false
    private var _semDivisaoNemGrupo = false
    private var _semPagoPor = false
    private var participantesForcados: CampoDaResposta<JSONLivre>?

    /// Erro devolvido quando a resposta "se perde" (ver `perderResposta`).
    static let respostaPerdida = URLError(.timedOut)

    init() {}

    // MARK: Leitura do estado (para os testes)

    var chamadas: [Endpoint] { lock.withLock { _chamadas } }
    /// O que cada chamada a `postDiasLote` recebeu, na ordem das chamadas
    /// (inclusive as que falham ou ficam seguradas no `Portao`).
    var lotesDias: [[DiaLoteRequest]] { lock.withLock { _lotesDias } }
    /// O que cada `postGasto`/`putGasto` recebeu, na ordem das chamadas
    /// (inclusive as que falham ou ficam seguradas no `Portao`).
    var pedidosGasto: [PedidoGasto] { lock.withLock { _pedidosGasto } }
    /// O que cada `postCiclo`/`putCiclo` recebeu, na ordem das chamadas.
    var pedidosCiclo: [PedidoCiclo] { lock.withLock { _pedidosCiclo } }
    var ciclos: [CicloRemoto] { lock.withLock { _ciclos } }
    var dias: [DiaRemoto] { lock.withLock { _dias } }
    var gastos: [GastoRemoto] { lock.withLock { _gastos } }

    // MARK: Controle

    /// A próxima (e todas as seguintes) chamada a `endpoint` espera o portão abrir.
    @discardableResult
    func segurar(_ endpoint: Endpoint) -> Portao {
        let portao = Portao()
        lock.withLock { portoes[endpoint] = portao }
        return portao
    }

    func falhar(_ endpoint: Endpoint, com erro: any Error = FakeSyncAPI.erroSimulado) {
        lock.withLock { falhas[endpoint] = erro }
    }

    func pararDeFalhar(_ endpoint: Endpoint) {
        lock.withLock { _ = falhas.removeValue(forKey: endpoint) }
    }

    /// Resultado das próximas chamadas a `endpoint`, na ordem: um elemento com
    /// erro lança esse erro; `nil` processa normalmente. Acabada a sequência,
    /// vale a falha contínua de `falhar` (se houver) ou o processamento normal.
    /// Serve para sequências dentro de um único sync, como erro → sucesso → erro.
    func roteirizar(_ endpoint: Endpoint, erros: [(any Error)?]) {
        lock.withLock { roteiros[endpoint] = erros }
    }

    /// A próxima chamada a `endpoint` é **processada** (o item fica no servidor)
    /// e depois lança `respostaPerdida`, como um timeout com a requisição já
    /// atendida. Só vale uma vez. Suportado em `postCiclo`, `postDiasLote` e `postGasto`.
    func perderResposta(_ endpoint: Endpoint) {
        lock.withLock { _ = respostasPerdidas.insert(endpoint) }
    }

    /// Esquece as chamadas registradas, para o teste conferir só o que o sync
    /// sob avaliação fez (e não o que a montagem do cenário enviou).
    func limparChamadas() {
        lock.withLock {
            _chamadas.removeAll()
            _lotesDias.removeAll()
            _pedidosGasto.removeAll()
            _pedidosCiclo.removeAll()
        }
    }

    /// O `postDiasLote` processa o dia com este `client_id` (ele fica no
    /// servidor) mas não o devolve na resposta — uma resposta incompleta.
    func omitirDaResposta(_ clientId: String) {
        lock.withLock { _ = omitidosDaResposta.insert(clientId) }
    }

    /// Responde os dias como um servidor antigo: sem `data_local` e com o
    /// instante de outra meia-noite do mesmo dia (03:00Z, a de São Paulo) no
    /// lugar do 00:00Z enviado (`docs/fuso-horario.md` §3, itens 5 e 6).
    func responderComoServidorAntigo() {
        lock.withLock { _comoServidorAntigo = true }
    }

    /// Age como um servidor que não conhece a divisão (o de hoje, ou um
    /// deploy voltado para trás): ignora a `divisao` e os `participantes`
    /// recebidos e responde **sem** essas chaves (`CampoDaResposta.ausente`).
    func responderSemDivisaoNemGrupo() {
        lock.withLock { _semDivisaoNemGrupo = true }
    }

    /// As respostas de viagem trazem `participantes` neste estado, em vez do
    /// grupo guardado (`nil` volta ao normal). Serve para o servidor devolver
    /// `null` ou outro grupo no `PUT` da viagem.
    func forcarParticipantesNaResposta(_ campo: CampoDaResposta<JSONLivre>?) {
        lock.withLock { participantesForcados = campo }
    }

    /// Age como um servidor que não conhece o `pago_por`: ignora a chave
    /// recebida e responde sem ela (`CampoDaResposta.ausente`).
    func responderSemPagoPor() {
        lock.withLock { _semPagoPor = true }
    }

    /// Troca a marca guardada no servidor, como se outro aparelho a tivesse
    /// posto (texto cru: dá para gravar um valor desconhecido).
    func definirPagoPorNoServidor(gastoId: Int, _ texto: String?) {
        lock.withLock {
            guard let i = _gastos.firstIndex(where: { $0.id == gastoId }) else { return }
            _gastos[i].pagoPor = texto
        }
    }

    /// Põe no servidor uma viagem que não nasceu neste aparelho (por exemplo,
    /// a de outra conta em que esta entrou por convite), com um dia por data
    /// (`"yyyy-MM-dd"`). Devolve os ids do servidor.
    @discardableResult
    func semearViagem(
        titulo: String = "Viagem semeada", valorTotal: Decimal = 300, diaria: Decimal = 100,
        periodo: String = "01/07 - 03/07", papel: String = "dono", membros: JSONLivre? = nil,
        datas: [String] = []
    ) -> (cicloId: Int, diaIds: [Int]) {
        lock.withLock {
            let ciclo = CicloRemoto(
                id: novoId(), clientId: UUID().uuidString, titulo: titulo, valorTotal: valorTotal,
                diaria: diaria, periodo: periodo, papel: papel, membros: membros
            )
            _ciclos.append(ciclo)
            var diaIds: [Int] = []
            for data in datas {
                let dia = DiaRemoto(id: novoId(), clientId: UUID().uuidString, cicloId: ciclo.id,
                                    data: DiaCivil.de(data).meiaNoiteUTC, dataLocal: data, saldo: diaria)
                _dias.append(dia)
                diaIds.append(dia.id)
            }
            return (cicloId: ciclo.id, diaIds: diaIds)
        }
    }

    /// Tira a viagem do servidor para esta conta (saiu ou foi removida):
    /// tudo dela passa a responder 404.
    func removerViagem(_ cicloId: Int) {
        lock.withLock {
            removerDias(Set(_dias.filter { $0.cicloId == cicloId }.map(\.id)))
            _ciclos.removeAll { $0.id == cicloId }
        }
    }

    /// O `pago_por` que a resposta de `g` traz.
    func campoPagoPor(de g: GastoRemoto) -> CampoDaResposta<String> {
        lock.withLock { campoPagoPorSemLock(g) }
    }

    /// Chamar com o lock.
    private func campoPagoPorSemLock(_ g: GastoRemoto) -> CampoDaResposta<String> {
        _semPagoPor ? .ausente : CampoDaResposta(g.pagoPor)
    }

    /// A `divisao` que a resposta de `g` traz (para os testes montarem a
    /// leitura dos dias no mesmo formato).
    func campoDivisao(de g: GastoRemoto) -> CampoDaResposta<JSONLivre> {
        lock.withLock { campoDivisaoSemLock(g) }
    }

    /// Os `participantes` que a resposta de `c` traz.
    func campoParticipantes(de c: CicloRemoto) -> CampoDaResposta<JSONLivre> {
        lock.withLock { campoParticipantesSemLock(c) }
    }

    /// Chamar com o lock.
    private func campoDivisaoSemLock(_ g: GastoRemoto) -> CampoDaResposta<JSONLivre> {
        _semDivisaoNemGrupo ? .ausente : CampoDaResposta(g.divisao)
    }

    /// Chamar com o lock.
    private func campoParticipantesSemLock(_ c: CicloRemoto) -> CampoDaResposta<JSONLivre> {
        if let participantesForcados { return participantesForcados }
        return _semDivisaoNemGrupo ? .ausente : CampoDaResposta(c.participantes)
    }

    // MARK: Infra

    /// Registra a chamada, espera o portão (se houver) e lança a falha (se houver).
    private func entrar(_ endpoint: Endpoint) async throws {
        let entrada = lock.withLock { () -> (portao: Portao?, teveRoteiro: Bool, erroRoteiro: (any Error)?) in
            _chamadas.append(endpoint)
            var teveRoteiro = false
            var erroRoteiro: (any Error)?
            if var roteiro = roteiros[endpoint], !roteiro.isEmpty {
                teveRoteiro = true
                erroRoteiro = roteiro.removeFirst()
                roteiros[endpoint] = roteiro
            }
            return (portoes[endpoint], teveRoteiro, erroRoteiro)
        }
        if let portao = entrada.portao { await portao.esperar() }
        // A falha contínua é lida depois do portão, como sempre foi: um teste
        // pode armar o erro enquanto a chamada está segurada. O roteiro, em
        // compensação, já foi consumido na entrada — inclusive o `nil` que manda
        // esta chamada processar normalmente.
        if entrada.teveRoteiro {
            if let erro = entrada.erroRoteiro { throw erro }
        } else if let erro = lock.withLock({ falhas[endpoint] }) {
            throw erro
        }
    }

    /// Depois de processar: lança se a resposta desta chamada deve se perder.
    private func entregar<T>(_ resposta: T, _ endpoint: Endpoint) throws -> T {
        let perdeu = lock.withLock { respostasPerdidas.remove(endpoint) != nil }
        if perdeu { throw Self.respostaPerdida }
        return resposta
    }

    private func novoId() -> Int {
        defer { proximoId += 1 }
        return proximoId
    }

    private func respostaCiclo(_ c: CicloRemoto) -> CicloSoftex {
        let idsDias = Set(_dias.filter { $0.cicloId == c.id }.map(\.id))
        let gastoTotal = _gastos.filter { idsDias.contains($0.diaId) }.reduce(Decimal(0)) { $0 + $1.valor }
        return CicloSoftex(from: CicloResponse(
            id: c.id, clientId: c.clientId, valor_total: c.valorTotal, gasto_total: gastoTotal,
            periodo: c.periodo, diaria: c.diaria, titulo: c.titulo, dias: nil, moeda: c.moeda,
            participantes: campoParticipantesSemLock(c),
            papel: c.papel,
            membros: CampoDaResposta(c.membros),
            criado_em: c.criadoEm
        ))
    }

    /// Chamar com o lock: o convidado não pode mexer na viagem nem nos dias.
    private func exigirDono(_ cicloId: Int) throws {
        if let ciclo = _ciclos.first(where: { $0.id == cicloId }), ciclo.papel == "convidado" {
            throw Self.soODono
        }
    }

    private func respostaDia(_ d: DiaRemoto) -> DiaSoftex {
        if _comoServidorAntigo {
            return DiaSoftex(from: DiaSoftexResponse(id: d.id, clientId: d.clientId,
                                                     data: d.data.addingTimeInterval(3 * 3600),
                                                     dataLocal: nil, saldo: d.saldo, gastos: nil))
        }
        return DiaSoftex(from: DiaSoftexResponse(id: d.id, clientId: d.clientId, data: d.data, dataLocal: d.dataLocal, saldo: d.saldo, gastos: nil))
    }

    private func respostaGasto(_ g: GastoRemoto) -> GastosDia {
        GastosDia(from: GastosDiaResponse(
            id: g.id, clientId: g.clientId, dia_id: g.diaId, valor: g.valor, titulo: g.titulo,
            categoria: g.categoria, comprovante_url: g.comprovanteUrl, openFinanceStatus: nil, openFinanceMatch: nil,
            moeda_original: g.moedaOriginal, valor_original: g.valorOriginal, cotacao: g.cotacao,
            divisao: campoDivisaoSemLock(g), pago_por: campoPagoPorSemLock(g),
            lancado_por: CampoDaResposta(g.lancadoPor),
            criado_em: g.criadoEm
        ))
    }

    /// Cria o dia se não existir um com o mesmo `client_id` no ciclo. Chamar com o lock.
    private func criarOuAcharDia(_ pedido: DiaLoteRequest, ciclo: CicloRemoto) -> DiaRemoto {
        if let clientId = pedido.clientId,
           let existente = _dias.first(where: { $0.cicloId == ciclo.id && $0.clientId == clientId }) {
            return existente
        }
        let dia = DiaRemoto(id: novoId(), clientId: pedido.clientId, cicloId: ciclo.id, data: pedido.data, dataLocal: pedido.dataLocal, saldo: ciclo.diaria)
        _dias.append(dia)
        return dia
    }

    private func removerDias(_ ids: Set<Int>) {
        _gastos.removeAll { ids.contains($0.diaId) }
        _dias.removeAll { ids.contains($0.id) }
    }

    // MARK: SyncAPI — ciclos

    func postCiclo(request: CicloCreateRequest) async throws -> CicloSoftex {
        lock.withLock { _pedidosCiclo.append(.criar(request)) }
        try await entrar(.postCiclo)
        let resposta: CicloSoftex = lock.withLock {
            if let clientId = request.client_id, let existente = _ciclos.first(where: { $0.clientId == clientId }) {
                return respostaCiclo(existente)
            }
            let ciclo = CicloRemoto(
                id: novoId(), clientId: request.client_id, titulo: request.titulo,
                valorTotal: request.valor_total, diaria: request.diaria, periodo: request.periodo,
                moeda: request.moeda, participantes: _semDivisaoNemGrupo ? nil : request.participantes,
                criadoEm: request.criado_em
            )
            _ciclos.append(ciclo)
            return respostaCiclo(ciclo)
        }
        return try entregar(resposta, .postCiclo)
    }

    func fetchCicloById(cicloId: Int) async throws -> CicloSoftex {
        try await entrar(.getCiclo)
        return try lock.withLock {
            guard let ciclo = _ciclos.first(where: { $0.id == cicloId }) else { throw Self.naoEncontrado }
            return respostaCiclo(ciclo)
        }
    }

    func putCiclo(cicloId: Int, request: CicloUpdateRequest) async throws -> CicloSoftex {
        lock.withLock { _pedidosCiclo.append(.editar(cicloId: cicloId, request)) }
        try await entrar(.putCiclo)
        return try lock.withLock {
            guard let i = _ciclos.firstIndex(where: { $0.id == cicloId }) else { throw Self.naoEncontrado }
            try exigirDono(cicloId)
            _ciclos[i].titulo = request.titulo
            _ciclos[i].valorTotal = request.valor_total
            _ciclos[i].diaria = request.diaria
            _ciclos[i].periodo = request.periodo
            _ciclos[i].moeda = request.moeda
            // Como o servidor: sem a chave, o grupo fica como está.
            if let participantes = request.participantes, !_semDivisaoNemGrupo {
                _ciclos[i].participantes = participantes
            }
            return respostaCiclo(_ciclos[i])
        }
    }

    func deleteCiclo(cicloId: Int) async throws {
        try await entrar(.deleteCiclo)
        try lock.withLock {
            guard _ciclos.contains(where: { $0.id == cicloId }) else { throw Self.naoEncontrado }
            try exigirDono(cicloId)
            removerDias(Set(_dias.filter { $0.cicloId == cicloId }.map(\.id)))
            _ciclos.removeAll { $0.id == cicloId }
        }
    }

    // MARK: SyncAPI — dias

    func postDiasLote(cicloId: Int, dias: [DiaLoteRequest]) async throws -> [DiaSoftex] {
        lock.withLock { _lotesDias.append(dias) }
        try await entrar(.postDiasLote)
        let resposta: [DiaSoftex] = try lock.withLock {
            guard let ciclo = _ciclos.first(where: { $0.id == cicloId }) else { throw Self.naoEncontrado }
            try exigirDono(cicloId)
            return dias.map { respostaDia(criarOuAcharDia($0, ciclo: ciclo)) }
                .filter { !omitidosDaResposta.contains($0.clientId) }
        }
        return try entregar(resposta, .postDiasLote)
    }

    func deleteDia(diaId: Int) async throws {
        try await entrar(.deleteDia)
        try lock.withLock {
            guard let dia = _dias.first(where: { $0.id == diaId }) else { throw Self.naoEncontrado }
            try exigirDono(dia.cicloId)
            removerDias([diaId])
        }
    }

    // MARK: SyncAPI — gastos

    func postGasto(request: GastoCreateRequest) async throws -> GastosDia {
        lock.withLock { _pedidosGasto.append(.criar(request)) }
        try await entrar(.postGasto)
        let resposta: GastosDia = try lock.withLock {
            guard _dias.contains(where: { $0.id == request.dia_id }) else { throw Self.naoEncontrado }
            if let clientId = request.client_id,
               let existente = _gastos.first(where: { $0.diaId == request.dia_id && $0.clientId == clientId }) {
                return respostaGasto(existente)
            }
            let gasto = GastoRemoto(
                id: novoId(), clientId: request.client_id, diaId: request.dia_id,
                titulo: request.titulo, valor: request.valor, categoria: request.categoria, comprovanteUrl: nil,
                moedaOriginal: request.moeda_original, valorOriginal: request.valor_original,
                cotacao: request.cotacao,
                divisao: request.omitirDivisao || _semDivisaoNemGrupo ? nil : request.divisao,
                pagoPor: _semPagoPor ? nil : request.pago_por?.rawValue,
                lancadoPor: _contaLogada,
                criadoEm: request.criado_em
            )
            _gastos.append(gasto)
            return respostaGasto(gasto)
        }
        return try entregar(resposta, .postGasto)
    }

    func putGasto(gastoId: Int, request: GastoUpdateRequest) async throws -> GastosDia {
        lock.withLock { _pedidosGasto.append(.editar(gastoId: gastoId, request)) }
        try await entrar(.putGasto)
        return try lock.withLock {
            guard let i = _gastos.firstIndex(where: { $0.id == gastoId }) else { throw Self.naoEncontrado }
            if let diaId = request.dia_id, !_dias.contains(where: { $0.id == diaId }) { throw Self.naoEncontrado }
            _gastos[i].titulo = request.titulo
            _gastos[i].valor = request.valor
            _gastos[i].categoria = request.categoria
            // Como o servidor com o PUT de três chaves: `null` apaga.
            _gastos[i].moedaOriginal = request.moeda_original
            _gastos[i].valorOriginal = request.valor_original
            _gastos[i].cotacao = request.cotacao
            // Como o servidor: `null` apaga a divisão; sem a chave
            // ("divisão a refazer"), fica a que está, sem validar.
            if !request.omitirDivisao && !_semDivisaoNemGrupo { _gastos[i].divisao = request.divisao }
            // Como o servidor: sem a chave `pago_por`, a marca fica; `null` tira.
            if request.enviarPagoPor && !_semPagoPor { _gastos[i].pagoPor = request.pago_por?.rawValue }
            if let diaId = request.dia_id { _gastos[i].diaId = diaId }
            return respostaGasto(_gastos[i])
        }
    }

    func deleteGasto(gastoId: Int) async throws {
        try await entrar(.deleteGasto)
        try lock.withLock {
            guard _gastos.contains(where: { $0.id == gastoId }) else { throw Self.naoEncontrado }
            _gastos.removeAll { $0.id == gastoId }
        }
    }

    // MARK: SyncAPI — comprovantes

    func uploadComprovante(gastoId: Int, imageData: Data, mime: String) async throws -> GastosDia {
        try await entrar(.uploadComprovante)
        return try lock.withLock {
            guard let i = _gastos.firstIndex(where: { $0.id == gastoId }) else { throw Self.naoEncontrado }
            let extensao = mime == "application/pdf" ? "pdf" : "jpg"
            _gastos[i].comprovanteUrl = "https://fake.softspend/gastos/\(gastoId)/comprovante.\(extensao)"
            _gastos[i].comprovante = imageData
            return respostaGasto(_gastos[i])
        }
    }

    func deleteComprovante(gastoId: Int) async throws -> GastosDia {
        try await entrar(.deleteComprovante)
        return try lock.withLock {
            guard let i = _gastos.firstIndex(where: { $0.id == gastoId }) else { throw Self.naoEncontrado }
            _gastos[i].comprovanteUrl = nil
            _gastos[i].comprovante = nil
            return respostaGasto(_gastos[i])
        }
    }
}

/// Segura uma chamada da API falsa até o teste liberar.
actor Portao {
    private var chegou = false
    private var liberado = false
    private var desistiu = false
    private var esperandoChegada: [CheckedContinuation<Void, Never>] = []
    private var esperandoLiberacao: [CheckedContinuation<Void, Never>] = []

    /// Chamado pela API falsa: avisa que a requisição chegou e espera a liberação.
    func esperar() async {
        chegou = true
        esperandoChegada.forEach { $0.resume() }
        esperandoChegada.removeAll()
        guard !liberado else { return }
        await withCheckedContinuation { esperandoLiberacao.append($0) }
    }

    /// Chamado pelo teste: volta quando a requisição já está "no servidor".
    func aguardarChegada() async {
        guard !chegou, !desistiu else { return }
        await withCheckedContinuation { esperandoChegada.append($0) }
    }

    var jaChegou: Bool { chegou }

    /// Solta quem espera a chegada (agora e depois) mesmo sem ela acontecer.
    func desistirDaChegada() {
        desistiu = true
        esperandoChegada.forEach { $0.resume() }
        esperandoChegada.removeAll()
    }

    /// Espera a chamada chegar, ou o sync terminar sem ela (devolve `false`):
    /// um teste que falha não fica travado esperando uma chamada que não vem.
    func chegouAntes<T: Sendable>(doFimDe tarefa: Task<T, Never>) async -> Bool {
        Task { [weak self] in
            _ = await tarefa.value
            await self?.desistirDaChegada()
        }
        await aguardarChegada()
        return chegou
    }

    /// Deixa passar a chamada parada e as próximas.
    func liberar() {
        liberado = true
        esperandoLiberacao.forEach { $0.resume() }
        esperandoLiberacao.removeAll()
    }
}
