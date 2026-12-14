import Testing
@testable import SoftSpend

/// Quando o `SyncManager` dispara o sync por mudança de rede
/// (`EstadoRede.deveSincronizar`).
struct EstadoRedeTests {
    let semRede = EstadoRede(conectado: false, interface: nil)
    let wifi = EstadoRede(conectado: true, interface: .wifi)
    let celular = EstadoRede(conectado: true, interface: .celular)

    @Test func internetVoltouSincroniza() {
        #expect(EstadoRede.deveSincronizar(de: semRede, para: wifi))
        #expect(EstadoRede.deveSincronizar(de: semRede, para: celular))
    }

    /// O caso que ficava parado: criado no 4G, só subia ao reabrir o app.
    @Test func trocarDe4GParaWifiSincroniza() {
        #expect(EstadoRede.deveSincronizar(de: celular, para: wifi))
        #expect(EstadoRede.deveSincronizar(de: wifi, para: celular))
    }

    @Test func mesmaRedeNaoSincronizaDeNovo() {
        #expect(!EstadoRede.deveSincronizar(de: wifi, para: wifi))
        #expect(!EstadoRede.deveSincronizar(de: celular, para: celular))
    }

    @Test func perderAInternetNaoSincroniza() {
        #expect(!EstadoRede.deveSincronizar(de: wifi, para: semRede))
        #expect(!EstadoRede.deveSincronizar(de: semRede, para: semRede))
    }

    /// O estado inicial (antes do primeiro path) é "conectado, interface
    /// desconhecida": o primeiro path real dispara um sync, como na partida.
    @Test func primeiroCaminhoRealSincroniza() {
        let inicial = EstadoRede(conectado: true, interface: nil)
        #expect(EstadoRede.deveSincronizar(de: inicial, para: wifi))
    }
}
