import Foundation
@testable import SoftSpend

/// API de listas falsa para testar o `CiclosViewModel` sem rede: devolve as
/// páginas de viagens configuradas na ordem das chamadas, grava o `antes_de`
/// de cada uma e fatia os dias configurados como um servidor paginado.
/// `segurar(_:)` devolve um `Portao` para segurar a resposta de um endpoint e
/// provar a ordem/paralelismo das chamadas, como no `FakeSyncAPI`.
nonisolated final class FakeListasAPI: ListasAPI, @unchecked Sendable {

    nonisolated enum Endpoint: Hashable, Sendable {
        case resumo, dias
    }

    private let lock = NSLock()
    private var _paginas: [[CicloSoftex]]
    private var _dias: [DiaSoftex]
    private var _diasPorCiclo: [Int: [DiaSoftex]]
    private var _antesDeChamados: [Int?] = []
    private var _limitChamados: [Int] = []
    private var _compartilhadasChamados: [Bool] = []
    private var _diasBuscados: [Int] = []
    private var _diasSkipsChamados: [Int] = []
    private var portoes: [Endpoint: Portao] = [:]
    private var errosDias: [Int: any Error] = [:]

    /// `paginas[i]` é o que a i-ésima chamada de `fetchCicloResumo` devolve;
    /// acabadas as páginas, devolve vazio. `dias` vale para qualquer viagem;
    /// `diasPorCiclo` tem prioridade quando o teste precisa de respostas
    /// diferentes por viagem.
    init(paginas: [[CicloSoftex]], dias: [DiaSoftex] = [], diasPorCiclo: [Int: [DiaSoftex]] = [:]) {
        _paginas = paginas
        _dias = dias
        _diasPorCiclo = diasPorCiclo
    }

    /// A próxima (e todas as seguintes) chamada ao endpoint espera o portão abrir.
    @discardableResult
    func segurar(_ endpoint: Endpoint) -> Portao {
        let portao = Portao()
        lock.withLock { portoes[endpoint] = portao }
        return portao
    }

    /// Faz a chamada de número `chamada` a `fetchDias` (1 é a primeira)
    /// falhar depois de passar pelo portão.
    func falharDias(naChamada chamada: Int, com erro: any Error = URLError(.notConnectedToInternet)) {
        lock.withLock { errosDias[chamada] = erro }
    }

    /// `antes_de` de cada chamada de `fetchCicloResumo`, na ordem.
    var antesDeChamados: [Int?] { lock.lock(); defer { lock.unlock() }; return _antesDeChamados }
    var limitChamados: [Int] { lock.lock(); defer { lock.unlock() }; return _limitChamados }
    /// `compartilhadas` de cada chamada de `fetchCicloResumo`, na ordem.
    var compartilhadasChamados: [Bool] { lock.lock(); defer { lock.unlock() }; return _compartilhadasChamados }
    /// `cicloId` de cada chamada de `fetchDias`, na ordem.
    var diasBuscados: [Int] { lock.lock(); defer { lock.unlock() }; return _diasBuscados }
    /// `skip` de cada chamada de `fetchDias`, na mesma ordem de `diasBuscados`.
    var diasSkipsChamados: [Int] { lock.lock(); defer { lock.unlock() }; return _diasSkipsChamados }

    func fetchCicloResumo(antesDe: Int?, skip: Int, limit: Int, compartilhadas: Bool) async throws -> [CicloSoftex] {
        let entrada = lock.withLock { () -> (pagina: [CicloSoftex], portao: Portao?) in
            _antesDeChamados.append(antesDe)
            _limitChamados.append(limit)
            _compartilhadasChamados.append(compartilhadas)
            let pagina = _paginas.isEmpty ? [] : _paginas.removeFirst()
            return (pagina, portoes[.resumo])
        }
        if let portao = entrada.portao { await portao.esperar() }
        return entrada.pagina
    }

    func fetchDias(cicloId: Int, skip: Int, limit: Int) async throws -> [DiaSoftex] {
        let entrada = lock.withLock { () -> (dias: [DiaSoftex], portao: Portao?, erro: (any Error)?) in
            _diasBuscados.append(cicloId)
            _diasSkipsChamados.append(skip)
            let dias = _diasPorCiclo[cicloId] ?? _dias
            let pagina = skip < dias.count ? Array(dias[skip..<min(skip + limit, dias.count)]) : []
            return (pagina, portoes[.dias], errosDias[_diasBuscados.count])
        }
        if let portao = entrada.portao { await portao.esperar() }
        if let erro = entrada.erro { throw erro }
        return entrada.dias
    }
}
