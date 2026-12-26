import Testing
import Foundation
import CoreData
import SwiftData
@testable import SoftSpend

/// Erro passageiro na abertura do banco (`BancoLocal.acaoAposFalhaDeAbertura`
/// → `.emMemoriaPassageiro`): o iPhone reiniciou e uma automação roda o
/// "Registrar gasto" antes do primeiro desbloqueio (arquivo protegido, sem
/// permissão), ou o banco está ocupado. Com o `.sqlite` existindo, nenhum
/// arquivo é movido e o banco abre só em memória; na 3ª abertura assim
/// seguida, quarentena como antes. Sem o arquivo (primeira abertura), segue
/// a quarentena de sempre.
struct ErroPassageiroBancoTests {
    /// Domínio + código de um erro passageiro, para os testes por argumento.
    nonisolated struct Codigo: Sendable, CustomTestStringConvertible {
        let dominio: String
        let codigo: Int
        var erro: NSError { NSError(domain: dominio, code: codigo) }
        var testDescription: String { "\(dominio) \(codigo)" }
    }

    nonisolated static let passageiros: [Codigo] = [
        Codigo(dominio: NSCocoaErrorDomain, codigo: 257),   // NSFileReadNoPermissionError
        Codigo(dominio: NSCocoaErrorDomain, codigo: 513),   // NSFileWriteNoPermissionError
        Codigo(dominio: NSSQLiteErrorDomain, codigo: 5),    // SQLITE_BUSY
        Codigo(dominio: NSSQLiteErrorDomain, codigo: 6),    // SQLITE_LOCKED
        Codigo(dominio: NSSQLiteErrorDomain, codigo: 23),   // SQLITE_AUTH
        Codigo(dominio: NSPOSIXErrorDomain, codigo: 1),     // EPERM
        Codigo(dominio: NSPOSIXErrorDomain, codigo: 13),    // EACCES
        Codigo(dominio: NSPOSIXErrorDomain, codigo: 35),    // EAGAIN
    ]

    // MARK: Decisão pura

    @Test(arguments: passageiros)
    func diretoComArquivoAbreEmMemoria(_ c: Codigo) {
        #expect(BancoLocal.acaoAposFalhaDeAbertura(c.erro, arquivoExiste: true) == .emMemoriaPassageiro)
    }

    @Test(arguments: passageiros)
    func diretoSemArquivoVaiParaQuarentena(_ c: Codigo) {
        #expect(BancoLocal.acaoAposFalhaDeAbertura(c.erro, arquivoExiste: false) == .quarentena)
    }

    /// Como o `ModelContainer` costuma entregar: o erro passageiro dois andares
    /// abaixo, em `NSUnderlyingErrorKey` de erros maiores do Core Data.
    @Test(arguments: passageiros)
    func subjacenteComArquivoAbreEmMemoria(_ c: Codigo) {
        #expect(BancoLocal.acaoAposFalhaDeAbertura(Self.embrulhado(c.erro), arquivoExiste: true)
            == .emMemoriaPassageiro)
    }

    @Test(arguments: passageiros)
    func subjacenteSemArquivoVaiParaQuarentena(_ c: Codigo) {
        #expect(BancoLocal.acaoAposFalhaDeAbertura(Self.embrulhado(c.erro), arquivoExiste: false)
            == .quarentena)
    }

    /// Banco de build antiga que não bate com o plano não é passageiro.
    @Test func schemaIncompativelVaiParaQuarentena() {
        let erro = NSError(domain: NSCocoaErrorDomain, code: 134100)
        #expect(BancoLocal.acaoAposFalhaDeAbertura(erro, arquivoExiste: true) == .quarentena)
    }

    /// Falta de espaço vale antes do passageiro na mesma cadeia.
    @Test func faltaDeEspacoVenceOPassageiro() {
        let cheio = NSError(domain: NSSQLiteErrorDomain, code: 13)
        let ocupado = NSError(domain: NSSQLiteErrorDomain, code: 5,
                              userInfo: [NSUnderlyingErrorKey: cheio])
        #expect(BancoLocal.acaoAposFalhaDeAbertura(ocupado, arquivoExiste: true) == .emMemoriaSemEspaco)
    }

    @Test func textos() {
        let frase = "Não foi possível abrir seus dados agora. Feche e abra o app de novo."
        #expect(BancoLocal.avisoErroPassageiro == frase)
        #expect(BancoLocal.MotivoSoEmMemoria.erroPassageiro.aviso == frase)
        #expect(BancoLocal.MotivoSoEmMemoria.erroPassageiro.recusaDoLancar == frase)
        #expect(RegistrarGastoIntent.respostaSoEmMemoria(.erroPassageiro) == frase)
        #expect(ErroSemEspaco(motivo: .erroPassageiro).localizedDescription == frase)
    }

    // MARK: Abertura com arquivo e contador

    /// Pasta temporária com um `.sqlite`, `-wal` e `-shm` falsos e um
    /// `UserDefaults` só do teste.
    struct Cenario {
        let pasta: URL
        let store: URL
        let defaults: UserDefaults
        let memoria: ModelContainer

        init(comArquivo: Bool = true) throws {
            pasta = FileManager.default.temporaryDirectory
                .appendingPathComponent("banco-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
            store = pasta.appendingPathComponent("softspend_v1.sqlite")
            if comArquivo {
                for sufixo in ["", "-wal", "-shm"] {
                    try Data("dados\(sufixo)".utf8)
                        .write(to: pasta.appendingPathComponent("softspend_v1.sqlite\(sufixo)"))
                }
            }
            defaults = UserDefaults(suiteName: "teste-banco-\(UUID().uuidString)")!
            memoria = try ModelContainer(
                for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
                configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
            )
        }

        var contador: Int { defaults.integer(forKey: BancoLocal.chaveAberturasPassageiras) }

        var arquivosDoBanco: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: pasta.path)) ?? [])
                .filter { $0.hasPrefix("softspend_v1.sqlite") }.sorted()
        }

        var backups: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: pasta.path)) ?? [])
                .filter { $0.hasPrefix(BancoLocal.prefixoBackup) }
        }

        /// Abre com um arquivo que nunca abre enquanto está no lugar (o
        /// SQLite ocupado embrulhado como o Core Data entrega); depois da
        /// quarentena, o banco novo abre.
        func abrirComArquivoQueNaoAbre() -> (container: ModelContainer, motivo: BancoLocal.MotivoSoEmMemoria?) {
            let store = self.store
            let memoria = self.memoria
            return BancoLocal.abrirComFallback(
                storeURL: store, defaults: defaults,
                abrir: {
                    if FileManager.default.fileExists(atPath: store.path) {
                        throw ErroPassageiroBancoTests.embrulhado(NSError(domain: NSSQLiteErrorDomain, code: 5))
                    }
                    return memoria
                },
                abrirEmMemoria: { memoria })
        }

        func abrirBem() -> (container: ModelContainer, motivo: BancoLocal.MotivoSoEmMemoria?) {
            let memoria = self.memoria
            return BancoLocal.abrirComFallback(storeURL: store, defaults: defaults,
                                               abrir: { memoria }, abrirEmMemoria: { memoria })
        }
    }

    static let arquivosOriginais = ["softspend_v1.sqlite", "softspend_v1.sqlite-shm", "softspend_v1.sqlite-wal"]

    /// As duas primeiras aberturas seguidas ficam em memória sem mover nada;
    /// a 3ª põe o banco em quarentena e zera o contador.
    @Test func terceiraAberturaSeguidaFazQuarentena() throws {
        let c = try Cenario()

        let primeira = c.abrirComArquivoQueNaoAbre()
        #expect(primeira.motivo == .erroPassageiro)
        #expect(c.contador == 1)
        #expect(c.arquivosDoBanco == Self.arquivosOriginais)
        #expect(c.backups.isEmpty)

        let segunda = c.abrirComArquivoQueNaoAbre()
        #expect(segunda.motivo == .erroPassageiro)
        #expect(c.contador == 2)
        #expect(c.arquivosDoBanco == Self.arquivosOriginais)
        #expect(c.backups.isEmpty)

        let terceira = c.abrirComArquivoQueNaoAbre()
        #expect(terceira.motivo == nil)
        #expect(c.defaults.object(forKey: BancoLocal.chaveAberturasPassageiras) == nil)
        #expect(c.arquivosDoBanco.isEmpty)
        try #require(c.backups.count == 1)
        let movidos = try FileManager.default.contentsOfDirectory(
            atPath: c.pasta.appendingPathComponent(c.backups[0]).path).sorted()
        #expect(movidos == Self.arquivosOriginais)
    }

    /// Uma abertura boa no meio zera: depois dela, a conta recomeça do 1.
    @Test func aberturaBoaZeraOContador() throws {
        let c = try Cenario()
        _ = c.abrirComArquivoQueNaoAbre()
        _ = c.abrirComArquivoQueNaoAbre()
        #expect(c.contador == 2)

        let boa = c.abrirBem()
        #expect(boa.motivo == nil)
        #expect(c.defaults.object(forKey: BancoLocal.chaveAberturasPassageiras) == nil)

        let depois = c.abrirComArquivoQueNaoAbre()
        #expect(depois.motivo == .erroPassageiro)
        #expect(c.contador == 1)
        #expect(c.arquivosDoBanco == Self.arquivosOriginais)
        #expect(c.backups.isEmpty)
    }

    /// Sem o `.sqlite` (primeira abertura) o erro passageiro segue como
    /// hoje: nada de memória nem de contador; o banco novo é criado.
    @Test func semArquivoSegueComoHoje() throws {
        let c = try Cenario(comArquivo: false)
        let memoria = c.memoria
        var chamadas = 0
        let aberto = BancoLocal.abrirComFallback(
            storeURL: c.store, defaults: c.defaults,
            abrir: {
                chamadas += 1
                if chamadas == 1 { throw NSError(domain: NSPOSIXErrorDomain, code: 13) }
                return memoria
            },
            abrirEmMemoria: { memoria })
        #expect(aberto.motivo == nil)
        #expect(chamadas == 2)
        #expect(c.defaults.object(forKey: BancoLocal.chaveAberturasPassageiras) == nil)
        #expect(c.backups.isEmpty)
    }

    /// Falta de espaço fica igual: em memória, nada movido e o contador
    /// das aberturas passageiras não muda.
    @Test func faltaDeEspacoNaoMexeNoContador() throws {
        let c = try Cenario()
        c.defaults.set(2, forKey: BancoLocal.chaveAberturasPassageiras)
        let memoria = c.memoria
        let aberto = BancoLocal.abrirComFallback(
            storeURL: c.store, defaults: c.defaults,
            abrir: { throw NSError(domain: NSSQLiteErrorDomain, code: 13) },
            abrirEmMemoria: { memoria })
        #expect(aberto.motivo == .semEspaco)
        #expect(c.contador == 2)
        #expect(c.arquivosDoBanco == Self.arquivosOriginais)
        #expect(c.backups.isEmpty)
    }

    /// Outro erro com o arquivo: quarentena na hora, como sempre.
    @Test func schemaIncompativelFazQuarentenaNaHora() throws {
        let c = try Cenario()
        let store = c.store
        let memoria = c.memoria
        let aberto = BancoLocal.abrirComFallback(
            storeURL: store, defaults: c.defaults,
            abrir: {
                if FileManager.default.fileExists(atPath: store.path) {
                    throw NSError(domain: NSCocoaErrorDomain, code: 134100)
                }
                return memoria
            },
            abrirEmMemoria: { memoria })
        #expect(aberto.motivo == nil)
        #expect(c.arquivosDoBanco.isEmpty)
        #expect(c.backups.count == 1)
    }

    nonisolated static func embrulhado(_ erro: NSError) -> NSError {
        let meio = NSError(domain: NSCocoaErrorDomain, code: 256,
                           userInfo: [NSUnderlyingErrorKey: erro])
        return NSError(domain: NSCocoaErrorDomain, code: 134110,
                       userInfo: [NSUnderlyingErrorKey: meio])
    }
}
