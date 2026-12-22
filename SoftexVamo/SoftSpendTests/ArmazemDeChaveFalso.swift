import Foundation
import Security
@testable import SoftSpend

/// Trava síncrona da busca da chave: a leitura do comprovante roda em uma
/// task destacada, então bloquear esta trava por pouco tempo não congela o
/// teste — e o tempo máximo evita um teste preso se a liberação não chegar.
nonisolated final class TravaDeBuscaDeChave: @unchecked Sendable {
    private let chegou = DispatchSemaphore(value: 0)
    private let liberado = DispatchSemaphore(value: 0)

    func segurar() {
        chegou.signal()
        _ = liberado.wait(timeout: .now() + .seconds(5))
    }

    func aguardarChegada() -> Bool {
        chegou.wait(timeout: .now() + .seconds(10)) == .success
    }

    func liberar() {
        liberado.signal()
    }
}

/// Armazém de chave em memória, no lugar do Keychain.
///
/// `indisponivel` simula o iPhone trancado (`errSecInteractionNotAllowed`):
/// a chave guardada continua lá, só não é entregue. `outraChamadaCriaAntes`
/// simula a corrida: o próximo `adicionar` encontra uma chave criada por outra
/// thread e lança `errSecDuplicateItem`.
nonisolated final class ArmazemDeChaveFalso: ArmazemDeChave, @unchecked Sendable {
    private let lock = NSLock()
    private var _chave: Data?
    private var _indisponivel = false
    private var _chaveDaOutraChamada: Data?
    private var _adicionadas: [Data] = []
    private var _buscas = 0
    private var _travaDaProximaBusca: TravaDeBuscaDeChave?

    init(chave: Data? = nil) {
        _chave = chave
    }

    var chave: Data? { lock.withLock { _chave } }
    var adicionadas: [Data] { lock.withLock { _adicionadas } }
    var buscas: Int { lock.withLock { _buscas } }

    var indisponivel: Bool {
        get { lock.withLock { _indisponivel } }
        set { lock.withLock { _indisponivel = newValue } }
    }

    func outraChamadaCriaAntes(_ chave: Data) {
        lock.withLock { _chaveDaOutraChamada = chave }
    }

    /// A próxima busca fica parada até o teste liberar a trava devolvida.
    func segurarProximaBusca() -> TravaDeBuscaDeChave {
        lock.withLock {
            let trava = TravaDeBuscaDeChave()
            _travaDaProximaBusca = trava
            return trava
        }
    }

    func buscar() -> ResultadoBuscaChave {
        let trava = lock.withLock { () -> TravaDeBuscaDeChave? in
            _buscas += 1
            let trava = _travaDaProximaBusca
            _travaDaProximaBusca = nil
            return trava
        }
        trava?.segurar()
        return lock.withLock {
            if _indisponivel { return .indisponivel(errSecInteractionNotAllowed) }
            guard let _chave else { return .naoExiste }
            return .achou(_chave)
        }
    }

    func adicionar(_ chave: Data) throws {
        try lock.withLock {
            _adicionadas.append(chave)
            if let outra = _chaveDaOutraChamada {
                _chaveDaOutraChamada = nil
                _chave = outra
                throw ErroDoArmazemDeChave(status: errSecDuplicateItem)
            }
            if _chave != nil {
                throw ErroDoArmazemDeChave(status: errSecDuplicateItem)
            }
            _chave = chave
        }
    }

    static func chaveAleatoria() -> Data {
        Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    }
}
