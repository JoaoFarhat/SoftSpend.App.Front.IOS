import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// A ordem dos ramos da nota (`EnvioDeComprovante.passo`), sem rede nem banco.
/// O caminho inteiro, com o `SyncActor`, segue coberto em
/// `ChaveInacessivelTests`, `ChaveIndisponivelSyncTests` e `DescartarNotaIlegivelTests`.
@MainActor
struct EnvioDeComprovanteTests {
    let bytes = Data([1, 2, 3])
    let container: ModelContainer
    let contexto: ModelContext
    let dia: DiaSoftex

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        contexto = ModelContext(container)
        dia = DiaSoftex(data: .now, saldo: 100)
        contexto.insert(dia)
    }

    func novoGasto() -> GastosDia {
        let gasto = GastosDia(valor: 10, titulo: "Táxi", categoria: .TRANSPORTE, dia: dia)
        contexto.insert(gasto)
        gasto.comprovanteDataCriptografado = bytes
        return gasto
    }

    @Test func notaQueAbreSobeMesmoComRemocaoPendente() {
        #expect(EnvioDeComprovante.passo(leitura: .success(bytes), paraRemover: false) == .enviar(bytes))
        #expect(EnvioDeComprovante.passo(leitura: .success(bytes), paraRemover: true) == .enviar(bytes))
    }

    /// A remoção não precisa dos bytes nem da chave: vem antes de qualquer
    /// ramo de "não abre" (sobe mesmo com o iPhone trancado).
    @Test func remocaoVemAntesDosRamosDeNaoAbre() {
        #expect(EnvioDeComprovante.passo(leitura: .success(nil), paraRemover: true) == .remover)
        #expect(EnvioDeComprovante.passo(leitura: .failure(ComprovanteCryptoError.keyNotAvailable), paraRemover: true) == .remover)
        #expect(EnvioDeComprovante.passo(leitura: .failure(ComprovanteCryptoError.invalidKeySize), paraRemover: true) == .remover)
    }

    @Test func chaveTrancadaEsperaOuChaveInvalidaFalha() {
        #expect(EnvioDeComprovante.passo(leitura: .failure(ComprovanteCryptoError.keyNotAvailable), paraRemover: false) == .esperarDesbloqueio)
        #expect(EnvioDeComprovante.passo(leitura: .failure(ComprovanteCryptoError.invalidKeySize), paraRemover: false) == .erroDaChave(.invalidKeySize))
    }

    @Test func bytesQueNaoAbremViramNaoAbre() {
        #expect(EnvioDeComprovante.passo(leitura: .success(nil), paraRemover: false) == .naoAbre)
    }

    /// Os passos sem chamada à API: nota trancada não conta tentativa nem põe
    /// mensagem; nota que não abre é falha com o motivo; mudou no meio vai para
    /// a passada seguinte.
    @Test func desfechoSemEnvio() {
        let gasto = novoGasto()
        let foto = FotoGasto(gasto)

        #expect(EnvioDeComprovante.desfechoSemEnvio(.esperarDesbloqueio, atual: gasto, foto: foto) == .aguardandoDesbloqueio)
        #expect(EnvioDeComprovante.desfechoSemEnvio(.naoAbre, atual: gasto, foto: foto) == .falha(PoliticaDeReenvio.erroNotaNaoAbre))

        gasto.titulo = "Táxi do aeroporto"
        #expect(EnvioDeComprovante.desfechoSemEnvio(.esperarDesbloqueio, atual: gasto, foto: foto) == .mudouDuranteEnvio)
    }

    /// Upload aceito: a nota enviada sai do aparelho e o gasto conclui; uma
    /// nota nova anexada no meio fica e segura o gasto.
    @Test func envioLimpaSoANotaQueFoiEnviada() {
        let gasto = novoGasto()
        let foto = FotoGasto(gasto)

        #expect(EnvioDeComprovante.aplicarEnvio(em: gasto, foto: foto, comprovanteUrl: "https://x/1.jpg") == .sucesso)
        #expect(gasto.comprovanteDataCriptografado == nil)
        #expect(gasto.comprovanteUrl == "https://x/1.jpg")

        let outro = novoGasto()
        let fotoOutro = FotoGasto(outro)
        outro.comprovanteDataCriptografado = Data([9, 9])
        #expect(EnvioDeComprovante.aplicarEnvio(em: outro, foto: fotoOutro, comprovanteUrl: "https://x/2.jpg") == .mudouDuranteEnvio)
        #expect(outro.comprovanteDataCriptografado == Data([9, 9]))
    }
}
