//
//  BancoLocal.swift
//  SoftexVamo
//
//  Container único do banco local (SwiftData), extraído de `SoftexVamoApp`.
//

import Foundation
import CoreData
import SwiftData
import os

/// O `ModelContainer` único do app, compartilhado com o App Intent
/// "Registrar gasto" (Apple Pay, docs/cartao-sem-open-finance.md §1.3).
/// O nome `"softspend"` e o arquivo `softspend_v1.sqlite` não mudam, e a
/// quarentena continua igual: dois containers no mesmo arquivo é o que se
/// quer evitar, e o `mainContext` compartilhado faz a tela aberta atualizar
/// na hora em que a ação grava um gasto.
///
/// `nonisolated` porque a ação pode rodar com o aparelho trancado, fora do
/// MainActor; a inicialização é preguiçosa e thread-safe (static let).
nonisolated enum BancoLocal {
    private static let abertura: (container: ModelContainer, motivo: MotivoSoEmMemoria?) = {
        let aberto = criar()
        if aberto.motivo == nil {
            migrarDias(aberto.container, fusoDoAparelho: DiaDoCalendario.fusoDoAparelho())
        }
        return aberto
    }()

    static let container: ModelContainer = abertura.container

    /// Por que o banco real não abriu e `container` é só em memória (nada é
    /// gravado no arquivo); `nil` na abertura normal. Nos dois casos nenhum
    /// arquivo foi tocado: a faixa `motivo.aviso` fica no topo do
    /// `SoftexVamoApp.raiz` e, na próxima abertura que der certo, o banco de
    /// verdade volta com tudo intacto, inclusive o que ainda não subiu.
    static let motivoSoEmMemoria: MotivoSoEmMemoria? = abertura.motivo

    /// `true` quando o banco abriu só em memória, por qualquer motivo
    /// (`motivoSoEmMemoria`). É o que as gravações conferem antes de recusar.
    static let soEmMemoria: Bool = abertura.motivo != nil

    static let avisoSemEspaco = "Sem espaço no iPhone; libere espaço e abra de novo"

    static let avisoErroPassageiro = "Não foi possível abrir seus dados agora. Feche e abra o app de novo."

    /// Por que o banco abriu só em memória.
    nonisolated enum MotivoSoEmMemoria: Equatable, Sendable {
        /// iPhone sem espaço (`AcaoFalhaAbertura.emMemoriaSemEspaco`).
        case semEspaco
        /// Arquivo protegido (iPhone ainda não desbloqueado depois de
        /// reiniciar) ou banco ocupado (`AcaoFalhaAbertura.emMemoriaPassageiro`).
        case erroPassageiro

        /// Faixa fixa no topo da raiz.
        var aviso: String {
            switch self {
            case .semEspaco: BancoLocal.avisoSemEspaco
            case .erroPassageiro: BancoLocal.avisoErroPassageiro
            }
        }

        /// Resposta do atalho "Registrar gasto", que não grava nada.
        var respostaDoAtalho: String {
            switch self {
            case .semEspaco: "Sem espaço no iPhone; libere espaço e lance no app."
            case .erroPassageiro: BancoLocal.avisoErroPassageiro
            }
        }

        /// Aviso do "Lançar em …" recusado na folha das compras sem viagem.
        var recusaDoLancar: String {
            switch self {
            case .semEspaco: "Sem espaço no iPhone; libere espaço e lance de novo."
            case .erroPassageiro: BancoLocal.avisoErroPassageiro
            }
        }

        /// Ícone da faixa.
        var icone: String {
            switch self {
            case .semEspaco: "internaldrive"
            case .erroPassageiro: "exclamationmark.triangle"
            }
        }
    }

    /// Chave do `UserDefaults` com quantas aberturas seguidas caíram em
    /// `emMemoriaPassageiro`. Volta a 0 (sai) numa abertura boa e na
    /// quarentena.
    static let chaveAberturasPassageiras = "aberturasPassageirasSeguidas"

    /// Na 3ª abertura passageira seguida o banco vai para a quarentena: um
    /// arquivo que nunca abre não pode prender a pessoa num banco vazio.
    static let limiteAberturasPassageiras = 3

    /// Começo do nome das pastas de quarentena do banco, em `Application
    /// Support` (`softspend-backup-<yyyyMMdd-HHmmss>[-<uuid8>]`). A quarentena
    /// nunca apaga; a única exceção é a exclusão de conta confirmada
    /// (`ApagarDadosLocais`, docs/exclusao-de-conta.md).
    static let prefixoBackup = "softspend-backup-"

    /// Onde ficam o banco e as pastas de quarentena.
    static var pastaDoBanco: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    }

    private static let logger = Logger(subsystem: "br.com.softspend", category: "BancoLocal")

    /// Apaga todas as pastas `softspend-backup-*` de `pasta` — chamado só na
    /// exclusão de conta (`ApagarDadosLocais`): a cópia do banco em quarentena
    /// guarda viagens, gastos e notas da conta excluída. É o único lugar que
    /// apaga backup; a quarentena em si continua só movendo. **Lança** se
    /// não conseguir listar a pasta ou apagar algum backup (dado da conta
    /// ficaria no aparelho); um backup que não sai não impede os próximos,
    /// e o primeiro erro sobe no fim. Pasta ausente não lança.
    static func apagarBackups(
        em pasta: URL = pastaDoBanco,
        removerItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) throws {
        try QuarentenaArquivo.apagarItens(em: pasta, comPrefixo: prefixoBackup,
                                          removerItem: removerItem)
    }

    /// O que fazer quando o `ModelContainer` não abre. Decisão pura sobre o
    /// `NSError` (domínio + código + cadeia `NSUnderlyingErrorKey`) e sobre o
    /// `.sqlite` existir, testada em `SoftSpendTests/FaltaDeEspacoBancoTests.swift`
    /// e `ErroPassageiroBancoTests.swift`.
    nonisolated enum AcaoFalhaAbertura {
        /// Falta de espaço: não mexe em arquivo nenhum; abre só em memória.
        case emMemoriaSemEspaco
        /// Erro passageiro com o arquivo existindo (sem permissão de ler ou
        /// gravar, banco ocupado): não mexe em arquivo nenhum; abre só em
        /// memória. Na `limiteAberturasPassageiras`-ésima seguida, quarentena.
        case emMemoriaPassageiro
        /// Outro erro: `.sqlite`, `-wal` e `-shm` vão para a quarentena.
        case quarentena
    }

    /// Falta de espaço aparece como `NSCocoaErrorDomain` 640
    /// (`NSFileWriteOutOfSpaceError`) quando a falha vem do arquivo, ou como
    /// `NSSQLiteErrorDomain` 13 (`SQLITE_FULL`) quando vem do SQLite — às
    /// vezes como `NSUnderlyingError` de um erro maior do Core Data. `ENOSPC`
    /// (28) em `NSPOSIXErrorDomain` é a mesma coisa um andar abaixo.
    ///
    /// Erro passageiro (só com `arquivoExiste`; na primeira abertura, sem
    /// arquivo, segue a quarentena de sempre): `NSCocoaErrorDomain` 257/513
    /// (sem permissão de ler/gravar — o arquivo protegido antes do primeiro
    /// desbloqueio depois de reiniciar), `NSSQLiteErrorDomain` 5/6/23
    /// (`SQLITE_BUSY`, `SQLITE_LOCKED`, `SQLITE_AUTH`) e `NSPOSIXErrorDomain`
    /// 1/13/35 (`EPERM`, `EACCES`, `EAGAIN`), também como erro subjacente.
    /// Falta de espaço vale antes do passageiro.
    static func acaoAposFalhaDeAbertura(_ erro: Error, arquivoExiste: Bool) -> AcaoFalhaAbertura {
        let nsErro = erro as NSError
        if algumNaCadeia(nsErro, ehFaltaDeEspaco) { return .emMemoriaSemEspaco }
        if arquivoExiste, algumNaCadeia(nsErro, ehPassageiro) { return .emMemoriaPassageiro }
        return .quarentena
    }

    private static func ehFaltaDeEspaco(_ erro: NSError) -> Bool {
        switch (erro.domain, erro.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
             (NSSQLiteErrorDomain, 13),
             (NSPOSIXErrorDomain, 28):
            return true
        default:
            return false
        }
    }

    private static func ehPassageiro(_ erro: NSError) -> Bool {
        switch (erro.domain, erro.code) {
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError),   // 257
             (NSCocoaErrorDomain, NSFileWriteNoPermissionError),  // 513
             (NSSQLiteErrorDomain, 5),                            // SQLITE_BUSY
             (NSSQLiteErrorDomain, 6),                            // SQLITE_LOCKED
             (NSSQLiteErrorDomain, 23),                           // SQLITE_AUTH
             (NSPOSIXErrorDomain, 1),                             // EPERM
             (NSPOSIXErrorDomain, 13),                            // EACCES
             (NSPOSIXErrorDomain, 35):                            // EAGAIN
            return true
        default:
            return false
        }
    }

    /// O erro ou algum da cadeia `NSUnderlyingErrorKey` atende `teste`.
    private static func algumNaCadeia(_ erro: NSError, _ teste: (NSError) -> Bool) -> Bool {
        var atual: NSError? = erro
        var vistos = 0
        while let item = atual, vistos < 16 {
            if teste(item) { return true }
            atual = item.userInfo[NSUnderlyingErrorKey] as? NSError
            vistos += 1
        }
        return false
    }

    /// Segunda metade da migração V2 → V3 (`docs/fuso-horario.md` §5): o stage
    /// leve só cria a coluna `DiaSoftex.dataLocal`; aqui cada dia antigo ganha
    /// a sua data de calendário, antes de qualquer tela ou do App Intent lerem
    /// o banco (roda dentro do `static let`, uma vez por processo). Idempotente:
    /// sem dia vazio, é uma consulta e nada mais. Falha só loga — o
    /// `DiaSoftex.diaCivil` lê a coluna antiga enquanto `dataLocal` está vazio,
    /// e a próxima abertura tenta de novo.
    static func migrarDias(_ container: ModelContainer, fusoDoAparelho: TimeZone) {
        do {
            let preenchidos = try DiaSoftex.preencherDataLocal(em: ModelContext(container),
                                                               fusoDoAparelho: fusoDoAparelho)
            if preenchidos > 0 {
                logger.info("Migração do dia: \(preenchidos, privacy: .public) dias com data de calendário.")
            }
        } catch {
            logger.error("Migração do dia falhou (tenta de novo na próxima abertura): \(String(describing: error), privacy: .public)")
        }
    }

    /// Abre o banco local com o schema versionado atual (`SoftSpendSchemaV6`)
    /// e o `SoftSpendMigrationPlan` — um banco ainda no V1, V2, V3, V4 ou V5 é
    /// migrado na abertura (stages leves V1 → V2 → V3 → V4 → V5 → V6), sem
    /// perder o que não subiu.
    ///
    /// Se o container não abrir, o erro decide o fallback
    /// (`acaoAposFalhaDeAbertura`):
    ///
    /// - **Falta de espaço** (`NSCocoaErrorDomain` 640, `NSSQLiteErrorDomain`
    ///   13/`SQLITE_FULL`, `ENOSPC` — também via `NSUnderlyingErrorKey`):
    ///   nenhum arquivo é tocado; o container é só em memória
    ///   (`motivoSoEmMemoria == .semEspaco`) e o app avisa "Sem espaço no
    ///   iPhone; libere espaço e abra de novo". O `.sqlite` original — e o que
    ///   ainda não subiu — fica intacto.
    /// - **Erro passageiro com o `.sqlite` existindo** (sem permissão de ler ou
    ///   gravar, banco ocupado; ver `acaoAposFalhaDeAbertura`): também só em
    ///   memória, sem tocar em arquivo (`.erroPassageiro`, aviso "Não foi
    ///   possível abrir seus dados agora. Feche e abra o app de novo.").
    ///   O contador `aberturasPassageirasSeguidas` soma 1; na 3ª seguida,
    ///   quarentena como abaixo. Abertura boa zera.
    /// - **Qualquer outro erro** (banco de build antiga que não bate com
    ///   nenhuma versão do plano, corrupção...): quarentena — o `.sqlite`, o
    ///   `-wal` e o `-shm` são movidos para
    ///   `Application Support/softspend-backup-<yyyyMMdd-HHmmss>/` e um banco
    ///   novo é criado. Nada é apagado; o que já estava sincronizado volta do
    ///   backend.
    /// Spec: docs/migracao-banco-local-ios.md.
    private static func criar() -> (container: ModelContainer, motivo: MotivoSoEmMemoria?) {
        let schema = Schema(versionedSchema: SoftSpendSchemaV6.self)

        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let storeURL = supportDir.appendingPathComponent("softspend_v1.sqlite")
        let config = ModelConfiguration(
            "softspend",
            schema: schema,
            url: storeURL,
            allowsSave: true,
            cloudKitDatabase: .none
        )

        func abrir() throws -> ModelContainer {
            try ModelContainer(
                for: schema,
                migrationPlan: SoftSpendMigrationPlan.self,
                configurations: [config]
            )
        }

        func abrirEmMemoria() throws -> ModelContainer {
            let configMemoria = ModelConfiguration(
                "softspend",
                schema: schema,
                isStoredInMemoryOnly: true,
                allowsSave: true,
                cloudKitDatabase: .none
            )
            return try ModelContainer(
                for: schema,
                migrationPlan: SoftSpendMigrationPlan.self,
                configurations: [configMemoria]
            )
        }

        return abrirComFallback(storeURL: storeURL, defaults: .standard,
                                abrir: abrir, abrirEmMemoria: abrirEmMemoria)
    }

    /// O fallback do `criar`, com a abertura, o arquivo e o `UserDefaults`
    /// injetados para os testes (`SoftSpendTests/ErroPassageiroBancoTests.swift`).
    /// A quarentena usa a pasta do `storeURL`.
    static func abrirComFallback(
        storeURL: URL,
        defaults: UserDefaults,
        abrir: () throws -> ModelContainer,
        abrirEmMemoria: () throws -> ModelContainer
    ) -> (container: ModelContainer, motivo: MotivoSoEmMemoria?) {
        func abrirSoEmMemoria(_ motivo: MotivoSoEmMemoria) -> (container: ModelContainer, motivo: MotivoSoEmMemoria?) {
            do {
                return (try abrirEmMemoria(), motivo)
            } catch {
                let nsError = error as NSError
                logger.fault("Falha fatal ao abrir banco em memória: \(String(describing: error), privacy: .public) userInfo: \(String(describing: nsError.userInfo), privacy: .public)")
                fatalError("Não foi possível criar o banco local em memória: \(error)")
            }
        }

        do {
            let container = try abrir()
            if defaults.object(forKey: chaveAberturasPassageiras) != nil {
                defaults.removeObject(forKey: chaveAberturasPassageiras)
            }
            return (container, nil)
        } catch {
            let nsError = error as NSError
            logger.error("Falha ao abrir banco local em \(storeURL.path, privacy: .public): \(String(describing: error), privacy: .public)")
            logger.error("userInfo do erro: \(String(describing: nsError.userInfo), privacy: .public)")

            let arquivoExiste = FileManager.default.fileExists(atPath: storeURL.path)
            switch acaoAposFalhaDeAbertura(error, arquivoExiste: arquivoExiste) {
            case .emMemoriaSemEspaco:
                logger.warning("Sem espaço no iPhone: \(storeURL.path, privacy: .public) intocado, banco abre só em memória.")
                return abrirSoEmMemoria(.semEspaco)
            case .emMemoriaPassageiro:
                let seguidas = defaults.integer(forKey: chaveAberturasPassageiras) + 1
                if seguidas < limiteAberturasPassageiras {
                    defaults.set(seguidas, forKey: chaveAberturasPassageiras)
                    logger.warning("Erro passageiro (\(seguidas, privacy: .public)ª abertura seguida): \(storeURL.path, privacy: .public) intocado, banco abre só em memória.")
                    return abrirSoEmMemoria(.erroPassageiro)
                }
                logger.warning("Erro passageiro pela \(seguidas, privacy: .public)ª abertura seguida: o banco vai para a quarentena.")
            case .quarentena:
                break
            }

            defaults.removeObject(forKey: chaveAberturasPassageiras)
            if let backupDir = moverParaQuarentena(storeURL: storeURL,
                                                   supportDir: storeURL.deletingLastPathComponent()) {
                logger.warning("Banco antigo em quarentena (backup) em \(backupDir.path, privacy: .public). Criando banco novo.")
            }

            do {
                return (try abrir(), nil)
            } catch {
                let nsError = error as NSError
                logger.fault("Falha fatal ao recriar banco: \(String(describing: error), privacy: .public) userInfo: \(String(describing: nsError.userInfo), privacy: .public)")
                fatalError("Não foi possível criar o banco local: \(error)")
            }
        }
    }

    /// Move o `.sqlite`, o `-wal` e o `-shm` do banco para uma pasta de backup
    /// datada ao lado. Nunca apaga. Devolve a pasta se moveu ao menos um arquivo.
    private static func moverParaQuarentena(storeURL: URL, supportDir: URL) -> URL? {
        let fm = FileManager.default
        let nome = storeURL.lastPathComponent
        let arquivos = [nome, nome + "-wal", nome + "-shm"]
            .map { storeURL.deletingLastPathComponent().appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0.path) }

        guard !arquivos.isEmpty else {
            logger.warning("Nenhum arquivo do banco para pôr em quarentena em \(storeURL.path, privacy: .public).")
            return nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var backupDir = supportDir.appendingPathComponent("\(prefixoBackup)\(formatter.string(from: Date()))")
        if fm.fileExists(atPath: backupDir.path) {
            backupDir = supportDir.appendingPathComponent("\(prefixoBackup)\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(8))")
        }

        do {
            try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        } catch {
            logger.error("Não conseguiu criar a pasta de backup \(backupDir.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }

        var moveuAlgum = false
        for arquivo in arquivos {
            do {
                try fm.moveItem(at: arquivo, to: backupDir.appendingPathComponent(arquivo.lastPathComponent))
                moveuAlgum = true
            } catch {
                logger.error("Não conseguiu mover \(arquivo.lastPathComponent, privacy: .public) para o backup: \(String(describing: error), privacy: .public)")
            }
        }
        return moveuAlgum ? backupDir : nil
    }
}
