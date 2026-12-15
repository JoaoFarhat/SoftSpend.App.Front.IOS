import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Limpeza local na exclusão de conta (docs/publicacao.md §2, "Exclusão de
/// conta pelo app"): só depois do `DELETE /auth/conta` dar certo, o
/// `AuthService` apaga do aparelho tudo que é do `userId` — ciclos (a
/// cascata leva dias, gastos e os comprovantes criptografados), `UserModel`,
/// dados do Open Finance e os arquivos JSON do Apple Pay (fila e cartões).
/// Os dados dos outros usuários do aparelho ficam.
@MainActor
struct ApagarDadosLocaisTests {
    let container: ModelContainer
    let ctx: ModelContext
    let fila: ComprasAguardandoViagem
    let cartoes: CartoesApplePay
    /// Pasta própria do teste: faz o papel do `Application Support` (fila,
    /// cartões, banco e as quarentenas moram juntos lá).
    let pasta: URL
    let userId = "u1"
    let outroUserId = "u2"
    /// Pasta que não existe: a limpeza não acha relatório nem quarentena e
    /// não mexe nos arquivos de verdade do app de teste.
    let pastaVazia = FileManager.default.temporaryDirectory
        .appendingPathComponent("vazia-\(UUID().uuidString)", isDirectory: true)

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self, UserModel.self,
                 CartaoOpenFinance.self, FaturaCartao.self, TransacaoCartao.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("apagar-dados-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        fila = ComprasAguardandoViagem(
            arquivo: pasta.appendingPathComponent("compras-apple-pay.json"))
        cartoes = CartoesApplePay(
            arquivo: pasta.appendingPathComponent("cartoes-apple-pay.json"))
    }

    /// `apagar` com a pasta do teste no lugar do `Application Support`.
    private func apagar(removerItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
        try ApagarDadosLocais.apagar(userId: userId, contexto: ctx,
                                     fila: fila, cartoes: cartoes,
                                     pastaTemporaria: pastaVazia, pastaDoBanco: pasta,
                                     removerItem: removerItem)
    }

    /// A `FalhaNaLimpeza` que o `apagar` lançou; `nil` se não lançou (ou
    /// lançou outro erro) — o `#require` do teste falha nesse caso.
    private func falhaAoApagar(
        removerItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) -> ApagarDadosLocais.FalhaNaLimpeza? {
        do {
            try apagar(removerItem: removerItem)
            return nil
        } catch let falha as ApagarDadosLocais.FalhaNaLimpeza {
            return falha
        } catch {
            return nil
        }
    }

    private func nomesNaPasta() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: pasta.path).sorted()
    }

    private func escrever(_ nome: String, em dir: URL? = nil) throws {
        try Data("dado da conta".utf8).write(to: (dir ?? pasta).appendingPathComponent(nome))
    }

    /// Quarentenas como o app deixa: duas cópias corrompidas de cada lista
    /// JSON e duas pastas de backup do banco (com `.sqlite`, `-wal`, `-shm`).
    private func semearQuarentenas() throws {
        for sufixo in ["20261201-000000-abcd1234", "20261202-000000-ef567890"] {
            try escrever("compras-apple-pay.json.corrompido-\(sufixo)")
            try escrever("cartoes-apple-pay.json.corrompido-\(sufixo)")
        }
        for nome in ["softspend-backup-20261201-000000", "softspend-backup-20261201-000000-abcd1234"] {
            let backup = pasta.appendingPathComponent(nome)
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
            for arquivo in ["softspend_v1.sqlite", "softspend_v1.sqlite-wal", "softspend_v1.sqlite-shm"] {
                try escrever(arquivo, em: backup)
            }
        }
    }

    /// Ciclo → dia → gasto do usuário, com um comprovante criptografado no
    /// gasto (o blob mora na linha do gasto e sai pela cascata).
    private func semearViagem(userId: String) throws {
        let ciclo = CicloSoftex(userId: userId, valor_total: 700, gasto_total: 30,
                              periodo: "13/11 - 15/11", diaria: 100, titulo: "Cuiabá, MT")
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: .now, saldo: 70)
        dia.ciclo = ciclo
        ctx.insert(dia)
        let gasto = GastosDia(valor: 30, titulo: "Padaria", categoria: .ALIMENTACAO, dia: dia)
        gasto.comprovanteDataCriptografado = Data([0x01, 0x02, 0x03])
        ctx.insert(gasto)
        try ctx.save()
    }

    private func semearOpenFinance(userId: String, backendIdBase: Int) throws {
        let cartao = CartaoOpenFinance(backendId: backendIdBase, userId: userId,
                                       conexaoBackendId: 1, accountId: "acc")
        ctx.insert(cartao)
        let fatura = FaturaCartao(backendId: backendIdBase + 1, userId: userId,
                                  billId: "bill", cartao: cartao)
        ctx.insert(fatura)
        ctx.insert(TransacaoCartao(backendId: backendIdBase + 2, userId: userId,
                                   transactionId: "tx", cartao: cartao, fatura: fatura))
        try ctx.save()
    }

    private func contagens() throws -> (ciclos: Int, dias: Int, gastos: Int) {
        (
            try ctx.fetchCount(FetchDescriptor<CicloSoftex>()),
            try ctx.fetchCount(FetchDescriptor<DiaSoftex>()),
            try ctx.fetchCount(FetchDescriptor<GastosDia>())
        )
    }

    @Test func apagaCiclosDiasGastosUsuarioEMantemOutro() throws {
        try semearViagem(userId: userId)
        try semearViagem(userId: outroUserId)
        ctx.insert(UserModel(id: userId, nome: "Um", username: "um", email: "u@x.com"))
        ctx.insert(UserModel(id: outroUserId, nome: "Dois", username: "dois", email: "d@x.com"))
        try semearOpenFinance(userId: userId, backendIdBase: 1_000)
        try semearOpenFinance(userId: outroUserId, backendIdBase: 2_000)

        try apagar()

        // Tudo que sobrou no banco é do outro usuário.
        let (ciclos, dias, gastos) = try contagens()
        #expect(ciclos == 1 && dias == 1 && gastos == 1)
        let cicloRestante = try #require(ctx.fetch(FetchDescriptor<CicloSoftex>()).first)
        #expect(cicloRestante.userId == outroUserId)
        #expect(cicloRestante.dias?.first?.gastos.count == 1)

        // O UserModel dela sai; o do outro fica.
        let usuarios = try ctx.fetch(FetchDescriptor<UserModel>())
        #expect(usuarios.map(\.id) == [outroUserId])

        // Dados do Open Finance dela também saem, mesmo com o módulo desligado.
        #expect(try ctx.fetchCount(FetchDescriptor<CartaoOpenFinance>()) == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<FaturaCartao>()) == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<TransacaoCartao>()) == 1)
        #expect(try ctx.fetch(FetchDescriptor<CartaoOpenFinance>()).first?.userId == outroUserId)
    }

    @Test func filaECartoesSoDoUsuarioSaem() throws {
        for (i, uid) in [userId, outroUserId].enumerated() {
            try fila.adicionar(CompraAguardandoViagem(
                id: UUID(), userId: uid, valor: Decimal(10 + i),
                estabelecimento: "Padaria", cartao: nil, categoria: .OUTROS,
                recebidaEm: .now))
            try cartoes.registrarChegada(nome: "Cartão \(uid)", userId: uid)
        }

        try apagar()

        #expect(fila.ler(userId: userId).isEmpty)
        #expect(cartoes.ler(userId: userId).isEmpty)
        #expect(fila.ler(userId: outroUserId).count == 1)
        #expect(cartoes.ler(userId: outroUserId).count == 1)
        // O arquivo em si continua com os itens do outro usuário.
        #expect(fila.todas().count == 1)
        #expect(cartoes.todos().count == 1)
    }

    // MARK: - Quarentenas (cópias corrompidas e backups do banco)

    /// Todas as `.corrompido-*` da fila e dos cartões e todas as pastas
    /// `softspend-backup-*` saem — guardam dado da conta excluída. O banco
    /// em uso, as listas (com o outro usuário) e outros arquivos ficam.
    @Test func apagaCopiasCorrompidasEBackupsDoBanco() throws {
        try fila.adicionar(CompraAguardandoViagem(
            id: UUID(), userId: outroUserId, valor: 10, estabelecimento: "Padaria",
            cartao: nil, categoria: .OUTROS, recebidaEm: .now))
        try cartoes.registrarChegada(nome: "Cartão", userId: outroUserId)
        try semearQuarentenas()
        try escrever("softspend_v1.sqlite")
        try escrever("outro.json")

        try apagar()

        #expect(try nomesNaPasta() == [
            "cartoes-apple-pay.json", "compras-apple-pay.json",
            "outro.json", "softspend_v1.sqlite",
        ])
        #expect(fila.ler(userId: outroUserId).count == 1)
        #expect(cartoes.ler(userId: outroUserId).count == 1)
    }

    /// Lista JSON corrompida na hora da exclusão: tirar os itens põe o
    /// arquivo em quarentena (cria mais uma cópia) — e essa cópia também sai.
    @Test func listaCorrompidaNaHoraTambemSai() throws {
        try Data("{ não é json".utf8).write(to: fila.arquivo)
        try Data("{ não é json".utf8).write(to: cartoes.arquivo)

        try apagar()

        #expect(try nomesNaPasta().isEmpty)
    }

    /// Nada para apagar (sem quarentena, sem listas) não é falha.
    @Test func semNadaParaApagarNaoLanca() throws {
        try apagar()
        #expect(try nomesNaPasta().isEmpty)
    }

    /// Falha ao apagar um backup do banco é erro crítico: `apagar` lança
    /// `FalhaNaLimpeza` com a etapa — e as outras etapas rodam do mesmo jeito
    /// (banco local e cópias corrompidas saem).
    @Test func falhaAoApagarBackupLancaERodaOResto() throws {
        try semearViagem(userId: userId)
        try semearQuarentenas()
        struct Negado: Error {}

        let erro = try #require(falhaAoApagar(removerItem: { url in
            if url.lastPathComponent.hasPrefix(BancoLocal.prefixoBackup) { throw Negado() }
            try FileManager.default.removeItem(at: url)
        }))

        #expect(erro.etapas == [.backupsDoBanco])
        #expect(try contagens() == (0, 0, 0))
        #expect(try nomesNaPasta() == [
            "softspend-backup-20261201-000000", "softspend-backup-20261201-000000-abcd1234",
        ])
    }

    /// Falha ao apagar as cópias corrompidas também lança, uma etapa por lista.
    @Test func falhaAoApagarCopiaCorrompidaLanca() throws {
        try semearQuarentenas()
        struct Negado: Error {}

        let erro = try #require(falhaAoApagar(removerItem: { url in
            if url.lastPathComponent.contains(".corrompido-") { throw Negado() }
            try FileManager.default.removeItem(at: url)
        }))

        #expect(erro.etapas == [.copiasCorrompidasDaFila, .copiasCorrompidasDosCartoes])
        // Os backups do banco saíram mesmo assim.
        #expect(try nomesNaPasta().allSatisfy { !$0.hasPrefix(BancoLocal.prefixoBackup) })
    }

    /// Lista que existe mas não lê (permissão): os itens da conta não dá
    /// para tirar — `apagar` lança com a etapa, sem gravar lista vazia por
    /// cima (voltando a permissão, o arquivo está igual).
    @Test func listaIlegivelLanca() throws {
        try fila.adicionar(CompraAguardandoViagem(
            id: UUID(), userId: userId, valor: 42, estabelecimento: "Padaria",
            cartao: nil, categoria: .OUTROS, recebidaEm: .now))
        try cartoes.registrarChegada(nome: "Cartão", userId: userId)
        for arquivo in [fila.arquivo, cartoes.arquivo] {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o000], ofItemAtPath: arquivo.path)
        }
        defer {
            for arquivo in [fila.arquivo, cartoes.arquivo] {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o644], ofItemAtPath: arquivo.path)
            }
        }

        let erro = try #require(falhaAoApagar())

        #expect(erro.etapas == [.filaDeCompras, .cartoesApplePay])
        for arquivo in [fila.arquivo, cartoes.arquivo] {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: arquivo.path)
        }
        #expect(fila.ler(userId: userId).map(\.valor) == [42])
        #expect(cartoes.ler(userId: userId).map(\.nome) == ["Cartão"])
    }

    /// Limpeza falhou depois do DELETE dar certo: a sessão fecha do mesmo
    /// jeito (a conta não existe mais) e a tela de entrada avisa que os
    /// dados não saíram todos do iPhone.
    @Test func limpezaFalhandoFechaSessaoEAvisa() async throws {
        let service = AuthService.deTeste()
        service.currentUser = UserModel(id: userId, nome: "Um", username: "um", email: "u@x.com")
        service.isAuthenticated = true
        service.deletarContaNoServidor = {}
        service.apagarDadosLocais = { _ in
            throw ApagarDadosLocais.FalhaNaLimpeza(
                falhas: [(etapa: .backupsDoBanco, erro: CocoaError(.fileWriteNoPermission))])
        }

        await service.deleteAccount()

        #expect(service.currentUser == nil)
        #expect(service.isAuthenticated == false)
        #expect(service.errorMessage == ApagarDadosLocais.mensagemLimpezaIncompleta)
        #expect(service.isLoading == false)
    }

    /// DELETE falhou (rede, 5xx, 401): a limpeza local não roda — nada do
    /// aparelho sai e a sessão continua de pé para o usuário tentar de novo.
    @Test func deleteFalhandoNaoApagaNadaLocal() async throws {
        try semearViagem(userId: userId)

        var chamadas: [String] = []
        let service = AuthService.deTeste()
        service.currentUser = UserModel(id: userId, nome: "Um", username: "um", email: "u@x.com")
        service.isAuthenticated = true
        service.deletarContaNoServidor = {
            throw APIError.serverError(message: "falhou", requestId: "-", statusCode: 500)
        }
        service.apagarDadosLocais = { chamadas.append($0) }

        await service.deleteAccount()

        #expect(chamadas.isEmpty)
        #expect(try contagens() == (1, 1, 1))
        #expect(service.isAuthenticated)
        #expect(service.currentUser?.id == userId)
        #expect(service.errorMessage == "falhou")
        #expect(service.isLoading == false)
        // 500 não diz se o servidor apagou: o marcador fica esperando.
        #expect(service.limpezasPendentes.estado(de: userId) == .aguardandoServidor)
    }

    /// DELETE deu certo: a limpeza roda com o `userId` da sessão **antes** do
    /// logout apagar `currentUser`, e a sessão fecha no fim.
    @Test func deleteCertoLimpaAntesDoLogout() async throws {
        var chamadas: [String] = []
        let service = AuthService.deTeste()
        service.currentUser = UserModel(id: userId, nome: "Um", username: "um", email: "u@x.com")
        service.isAuthenticated = true
        service.deletarContaNoServidor = {}
        service.apagarDadosLocais = { chamadas.append($0) }

        await service.deleteAccount()

        #expect(chamadas == [userId])
        #expect(service.currentUser == nil)
        #expect(service.isAuthenticated == false)
        #expect(service.errorMessage == nil)
        #expect(service.isLoading == false)
        // A limpeza terminou: o marcador saiu.
        #expect(service.limpezasPendentes.todas().isEmpty)
    }
}
