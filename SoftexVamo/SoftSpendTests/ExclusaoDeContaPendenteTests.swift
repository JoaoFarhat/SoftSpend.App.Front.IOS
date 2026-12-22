import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Exclusão de conta que não deixa dado no aparelho (docs/exclusao-de-conta.md):
/// o marcador "apagar os dados de <userId> pendente" é gravado antes do
/// DELETE, a limpeza é retomada a cada abertura até concluir, e o fim da
/// sessão depois de um DELETE sem resposta (refresh recusado: a conta não
/// existe mais) também apaga.
@MainActor
struct ExclusaoDeContaPendenteTests {
    let container: ModelContainer
    let ctx: ModelContext
    let fila: ComprasAguardandoViagem
    let cartoes: CartoesApplePay
    let painel: UserDefaults
    let pastaTemporaria: URL
    /// Faz o papel de `Application Support`: banco ativo e `softspend-backup-*`.
    let pastaDoBanco: URL
    let limpezas: LimpezasDeContaPendentes
    /// Onde os marcadores ficam (em memória): os testes da linha ilegível
    /// escrevem e leem o valor bruto aqui.
    let armazem = ArmazemDeMarcadoresEmMemoria()
    let armazemIlegivel = ArmazemDeMarcadoresEmMemoria()
    /// O relógio monotônico do `AuthService` (ms), que o teste avança.
    let relogio = RelogioDeTeste()
    let userId = "u1"
    let outroUserId = "u2"

    private enum ErroDeTeste: Error { case bancoOcupado }

    final class RelogioDeTeste {
        var agora: Int64 = 1_000
    }

    /// `AuthService` com os marcadores e o relógio deste teste.
    private func novoServico() -> AuthService {
        let relogio = relogio
        let service = AuthService(limpezasPendentes: limpezas, relogio: { relogio.agora })
        service.apagarLembretes = {}
        service.apagarConsentimentosDeLeitura = {}
        return service
    }

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self, UserModel.self,
                 CartaoOpenFinance.self, FaturaCartao.self, TransacaoCartao.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exclusao-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fila = ComprasAguardandoViagem(arquivo: dir.appendingPathComponent("fila.json"))
        cartoes = CartoesApplePay(arquivo: dir.appendingPathComponent("cartoes.json"))
        pastaTemporaria = dir.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: pastaTemporaria, withIntermediateDirectories: true)
        pastaDoBanco = dir.appendingPathComponent("banco", isDirectory: true)
        try FileManager.default.createDirectory(at: pastaDoBanco, withIntermediateDirectories: true)
        painel = UserDefaults(suiteName: "painel-\(UUID().uuidString)")!
        limpezas = .emMemoria(armazem, ilegivel: armazemIlegivel)
    }

    // MARK: - Ajudantes

    /// A limpeza de verdade, apontada para o banco, os arquivos e o App
    /// Group deste teste.
    private func limpezaReal() -> (String) throws -> Void {
        let ctx = ctx, fila = fila, cartoes = cartoes, painel = painel
        let pasta = pastaTemporaria, banco = pastaDoBanco
        return { uid in
            try ApagarDadosLocais.apagar(userId: uid, contexto: ctx, fila: fila,
                                         cartoes: cartoes, defaults: painel,
                                         pastaTemporaria: pasta, pastaDoBanco: banco)
        }
    }

    /// `AuthService` logado como `userId`, com as costuras de sessão no
    /// lugar (nada vai ao Keychain nem à rede de verdade).
    private func servicoLogado(cofre: CofreDeTeste) -> AuthService {
        let service = novoServico()
        service.apagarDadosLocais = limpezaReal()
        service.apagarTokensDoKeychain = { cofre.tokens.removeAll() }
        service.descartarTokensEmMemoria = { cofre.pendenteEmMemoria = nil }
        service.lerRefreshTokenParaRevogar = { nil }
        service.revogarSessaoNoServidor = { _ in }
        let painel = painel
        service.apagarResumoDoWidget = { _ = PainelHojeApp.apagar(defaults: painel) }
        service.desligarBloqueio = {}
        service.currentUser = UserModel(id: userId, nome: "Um", username: "um", email: "u@x.com")
        service.isAuthenticated = true
        return service
    }

    /// Cofre de mentira: o que o logout tem que esvaziar.
    final class CofreDeTeste {
        var tokens: [String: String] = ["access": "access-u1", "refresh": "refresh-u1"]
        var pendenteEmMemoria: String? = "par-pendente"
    }

    /// Tudo que o aparelho guarda de um usuário: viagem com nota
    /// criptografada, Open Finance, `UserModel`, fila e cartões do Apple Pay.
    private func semearTudo(userId: String, base: Int) throws {
        let ciclo = CicloSoftex(userId: userId, valor_total: 700, gasto_total: 30,
                              periodo: "13/11 - 15/11", diaria: 100, titulo: "Cuiabá, MT")
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: .now, saldo: 70)
        dia.ciclo = ciclo
        ctx.insert(dia)
        let gasto = GastosDia(valor: 30, titulo: "Padaria", categoria: .ALIMENTACAO, dia: dia)
        gasto.comprovanteDataCriptografado = Data([0x01, 0x02, 0x03])
        ctx.insert(gasto)

        let cartao = CartaoOpenFinance(backendId: base, userId: userId,
                                       conexaoBackendId: 1, accountId: "acc")
        ctx.insert(cartao)
        let fatura = FaturaCartao(backendId: base + 1, userId: userId,
                                  billId: "bill", cartao: cartao)
        ctx.insert(fatura)
        ctx.insert(TransacaoCartao(backendId: base + 2, userId: userId,
                                   transactionId: "tx", cartao: cartao, fatura: fatura))
        ctx.insert(UserModel(id: userId, nome: "Nome \(userId)", username: userId,
                             email: "\(userId)@x.com"))
        try ctx.save()

        try fila.adicionar(CompraAguardandoViagem(
            id: UUID(), userId: userId, valor: 10, estabelecimento: "Padaria",
            cartao: nil, categoria: .OUTROS, recebidaEm: .now))
        try cartoes.registrarChegada(nome: "Cartão \(userId)", userId: userId)
    }

    private func gravarResumoDoWidget() {
        _ = PainelHoje.gravar(PainelHoje(
            userId: userId, cicloId: UUID(), cidade: "Cuiabá, MT", diaria: 100,
            dias: [DiaPainel(data: "2026-11-13", gasto: 30)]
        ), em: painel)
    }

    private func gravarRelatorio() throws -> URL {
        let url = pastaTemporaria.appendingPathComponent(
            CiclosViewModel.nomeArquivoExportacao(titulo: "Cuiabá, MT", formato: .pdf))
        try Data([0x25, 0x50, 0x44, 0x46]).write(to: url)
        return url
    }

    private func dadosDo(_ uid: String) throws -> Int {
        try ctx.fetchCount(FetchDescriptor<CicloSoftex>(predicate: #Predicate { $0.userId == uid }))
            + ctx.fetchCount(FetchDescriptor<UserModel>(predicate: #Predicate { $0.id == uid }))
            + ctx.fetchCount(FetchDescriptor<CartaoOpenFinance>(predicate: #Predicate { $0.userId == uid }))
            + ctx.fetchCount(FetchDescriptor<FaturaCartao>(predicate: #Predicate { $0.userId == uid }))
            + ctx.fetchCount(FetchDescriptor<TransacaoCartao>(predicate: #Predicate { $0.userId == uid }))
            + fila.ler(userId: uid).count
            + cartoes.ler(userId: uid).count
    }

    // MARK: - Falha na limpeza: o pendente fica e a próxima abertura conclui

    @Test func falhaNaLimpezaDeixaOPendenteEAProximaAberturaConclui() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let cofre = CofreDeTeste()
        let service = servicoLogado(cofre: cofre)
        service.deletarContaNoServidor = {}
        // Banco ocupado pelo envio na hora da exclusão.
        let real = limpezaReal()
        var falhar = true
        service.apagarDadosLocais = { uid in
            if falhar { falhar = false; throw ErroDeTeste.bancoOcupado }
            try real(uid)
        }

        await service.deleteAccount()

        // A conta saiu do servidor e a sessão fechou, mas os dados ficaram:
        // o marcador também, já confirmado.
        #expect(service.isAuthenticated == false)
        #expect(service.currentUser == nil)
        #expect(limpezas.estado(de: userId) == .confirmada)
        #expect(try dadosDo(userId) > 0)

        // Próxima abertura: outro `AuthService` (app reaberto) com o mesmo
        // marcador retoma a limpeza e conclui.
        let reaberto = novoServico()
        reaberto.apagarDadosLocais = limpezaReal()
        reaberto.retomarLimpezasPendentes()

        #expect(try dadosDo(userId) == 0)
        #expect(try ctx.fetchCount(FetchDescriptor<DiaSoftex>()) == 0)
        #expect(try ctx.fetchCount(FetchDescriptor<GastosDia>()) == 0)
        #expect(limpezas.todas().isEmpty)

        // Retomar de novo é inofensivo (idempotente).
        reaberto.retomarLimpezasPendentes()
        #expect(limpezas.todas().isEmpty)
    }

    /// Enquanto a limpeza falha, o marcador nunca sai — tentar várias vezes
    /// não perde a pendência.
    @Test func limpezaQueContinuaFalhandoNuncaTiraOMarcador() {
        limpezas.marcarConfirmada(userId)
        let service = novoServico()
        var tentativas = 0
        service.apagarDadosLocais = { _ in
            tentativas += 1
            throw ErroDeTeste.bancoOcupado
        }

        service.retomarLimpezasPendentes()
        service.retomarLimpezasPendentes()

        #expect(tentativas == 2)
        #expect(limpezas.estado(de: userId) == .confirmada)
    }

    // MARK: - Resposta perdida do DELETE seguida de 401

    /// O servidor aplicou o DELETE, mas a resposta se perdeu (timeout): o
    /// app segue logado, com o marcador esperando. O próximo pedido dá 401,
    /// o refresh é recusado (a conta não existe) e o `NetworkManager` chama
    /// o logout — que confirma e apaga tudo.
    @Test func respostaPerdidaDoDeleteSeguidaDe401ApagaTudo() async throws {
        try semearTudo(userId: userId, base: 1_000)
        try semearTudo(userId: outroUserId, base: 2_000)
        let cofre = CofreDeTeste()
        let service = servicoLogado(cofre: cofre)
        service.deletarContaNoServidor = { throw URLError(.timedOut) }

        await service.deleteAccount()

        #expect(service.isAuthenticated)
        #expect(service.errorMessage == AuthService.mensagemExclusaoSemConfirmacao)
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)
        #expect(try dadosDo(userId) > 0)

        // O `aoRecusarSessao` do `NetworkManager.shared` depois do refresh
        // recusado pelo servidor.
        service.logoutPorSessaoRecusada()

        #expect(try dadosDo(userId) == 0)
        #expect(limpezas.todas().isEmpty)
        #expect(cofre.tokens.isEmpty)
        // Os dados do outro usuário do aparelho continuam.
        #expect(try ctx.fetchCount(FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.userId == "u2" })) == 1)
        #expect(fila.ler(userId: outroUserId).count == 1)
        #expect(cartoes.ler(userId: outroUserId).count == 1)
    }

    /// DELETE sem resposta, mas o refresh só é recusado semanas depois: o
    /// marcador velho não prova mais que a conta sumiu. O logout tira o
    /// marcador sem apagar os dados que ainda não subiram.
    @Test func refreshRecusadoSemanasDepoisDoDeleteSemRespostaNaoApagaNada() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())
        service.deletarContaNoServidor = { throw URLError(.timedOut) }
        await service.deleteAccount()
        #expect(limpezas.aguardandoServidorDentroDaValidade(userId))

        // O marcador novo carrega a hora; aqui ele é envelhecido além da
        // janela de 24 h, como se a recusa chegasse semanas depois.
        var bruto = try #require(armazem.valor as? [String: Any])
        bruto[userId] = [
            "estado": LimpezasDeContaPendentes.Estado.aguardandoServidor.rawValue,
            "marcadoEmMs": 0,
        ] as [String: Any]
        armazem.valor = bruto
        #expect(!limpezas.aguardandoServidorDentroDaValidade(userId))

        service.logoutPorSessaoRecusada()

        #expect(service.isAuthenticated == false)
        #expect(limpezas.estado(de: userId) == nil)
        #expect(try dadosDo(userId) == 7)
    }

    /// Marcador legado, gravado por uma versão sem carimbo, também não é
    /// prova bastante para apagar.
    @Test func marcadorAguardandoSemHoraNaoConfirmaExclusao() {
        armazem.valor = [userId: LimpezasDeContaPendentes.Estado.aguardandoServidor.rawValue]
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)
        #expect(!limpezas.aguardandoServidorDentroDaValidade(userId))
    }

    /// A pessoa toca "Excluir conta" de novo depois da resposta perdida: o
    /// DELETE leva 401, o servidor recusa o refresh, o `NetworkManager`
    /// chama o `logoutPorSessaoRecusada` e o erro que volta é
    /// `.authentication`. A exclusão conclui e apaga, sem alerta de erro.
    @Test func segundaTentativaComRefreshRecusadoApagaTudo() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let cofre = CofreDeTeste()
        let service = servicoLogado(cofre: cofre)
        service.deletarContaNoServidor = { throw URLError(.networkConnectionLost) }
        await service.deleteAccount()
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)

        service.deletarContaNoServidor = {
            await MainActor.run { service.logoutPorSessaoRecusada() }
            throw APIError.authentication
        }
        await service.deleteAccount()

        #expect(service.isAuthenticated == false)
        #expect(service.errorMessage == nil)
        #expect(try dadosDo(userId) == 0)
        #expect(limpezas.todas().isEmpty)
    }

    // MARK: - Logout comum não apaga conta viva (revisão do arquiteto)

    /// DELETE sem internet e depois "Sair da conta": nada prova que a conta
    /// sumiu. O logout tira o marcador e não apaga nada — os gastos e notas
    /// que ainda não subiram continuam no aparelho.
    @Test func deleteSemRedeSeguidoDeSairNaoApagaNadaETiraOMarcador() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())
        service.deletarContaNoServidor = { throw URLError(.notConnectedToInternet) }
        await service.deleteAccount()
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)

        service.logout()

        #expect(service.isAuthenticated == false)
        #expect(limpezas.todas().isEmpty)
        #expect(try dadosDo(userId) == 7)
        #expect(try ctx.fetchCount(FetchDescriptor<GastosDia>()) == 1)

        // Nem a próxima abertura apaga: não há exclusão pendente.
        service.retomarLimpezasPendentes()
        #expect(try dadosDo(userId) == 7)
    }

    /// O mesmo com o logout que o `NetworkManager` faz quando o refresh
    /// falha por rede (`aoDeslogar`, sem revogar): não é recusa do servidor.
    @Test func deleteSemRedeSeguidoDeLogoutPorRedeNaoApagaNada() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())
        service.deletarContaNoServidor = { throw URLError(.timedOut) }
        await service.deleteAccount()

        service.logout(revogandoNoServidor: false)

        #expect(limpezas.todas().isEmpty)
        #expect(try dadosDo(userId) == 7)
    }

    // MARK: - Refresh aceito prova que a conta existe

    /// O caso que motivou a tarefa: DELETE com a resposta perdida (a conta
    /// continua existindo), depois um refresh aceito. O marcador sai — e o
    /// fim de sessão semanas depois (refresh vencido, recusado pelo
    /// servidor) não apaga os gastos que ainda não subiram.
    @Test func respostaPerdidaDoDeleteERefreshAceitoDepoisTiraOMarcadorENaoApagaPendentes() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())
        relogio.agora = 1_000
        service.deletarContaNoServidor = { throw URLError(.timedOut) }
        await service.deleteAccount()
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)

        // O refresh começa depois do fim do DELETE (relógio monotônico).
        relogio.agora = 5_000
        service.sessaoRenovada(userId: userId, iniciadoEmMs: 2_000)

        #expect(limpezas.todas().isEmpty)

        // Semanas depois o refresh vence e o servidor o recusa.
        service.logoutPorSessaoRecusada()

        #expect(service.isAuthenticated == false)
        #expect(try dadosDo(userId) == 7)
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(gastos.count == 1)
        #expect(gastos.first?.syncStatusRaw == SyncStatus.pending.rawValue)
        #expect(gastos.first?.comprovanteDataCriptografado != nil)
    }

    /// O mesmo com o "Sair da conta" depois do refresh aceito.
    @Test func refreshAceitoDepoisDoDeleteESairNaoApagaNada() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())
        service.deletarContaNoServidor = { throw URLError(.networkConnectionLost) }
        await service.deleteAccount()

        service.sessaoRenovada(userId: userId, iniciadoEmMs: relogio.agora + 1)
        service.logout()

        #expect(limpezas.todas().isEmpty)
        #expect(try dadosDo(userId) == 7)
    }

    /// Refresh que começou antes do fim do DELETE não prova nada: o servidor
    /// pode ter renovado e só depois apagado a conta. O marcador fica — no
    /// empate também. E com o DELETE em voo, nenhuma renovação conta.
    @Test func refreshQueComecouAntesDoFimDoDeleteNaoTiraOMarcador() async throws {
        let service = servicoLogado(cofre: CofreDeTeste())
        let relogio = relogio
        relogio.agora = 1_000
        service.deletarContaNoServidor = {
            await MainActor.run {
                // Refresh aceito chegando com o DELETE em voo, mesmo com um
                // instante "do futuro": não conta.
                service.sessaoRenovada(userId: "u1", iniciadoEmMs: 9_999_999)
                relogio.agora = 2_000
            }
            throw URLError(.timedOut)
        }
        await service.deleteAccount()
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)

        // Começou durante o DELETE (1 500) e o aviso só chegou depois.
        relogio.agora = 3_000
        service.sessaoRenovada(userId: userId, iniciadoEmMs: 1_500)
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)

        // Empate com o fim do DELETE.
        service.sessaoRenovada(userId: userId, iniciadoEmMs: 2_000)
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)

        // E o logout por refresh recusado, a seguir, confirma e apaga.
        service.logoutPorSessaoRecusada()
        #expect(limpezas.todas().isEmpty)
    }

    /// Resposta perdida e o refresh seguinte recusado (401): a conta não
    /// existe mais e tudo sai — o refresh aceito de antes do DELETE não
    /// atrapalha.
    @Test func respostaPerdidaERefresh401DepoisApagaTudo() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())
        // Um refresh aceito antes da exclusão não deixa rastro.
        service.sessaoRenovada(userId: userId, iniciadoEmMs: relogio.agora)
        relogio.agora = 2_000
        service.deletarContaNoServidor = { throw URLError(.timedOut) }
        await service.deleteAccount()
        #expect(limpezas.estado(de: userId) == .aguardandoServidor)

        service.logoutPorSessaoRecusada()

        #expect(try dadosDo(userId) == 0)
        #expect(try ctx.fetchCount(FetchDescriptor<GastosDia>()) == 0)
        #expect(limpezas.todas().isEmpty)
    }

    /// Marcador confirmado nunca sai por refresh aceito: só a limpeza
    /// terminada o tira.
    @Test func marcadorConfirmadoNaoSaiComRefreshAceito() {
        limpezas.marcarConfirmada(userId)
        let service = servicoLogado(cofre: CofreDeTeste())
        relogio.agora = 10_000

        service.sessaoRenovada(userId: userId, iniciadoEmMs: 20_000)

        #expect(limpezas.estado(de: userId) == .confirmada)
    }

    /// Refresh de outra conta que não a logada não tira o marcador dela.
    @Test func refreshDeOutraContaNaoTiraOMarcador() throws {
        try limpezas.marcarAguardandoServidor(outroUserId)
        let service = servicoLogado(cofre: CofreDeTeste())

        service.sessaoRenovada(userId: outroUserId, iniciadoEmMs: relogio.agora + 1)

        #expect(limpezas.estado(de: outroUserId) == .aguardandoServidor)
    }

    /// Sessão recusada pelo servidor sem exclusão pendente é um logout
    /// comum: não apaga nada.
    @Test func sessaoRecusadaSemExclusaoPendenteNaoApagaNada() throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())

        service.logoutPorSessaoRecusada()

        #expect(service.isAuthenticated == false)
        #expect(try dadosDo(userId) == 7)
    }

    // MARK: - Nada do usuário sobra no banco, nos arquivos e no cofre

    @Test func nadaDoUsuarioSobraNoBancoNosArquivosENoCofre() async throws {
        try semearTudo(userId: userId, base: 1_000)
        try semearTudo(userId: outroUserId, base: 2_000)
        gravarResumoDoWidget()
        let relatorio = try gravarRelatorio()
        let outroArquivo = pastaTemporaria.appendingPathComponent("nao-e-relatorio.txt")
        try Data([0x01]).write(to: outroArquivo)
        let cofre = CofreDeTeste()
        let service = servicoLogado(cofre: cofre)
        service.deletarContaNoServidor = {}

        await service.deleteAccount()

        // Banco: nada do usuário (dias e gastos, com a nota, só os do outro).
        #expect(try dadosDo(userId) == 0)
        #expect(try ctx.fetchCount(FetchDescriptor<DiaSoftex>()) == 1)
        let gastos = try ctx.fetch(FetchDescriptor<GastosDia>())
        #expect(gastos.count == 1)
        #expect(gastos.first?.dia?.ciclo?.userId == outroUserId)
        // Arquivos: fila, cartões, relatório e resumo do widget.
        #expect(fila.ler(userId: userId).isEmpty)
        #expect(cartoes.ler(userId: userId).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: relatorio.path))
        #expect(FileManager.default.fileExists(atPath: outroArquivo.path))
        #expect(PainelHoje.ler(de: painel) == nil)
        // Cofre: tokens do Keychain e o par pendente em memória.
        #expect(cofre.tokens.isEmpty)
        #expect(cofre.pendenteEmMemoria == nil)
        // E o próprio marcador.
        #expect(limpezas.todas().isEmpty)
        // O outro usuário segue inteiro.
        #expect(try dadosDo(outroUserId) == 7)
    }

    // MARK: - Cópias de quarentena

    /// A exclusão confirmada apaga as cópias de quarentena — as pastas
    /// `softspend-backup-*` do banco e os `*.corrompido-*` da fila e dos
    /// cartões, que misturam todas as contas e o app nunca lê. Os arquivos
    /// ativos (o banco e as listas com os itens do outro usuário) ficam.
    @Test func copiasDeQuarentenaSomemEArquivosAtivosDoOutroUsuarioFicam() async throws {
        let fm = FileManager.default
        try semearTudo(userId: userId, base: 1_000)
        try semearTudo(userId: outroUserId, base: 2_000)

        let bancoAtivo = pastaDoBanco.appendingPathComponent("softspend_v1.sqlite")
        try Data([0x53, 0x51]).write(to: bancoAtivo)
        let backup = pastaDoBanco.appendingPathComponent(
            "\(BancoLocal.prefixoBackup)20261201-101010", isDirectory: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data([0x01]).write(to: backup.appendingPathComponent("softspend_v1.sqlite"))
        try Data([0x02]).write(to: backup.appendingPathComponent("softspend_v1.sqlite-wal"))
        let filaCorrompida = QuarentenaArquivo.destino(para: fila.arquivo, em: .now)
        let cartoesCorrompidos = QuarentenaArquivo.destino(para: cartoes.arquivo, em: .now)
        try Data("{lixo".utf8).write(to: filaCorrompida)
        try Data("{lixo".utf8).write(to: cartoesCorrompidos)

        let service = servicoLogado(cofre: CofreDeTeste())
        service.deletarContaNoServidor = {}

        await service.deleteAccount()

        // Cópias de quarentena: todas saem.
        #expect(!fm.fileExists(atPath: backup.path))
        #expect(!fm.fileExists(atPath: filaCorrompida.path))
        #expect(!fm.fileExists(atPath: cartoesCorrompidos.path))
        // Arquivos ativos: ficam, com os itens do outro usuário.
        #expect(fm.fileExists(atPath: bancoAtivo.path))
        #expect(fm.fileExists(atPath: fila.arquivo.path))
        #expect(fm.fileExists(atPath: cartoes.arquivo.path))
        #expect(fila.ler(userId: outroUserId).count == 1)
        #expect(cartoes.ler(userId: outroUserId).count == 1)
        #expect(try dadosDo(outroUserId) == 7)
        #expect(limpezas.todas().isEmpty)
    }

    /// Cópia que não sai (aqui, uma pasta sem permissão de escrita) faz a
    /// limpeza falhar: o marcador fica para a próxima abertura.
    @Test func copiaQueNaoSaiDeixaOMarcador() async throws {
        let fm = FileManager.default
        let backup = pastaDoBanco.appendingPathComponent(
            "\(BancoLocal.prefixoBackup)20261201-101010", isDirectory: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data([0x01]).write(to: backup.appendingPathComponent("softspend_v1.sqlite"))
        // Sem escrita na pasta do banco, a pasta do backup não pode sair dela.
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: pastaDoBanco.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pastaDoBanco.path) }

        let service = servicoLogado(cofre: CofreDeTeste())
        service.deletarContaNoServidor = {}

        await service.deleteAccount()

        #expect(fm.fileExists(atPath: backup.path))
        #expect(limpezas.estado(de: userId) == .confirmada)
    }

    // MARK: - Quando o marcador sai sem apagar

    /// 4xx é o servidor recusando: a conta não foi apagada, o marcador sai
    /// e nada local muda.
    @Test func deleteRecusadoPeloServidorTiraOMarcador() async throws {
        try semearTudo(userId: userId, base: 1_000)
        let service = servicoLogado(cofre: CofreDeTeste())
        service.deletarContaNoServidor = {
            throw APIError.serverError(message: "Não permitido", requestId: "r1", statusCode: 403)
        }

        await service.deleteAccount()

        #expect(service.isAuthenticated)
        #expect(service.errorMessage == "Não permitido")
        #expect(limpezas.todas().isEmpty)
        #expect(try dadosDo(userId) > 0)

        // Um logout depois não apaga nada: não há exclusão pendente.
        service.logout(revogandoNoServidor: false)
        #expect(try dadosDo(userId) > 0)
    }

    /// A mesma conta entrou de novo: ela existe, então o DELETE que ficou
    /// sem resposta não foi aplicado e o marcador sai.
    @Test func loginDaMesmaContaTiraOMarcadorQueEsperavaOServidor() async throws {
        try limpezas.marcarAguardandoServidor(userId)
        let service = novoServico()
        service.gravarParDeTokens = { _, _ in .gravou }
        let uid = userId
        service.entrarNoServidor = { _ in
            AuthResponse(id: uid, nome: "Um", username: "um", email: "u@x.com",
                         accessToken: "a", refreshToken: "r",
                         expiresIn: 3600, tokenType: "bearer")
        }

        await service.login(email: "u@x.com", senha: "senha")

        #expect(service.isAuthenticated)
        #expect(limpezas.todas().isEmpty)

        // Sai sem tocar no Keychain nem no servidor de verdade.
        service.apagarTokensDoKeychain = {}
        service.descartarTokensEmMemoria = {}
        service.lerRefreshTokenParaRevogar = { nil }
        service.apagarResumoDoWidget = {}
        service.desligarBloqueio = {}
        service.apagarDadosLocais = { _ in _ = Issue.record("não devia apagar") }
        service.logout(revogandoNoServidor: false)
    }

    /// A retomada nunca apaga os dados de quem está logado agora.
    @Test func retomadaNaoApagaAContaLogada() throws {
        limpezas.marcarConfirmada(userId)
        let service = novoServico()
        service.currentUser = UserModel(id: userId, nome: "Um", username: "um", email: "u@x.com")
        service.isAuthenticated = true
        var chamadas = 0
        service.apagarDadosLocais = { _ in chamadas += 1 }

        service.retomarLimpezasPendentes()

        #expect(chamadas == 0)
        #expect(limpezas.estado(de: userId) == .confirmada)
    }

    // MARK: - Marcador

    @Test func marcadorConfirmadoNaoVoltaAEsperarOServidor() throws {
        limpezas.marcarConfirmada(userId)
        try limpezas.marcarAguardandoServidor(userId)
        #expect(limpezas.estado(de: userId) == .confirmada)

        try limpezas.marcarAguardandoServidor(outroUserId)
        #expect(limpezas.confirmadas() == [userId])
        #expect(limpezas.estado(de: outroUserId) == .aguardandoServidor)

        limpezas.remover(userId)
        limpezas.remover(outroUserId)
        #expect(limpezas.todas().isEmpty)
    }

    /// Entrada ilegível (estado desconhecido, valor que nem é texto): a
    /// leitura devolve só as válidas, e remover ou gravar outra conta deixa
    /// a ilegível exatamente como estava.
    @Test func linhaIlegivelSobreviveARemoverDeOutroId() throws {
        armazem.valor = [
            "u9": "estadoDeUmaVersaoFutura",
            "u8": 42,
            userId: LimpezasDeContaPendentes.Estado.confirmada.rawValue,
        ] as [String: Any]

        #expect(limpezas.todas() == [userId: .confirmada])
        #expect(limpezas.confirmadas() == [userId])

        limpezas.remover(userId)

        #expect(limpezas.todas().isEmpty)
        var bruto = try #require(armazem.valor as? [String: Any])
        #expect(bruto.count == 2)
        #expect(bruto["u9"] as? String == "estadoDeUmaVersaoFutura")
        #expect(bruto["u8"] as? Int == 42)

        // Gravar outra conta também as mantém.
        try limpezas.marcarAguardandoServidor(outroUserId)
        limpezas.marcarConfirmada("u3")
        bruto = try #require(armazem.valor as? [String: Any])
        #expect(bruto.count == 4)
        #expect(bruto["u9"] as? String == "estadoDeUmaVersaoFutura")
        #expect(bruto["u8"] as? Int == 42)
        #expect(limpezas.todas() == [outroUserId: .aguardandoServidor, "u3": .confirmada])

        // Remover a última válida não apaga a chave: as ilegíveis ficam.
        limpezas.remover(outroUserId)
        limpezas.remover("u3")
        bruto = try #require(armazem.valor as? [String: Any])
        #expect(Set(bruto.keys) == ["u9", "u8"])
    }

    /// Valor inteiro que nem é um dicionário: vai para o lado, intacto, e a
    /// exclusão seguinte consegue gravar o marcador.
    @Test func valorInteiroIlegivelVaiParaOLadoSemSerSobrescrito() throws {
        armazem.valor = "lixo"

        #expect(limpezas.todas().isEmpty)
        try limpezas.marcarAguardandoServidor(userId)

        #expect(limpezas.estado(de: userId) == .aguardandoServidor)
        #expect(armazemIlegivel.valor as? String == "lixo")

        // Um segundo valor ilegível não sobrescreve o primeiro guardado: a
        // gravação não acontece e o DELETE não sai.
        armazem.valor = Data([0x01])
        #expect(throws: LimpezasDeContaPendentes.ErroAoGravar.self) {
            try limpezas.marcarAguardandoServidor(outroUserId)
        }
        #expect(armazemIlegivel.valor as? String == "lixo")
        #expect(armazem.valor as? Data == Data([0x01]))
    }

    @Test func soQuatrocentosClarosContamComoRecusa() {
        func erro(_ status: Int) -> Error {
            APIError.serverError(message: "x", requestId: "r", statusCode: status)
        }
        #expect(AuthService.exclusaoRecusadaPeloServidor(erro(400)))
        #expect(AuthService.exclusaoRecusadaPeloServidor(erro(403)))
        #expect(AuthService.exclusaoRecusadaPeloServidor(erro(429)))
        #expect(!AuthService.exclusaoRecusadaPeloServidor(erro(404)))
        #expect(!AuthService.exclusaoRecusadaPeloServidor(erro(408)))
        #expect(!AuthService.exclusaoRecusadaPeloServidor(erro(500)))
        #expect(!AuthService.exclusaoRecusadaPeloServidor(URLError(.timedOut)))
        #expect(!AuthService.exclusaoRecusadaPeloServidor(APIError.chaveIndisponivel))
    }
}
