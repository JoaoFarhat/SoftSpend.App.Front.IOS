import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Espera o portão sem transformar um teste reprovado em teste travado.
private func portaoChegou(_ portao: Portao, tentativas: Int = 200) async -> Bool {
    for _ in 0..<tentativas {
        let chegou = await portao.jaChegou
        if chegou { return true }
        do {
            try await Task.sleep(nanoseconds: 10_000_000)
        } catch {
            return false
        }
    }
    return await portao.jaChegou
}

// Em série com as outras suítes do usuário global: ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// T5 de `docs/revisao-sync-offline-ios.md` (R5): o que foi apagado em outro
/// aparelho some deste quando a lista do servidor vem completa. Nunca sai item
/// com alteração local (`pending`/`failed`/`deletadoEm`) nem com lista incompleta;
/// a exceção é a falha pelo 404 do PUT que a lista completa confirma.
@MainActor
struct ExclusaoNoServidorTests {
    let container: ModelContainer
    let ctx: ModelContext
    let userId: String

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    // MARK: Apoio

    func ciclo(_ backendId: Int?, status: SyncStatus = .synced) -> CicloSoftex {
        let c = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Viagem \(backendId ?? 0)", dias: []
        )
        c.backendId = backendId
        c.syncStatus = status
        ctx.insert(c)
        return c
    }

    func dia(_ backendId: Int, em c: CicloSoftex, offset: Int = 0) -> DiaSoftex {
        let data = Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: .now))!
        let d = DiaSoftex(data: data, saldo: 100)
        d.backendId = backendId
        d.syncStatus = .synced
        ctx.insert(d)
        d.ciclo = c
        return d
    }

    @discardableResult
    func gasto(_ backendId: Int?, em d: DiaSoftex, status: SyncStatus = .synced) -> GastosDia {
        let g = GastosDia(valor: 10, titulo: "Gasto \(backendId ?? 0)", categoria: .ALIMENTACAO, dia: d)
        g.backendId = backendId
        g.syncStatus = status
        ctx.insert(g)
        return g
    }

    func respostaGasto(_ id: Int, dia: Int) -> GastosDiaResponse {
        GastosDiaResponse(
            id: id, clientId: nil, dia_id: dia, valor: 10, titulo: "Gasto \(id)",
            categoria: .ALIMENTACAO, comprovante_url: nil,
            openFinanceStatus: nil, openFinanceMatch: nil
        )
    }

    /// O dia do servidor, no formato da resposta de `GET /dias`.
    func diaDoServidor(_ d: DiaSoftex, gastos: [Int] = []) -> DiaSoftex {
        DiaSoftex(from: DiaSoftexResponse(
            id: d.backendId, clientId: d.clientId, data: d.diaCivil.meiaNoiteUTC,
            dataLocal: d.diaCivil.texto, saldo: d.saldo,
            gastos: gastos.map { respostaGasto($0, dia: d.backendId ?? 0) }
        ))
    }

    /// Um ciclo como vem de `fetchCicloResumo`.
    func cicloDoServidor(_ backendId: Int) -> CicloSoftex {
        let c = CicloSoftex(
            userId: userId, valor_total: 300, gasto_total: 0,
            periodo: "01/09 - 03/09", diaria: 100, titulo: "Viagem \(backendId)", dias: []
        )
        c.backendId = backendId
        c.syncStatus = .synced
        return c
    }

    func viewModel(aberto c: CicloSoftex) -> CiclosViewModel {
        var envios = 0
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx
        vm.allCiclos = [c]
        vm.atualCiclo = c
        return vm
    }

    func idsDeGastos() throws -> Set<UUID> { Set(try ctx.fetch(FetchDescriptor<GastosDia>()).map(\.id)) }
    func idsDeDias() throws -> Set<UUID> { Set(try ctx.fetch(FetchDescriptor<DiaSoftex>()).map(\.id)) }
    func idsDeCiclos() throws -> Set<UUID> { Set(try ctx.fetch(FetchDescriptor<CicloSoftex>()).map(\.id)) }

    // MARK: Gastos

    /// Gasto sincronizado que não veio na lista completa do dia foi apagado em
    /// outro aparelho: sai daqui. O que veio fica.
    @Test func gastoApagadoNoServidorSome() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let apagado = gasto(5, em: d).id
        let mantido = gasto(6, em: d).id
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in [self.diaDoServidor(d, gastos: [6])] }

        let ids = try idsDeGastos()
        #expect(!ids.contains(apagado))
        #expect(ids.contains(mantido))
        #expect(try idsDeDias().contains(d.id))
    }

    /// O gasto `.failed` pelo 404 do PUT que não veio na lista completa foi
    /// apagado no servidor de verdade: sai do aparelho e o valor dele sai do
    /// `gasto_total` local. O gasto sincronizado que veio na lista fica.
    @Test func gastoComFalhaDeNaoEncontradoAusenteSaiEDescontaDoTotal() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let falhou = gasto(5, em: d, status: .failed)
        falhou.syncError = PoliticaDeReenvio.erroGastoNaoEncontrado
        let mantido = gasto(6, em: d).id
        c.gasto_total = 20
        try ctx.save()
        let idFalhou = falhou.id

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in [self.diaDoServidor(d, gastos: [6])] }

        let ids = try idsDeGastos()
        #expect(!ids.contains(idFalhou))
        #expect(ids.contains(mantido))
        #expect(c.gasto_total == 10)
    }

    /// O caso do PUT para um dia apagado: o gasto continua no servidor no dia
    /// antigo e veio na lista completa. Mesmo com o marcador, ele nunca sai.
    @Test func gastoComFalhaDeNaoEncontradoQueVeioNaListaFica() async throws {
        let c = ciclo(7)
        let diaAntigo = dia(50, em: c)
        let diaDestinoApagado = dia(51, em: c, offset: 1)
        let g = gasto(5, em: diaDestinoApagado, status: .failed)
        g.syncError = PoliticaDeReenvio.erroGastoNaoEncontrado
        c.gasto_total = 10
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in
            [self.diaDoServidor(diaAntigo, gastos: [5])]
        }

        #expect(try idsDeGastos() == [g.id])
        #expect(g.dia?.id == diaDestinoApagado.id)
        #expect(c.gasto_total == 10)
    }

    /// Outra falha (por exemplo 500) não é prova de que o gasto sumiu: mesmo
    /// ausente da lista completa, ele fica no aparelho.
    @Test func gastoComOutraFalhaAusenteFica() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let g = gasto(5, em: d, status: .failed)
        g.syncError = "Erro no servidor"
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in [self.diaDoServidor(d)] }

        #expect(try idsDeGastos() == [g.id])
    }

    /// Editado de novo durante a busca, o gasto sai do estado `.failed` com o
    /// marcador: a alteração nova ainda não foi para o servidor e ele fica.
    @Test func gastoNaoEncontradoEditadoDuranteABuscaFica() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let g = gasto(5, em: d, status: .failed)
        g.syncError = PoliticaDeReenvio.erroGastoNaoEncontrado
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in
            g.syncStatus = .pending
            g.syncError = nil
            return [self.diaDoServidor(d)]
        }

        #expect(try idsDeGastos() == [g.id])
    }

    /// Se a retentativa subiu durante a busca, a fotografia da largada não
    /// autoriza apagar: a resposta pode ter saído do servidor antes do PUT.
    /// O gasto só sai se continuar `.failed` com o mesmo marcador na remoção.
    @Test func gastoNaoEncontradoSincronizadoDuranteABuscaFica() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let g = gasto(5, em: d, status: .failed)
        g.syncError = PoliticaDeReenvio.erroGastoNaoEncontrado
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in
            g.syncStatus = .synced
            g.syncError = nil
            return [self.diaDoServidor(d)]
        }

        #expect(try idsDeGastos() == [g.id])
    }

    /// Lista incompleta não confirma ausência nenhuma: nem o gasto com a falha
    /// pelo 404 do PUT sai.
    @Test func listaDeDiasIncompletaNaoApagaGastoComFalhaDeNaoEncontrado() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let g = gasto(5, em: d, status: .failed)
        g.syncError = PoliticaDeReenvio.erroGastoNaoEncontrado
        c.gasto_total = 10
        try ctx.save()

        let vm = viewModel(aberto: c)
        // Servidor que ignora o `skip`: sempre a mesma página cheia, sem o dia 50.
        await vm.carregarDiasDoServidor(cicloId: 7) { _, limit in
            (0..<limit).map { i in
                let dia = DiaSoftex(data: .now, saldo: 100)
                dia.backendId = 1 + i
                return dia
            }
        }

        #expect(try idsDeGastos() == [g.id])
        #expect(c.gasto_total == 10)
    }

    /// Gasto com edição pendente, com falha comum ou com exclusão pendente nunca sai,
    /// mesmo ausente da lista do servidor; nem o gasto ainda sem `backendId`.
    @Test func gastoComAlteracaoLocalEhPreservado() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let pendente = gasto(5, em: d, status: .pending).id
        let falhou = gasto(6, em: d, status: .failed).id
        let apagandoGasto = gasto(8, em: d)
        apagandoGasto.deletadoEm = .now
        let apagando = apagandoGasto.id
        let nuncaEnviado = gasto(nil, em: d, status: .pending).id
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in [self.diaDoServidor(d)] }

        #expect(try idsDeGastos() == [pendente, falhou, apagando, nuncaEnviado])
    }

    /// Lista de dias incompleta (teto de páginas): nenhum gasto sai.
    @Test func listaDeDiasIncompletaNaoApagaGasto() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let g = gasto(5, em: d).id
        try ctx.save()

        let vm = viewModel(aberto: c)
        // Servidor que ignora o `skip`: sempre a mesma página cheia, sem o dia 50.
        await vm.carregarDiasDoServidor(cicloId: 7) { _, limit in
            (0..<limit).map { i in
                let dia = DiaSoftex(data: .now, saldo: 100)
                dia.backendId = 1 + i
                return dia
            }
        }

        #expect(try idsDeGastos().contains(g))
        #expect(try idsDeDias().contains(d.id))
    }

    /// Falha de rede no meio da busca: nada sai.
    @Test func falhaNaBuscaNaoApagaGasto() async throws {
        let c = ciclo(7)
        let d = dia(50, em: c)
        let g = gasto(5, em: d).id
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in throw URLError(.notConnectedToInternet) }

        #expect(try idsDeGastos().contains(g))
    }

    /// Gasto movido para outro dia no outro aparelho não é tratado como apagado.
    @Test func gastoMovidoParaOutroDiaFica() async throws {
        let c = ciclo(7)
        let d1 = dia(50, em: c)
        let d2 = dia(51, em: c, offset: 1)
        let g = gasto(5, em: d1)
        try ctx.save()

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in
            [self.diaDoServidor(d1), self.diaDoServidor(d2, gastos: [5])]
        }

        #expect(try idsDeGastos() == [g.id])
        #expect(g.dia?.id == d2.id)
    }

    /// Dia apagado no servidor (com os gastos, em cascata lá): sai com os gastos
    /// sincronizados. O dia que tem gasto pendente fica, com o gasto.
    @Test func diaApagadoNoServidorSaiComOsGastos() async throws {
        let c = ciclo(7)
        let apagado = dia(50, em: c)
        let gastoApagado = gasto(5, em: apagado).id
        let comPendente = dia(51, em: c, offset: 1)
        let gastoPendente = gasto(nil, em: comPendente, status: .pending).id
        try ctx.save()
        let idApagado = apagado.id

        let vm = viewModel(aberto: c)
        await vm.carregarDiasDoServidor(cicloId: 7) { _, _ in [] }

        let dias = try idsDeDias()
        let gastos = try idsDeGastos()
        #expect(dias == [comPendente.id])
        #expect(!dias.contains(idApagado))
        #expect(gastos == [gastoPendente])
        #expect(!gastos.contains(gastoApagado))
    }

    // MARK: Ciclos

    /// Com a lista de ciclos lida até o fim, o ciclo sincronizado que não veio
    /// nela sai, com os dias e gastos dele.
    @Test func cicloApagadoNoServidorSome() throws {
        let apagado = ciclo(1)
        let d = dia(50, em: apagado)
        gasto(5, em: d)
        let mantido = ciclo(2)
        try ctx.save()
        let idApagado = apagado.id

        let vm = viewModel(aberto: mantido)
        vm.iniciarLeituraDeCiclos()
        let removidos = try vm.registrarPaginaDeCiclos([cicloDoServidor(2)], antesDe: nil, limit: 5)

        #expect(removidos == [idApagado])
        #expect(try idsDeCiclos() == [mantido.id])
        #expect(try idsDeDias().isEmpty)
        #expect(try idsDeGastos().isEmpty)
        #expect(vm.leituraDeCiclos == nil)
    }

    /// Ciclo pendente, com falha, com exclusão pendente ou com dia/gasto alterado
    /// no aparelho nunca sai.
    @Test func cicloComAlteracaoLocalEhPreservado() throws {
        let pendente = ciclo(1, status: .pending)
        let falhou = ciclo(2, status: .failed)
        let apagando = ciclo(3)
        apagando.deletadoEm = .now
        let comGastoPendente = ciclo(4)
        gasto(nil, em: dia(50, em: comGastoPendente), status: .pending)
        let comDiaPendente = ciclo(5)
        dia(51, em: comDiaPendente).syncStatus = .pending
        try ctx.save()
        let todos = try idsDeCiclos()

        let vm = viewModel(aberto: pendente)
        vm.iniciarLeituraDeCiclos()
        let removidos = try vm.registrarPaginaDeCiclos([], antesDe: nil, limit: 5)

        #expect(removidos.isEmpty)
        #expect(try idsDeCiclos() == todos)
    }

    /// Página cheia (há mais páginas) não apaga nada; nem uma última página que
    /// chega com `antes_de` fora de sequência (outra página ficou sem ler).
    @Test func listaDeCiclosIncompletaNaoApaga() throws {
        let antigo = ciclo(1)
        try ctx.save()

        let vm = viewModel(aberto: antigo)
        vm.iniciarLeituraDeCiclos()
        let primeira = try vm.registrarPaginaDeCiclos((10..<15).map(cicloDoServidor), antesDe: nil, limit: 5)
        #expect(primeira.isEmpty)
        #expect(try idsDeCiclos().contains(antigo.id))

        // A próxima página teria `antes_de` = 10 (menor id da 1ª): a que chega
        // com outro `antes_de` não bate com a leitura em curso e não serve.
        let ultima = try vm.registrarPaginaDeCiclos([cicloDoServidor(5)], antesDe: 15, limit: 5)
        #expect(ultima.isEmpty)
        #expect(try idsDeCiclos().contains(antigo.id))
        #expect(vm.leituraDeCiclos == nil)
    }

    /// Sem leitura iniciada da primeira página, nenhuma página apaga nada.
    @Test func paginaSemLeituraIniciadaNaoApaga() throws {
        let antigo = ciclo(1)
        try ctx.save()

        let vm = viewModel(aberto: antigo)
        let removidos = try vm.registrarPaginaDeCiclos([], antesDe: nil, limit: 5)

        #expect(removidos.isEmpty)
        #expect(try idsDeCiclos().contains(antigo.id))
    }

    /// Lida em várias páginas seguidas até a última: o ciclo ausente de todas sai.
    @Test func cicloApagadoSomeDepoisDeVariasPaginas() throws {
        let apagado = ciclo(1)
        let naSegundaPagina = ciclo(8)
        try ctx.save()
        let idApagado = apagado.id

        let vm = viewModel(aberto: naSegundaPagina)
        vm.iniciarLeituraDeCiclos()
        #expect(try vm.registrarPaginaDeCiclos((10..<15).map(cicloDoServidor), antesDe: nil, limit: 5).isEmpty)
        // `antes_de` = 10: o menor `backendId` da página anterior.
        let removidos = try vm.registrarPaginaDeCiclos([cicloDoServidor(8)], antesDe: 10, limit: 5)

        #expect(removidos == [idApagado])
        let ids = try idsDeCiclos()
        #expect(!ids.contains(idApagado))
        #expect(ids.contains(naSegundaPagina.id))
        #expect(ids.count == 6)
    }

    /// Página seguinte pedida com o `antes_de` certo (menor `backendId` da
    /// anterior) continua a leitura: só sai a viagem ausente de todas as
    /// páginas. Página com `antes_de` que não bate invalida e nada é apagado.
    @Test func paginaSeguinteComAntesDe() throws {
        let apagado = ciclo(1)
        let daPrimeiraPagina = ciclo(12)
        let daSegundaPagina = ciclo(6)
        try ctx.save()
        let idApagado = apagado.id

        let vm = viewModel(aberto: daPrimeiraPagina)
        vm.iniciarLeituraDeCiclos()
        #expect(try vm.registrarPaginaDeCiclos((10..<15).map(cicloDoServidor), antesDe: nil, limit: 5).isEmpty)

        // `antes_de` errado (o certo seria 10, o menor id da página 1): a
        // leitura em curso não vale mais e o ciclo ausente continua aqui.
        #expect(try vm.registrarPaginaDeCiclos([cicloDoServidor(6)], antesDe: 9, limit: 5).isEmpty)
        #expect(vm.leituraDeCiclos == nil)
        #expect(try idsDeCiclos().contains(apagado.id))

        // Leitura refeita do zero: 5 viagens na página 1 e a página 2 com o
        // `antes_de` certo e menos de 5 — é a última e só a sumida sai.
        vm.iniciarLeituraDeCiclos()
        #expect(try vm.registrarPaginaDeCiclos((10..<15).map(cicloDoServidor), antesDe: nil, limit: 5).isEmpty)
        let removidos = try vm.registrarPaginaDeCiclos(
            [cicloDoServidor(6), cicloDoServidor(7)], antesDe: 10, limit: 5
        )

        #expect(removidos == [idApagado])
        let ids = try idsDeCiclos()
        #expect(!ids.contains(idApagado))
        #expect(ids.contains(daPrimeiraPagina.id))
        #expect(ids.contains(daSegundaPagina.id))
    }

    /// Ciclo que o sync enviou DURANTE a leitura não era candidato e fica.
    @Test func cicloSincronizadoDuranteALeituraFica() throws {
        let novo = ciclo(nil, status: .pending)
        try ctx.save()

        let vm = viewModel(aberto: novo)
        vm.iniciarLeituraDeCiclos()
        novo.backendId = 99
        novo.syncStatus = .synced
        let removidos = try vm.registrarPaginaDeCiclos([], antesDe: nil, limit: 5)

        #expect(removidos.isEmpty)
        #expect(try idsDeCiclos().contains(novo.id))
    }

    // MARK: Cursor da lista de viagens

    /// `loadMoreCiclos` pede a página seguinte com `antes_de` = menor
    /// `backendId` da página anterior. Só `registrarPaginaDeCiclos` era
    /// testado: um erro na passagem do cursor deixaria a leitura com buraco
    /// (e nada poderia ser apagado com segurança) sem nenhum teste notar.
    @Test func proximaPaginaPedeMenorIdDaAnterior() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let api = FakeListasAPI(paginas: [
            (11...15).map(cicloDoServidor),
            (6...10).map(cicloDoServidor),
        ])
        // `estaConectado: { true }`: sem ele, um CI rodando sem rede faria o
        // teste cair no ramo offline e nunca chamar a API falsa.
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        vm.loadMoreCiclos()
        await vm.loadCiclosTask?.value
        vm.loadMoreCiclos()
        await vm.loadCiclosTask?.value

        // 1ª página sem cursor; a 2ª e a 3ª com o menor id da página anterior
        // (11 na página 1, 6 na página 2). A 3ª veio vazia: sem mais páginas.
        #expect(api.antesDeChamados == [nil, 11, 6])
        #expect(api.limitChamados == [5, 5, 5])
        #expect(try idsDeCiclos().count == 10)
    }

    /// Conectividade mutável lida pelo fechamento `estaConectado` do
    /// `CiclosViewModel`: permite desligar a "rede" no meio do cenário, depois
    /// da 1ª página já ter subido.
    final class CaixaConexao {
        var conectado = true
    }

    /// Sem conexão, `loadMoreCiclos` cai no ramo offline e não chama a rede.
    /// A "rede" é desligada DEPOIS da 1ª página: com o VM nascendo offline,
    /// apagar o `guard estaConectado()` do "carregar mais" não mudaria nada —
    /// a 1ª leitura também não chamaria a API falsa e o teste passaria errado.
    @Test func offlineLoadMoreCiclosNaoChamaARede() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let caixa = CaixaConexao()
        // Página 1 cheia (limit é 5): `hasMorePages == true`, então o
        // `loadMoreCiclos` abaixo passa no guard e só a conectividade o segura.
        let api = FakeListasAPI(paginas: [
            (11...15).map(cicloDoServidor),
            (6...10).map(cicloDoServidor),
        ])
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { caixa.conectado })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        // Os dias da 1ª página chegam numa tarefa à parte: sem esperá-la, a
        // contagem abaixo podia ser tirada no meio e mudar depois.
        await vm.loadMoreDiasTask?.value
        #expect(api.antesDeChamados.count == 1)
        let diasAntes = api.diasBuscados.count

        caixa.conectado = false
        vm.loadMoreCiclos()
        await vm.loadCiclosTask?.value

        #expect(api.antesDeChamados.count == 1)
        #expect(api.diasBuscados.count == diasAntes)
        #expect(!vm.isLoading)
    }

    /// Conectado o tempo todo, `loadMoreCiclos` pede a 2ª página: prova que a
    /// caixa do teste irmão deixa a chamada passar quando `conectado` é true.
    @Test func conectadoLoadMoreCiclosChamaAPaginaSeguinte() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let caixa = CaixaConexao()
        let api = FakeListasAPI(paginas: [
            (11...15).map(cicloDoServidor),
            (6...10).map(cicloDoServidor),
        ])
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { caixa.conectado })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        vm.loadMoreCiclos()
        await vm.loadCiclosTask?.value

        // 1ª página sem cursor; a 2ª com o menor id da página 1 (11).
        #expect(api.antesDeChamados == [nil, 11])
        #expect(!vm.isLoading)
    }

    // MARK: Leitura inicial em paralelo

    /// Período no formato da viagem (`dd/MM - dd/MM`), a `offset` dias de hoje.
    func periodoDeTeste(inicioEm inicioOffset: Int, fimEm fimOffset: Int) -> String {
        func texto(_ offset: Int) -> String {
            let data = Calendar.current.date(byAdding: .day, value: offset, to: .now)!
            let partes = Calendar.current.dateComponents([.day, .month], from: data)
            return String(format: "%02d/%02d", partes.day ?? 1, partes.month ?? 1)
        }
        return "\(texto(inicioOffset)) - \(texto(fimOffset))"
    }

    /// Com uma viagem local já aberta e sincronizada, a lista de viagens e os
    /// dias dela saem juntos: os dois portões recebem a chamada antes de
    /// qualquer resposta ser liberada. Depois da resposta, os dias já
    /// baixados são aproveitados — não há segunda ida ao mesmo endpoint.
    @Test func listaEDiasDaViagemAbertaSaemJuntos() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let aberto = ciclo(7)
        try ctx.save()
        let api = FakeListasAPI(paginas: [[cicloDoServidor(7)]], dias: [])
        let portaoResumo = api.segurar(.resumo)
        let portaoDias = api.segurar(.dias)
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        async let chegadaResumo = portaoChegou(portaoResumo)
        async let chegadaDias = portaoChegou(portaoDias)
        let chegouResumo = await chegadaResumo
        let chegouDias = await chegadaDias
        await portaoResumo.liberar()
        await portaoDias.liberar()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        #expect(chegouResumo)
        #expect(chegouDias)
        #expect(api.antesDeChamados == [nil])
        #expect(api.diasBuscados == [7])
        #expect(vm.atualCiclo.id == aberto.id)
    }

    /// A leitura antecipada da viagem apagada em outro aparelho não entra no
    /// banco: a lista termina primeiro e apaga a viagem; só então a resposta
    /// dos dias é liberada, com um dia novo que viraria órfão se fosse aplicada.
    @Test func viagemApagadaEmOutroAparelhoDescartaDiasAntecipados() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let apagado = ciclo(7)
        let diaLocal = dia(50, em: apagado)
        gasto(5, em: diaLocal)
        try ctx.save()
        let idApagado = apagado.id

        // Dia que existe no servidor da viagem apagada, mas não no aparelho.
        // Se a leitura antecipada fosse aplicada depois do delete da viagem,
        // ele ficaria órfão.
        let diaOrfao = DiaSoftex(data: .now, saldo: 100)
        diaOrfao.backendId = 51
        diaOrfao.syncStatus = .synced
        let api = FakeListasAPI(
            paginas: [[cicloDoServidor(8)]],
            diasPorCiclo: [7: [diaOrfao], 8: []]
        )
        let portaoResumo = api.segurar(.resumo)
        let portaoDias = api.segurar(.dias)
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        async let chegadaResumo = portaoChegou(portaoResumo)
        async let chegadaDias = portaoChegou(portaoDias)
        let chegouResumo = await chegadaResumo
        let chegouDias = await chegadaDias
        #expect(chegouResumo)
        #expect(chegouDias)

        // A lista termina primeiro: a viagem 7 some daqui em cascata. A
        // resposta dos dias da viagem 7 continua segurada até depois disso.
        await portaoResumo.liberar()
        var viagemSumiu = false
        for _ in 0..<100 {
            let ids = try idsDeCiclos()
            if !ids.contains(idApagado) {
                viagemSumiu = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await portaoDias.liberar()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        #expect(viagemSumiu)
        let idsRestantes = try idsDeCiclos()
        #expect(!idsRestantes.contains(idApagado))
        #expect(try idsDeDias().isEmpty)
        #expect(try idsDeGastos().isEmpty)
    }

    /// A fotografia dos candidatos à limpeza vale da largada da busca
    /// antecipada. Um dia que o sync sobe enquanto as duas respostas estão em
    /// voo não estava sincronizado na largada e não pode ser apagado só porque
    /// a resposta dos dias (que saiu antes do envio) não o trouxe.
    @Test func diaSincronizadoDuranteLeituraAntecipadaFica() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let aberto = ciclo(7)
        let novo = DiaSoftex(data: .now, saldo: 100)
        ctx.insert(novo)
        novo.ciclo = aberto
        try ctx.save()

        let api = FakeListasAPI(
            paginas: [[cicloDoServidor(7)]],
            diasPorCiclo: [7: []]
        )
        let portaoResumo = api.segurar(.resumo)
        let portaoDias = api.segurar(.dias)
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        async let chegadaResumo = portaoChegou(portaoResumo)
        async let chegadaDias = portaoChegou(portaoDias)
        let chegouResumo = await chegadaResumo
        let chegouDias = await chegadaDias
        #expect(chegouResumo)
        #expect(chegouDias)

        // Como o SyncActor faria com as duas leituras em voo: o POST do dia
        // termina depois da busca dos dias já ter saído.
        novo.backendId = 555
        novo.syncStatus = .synced

        await portaoResumo.liberar()
        await portaoDias.liberar()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        #expect(try idsDeDias().contains(novo.id))
    }

    /// Falha na 2ª página: a 1ª, já recebida, entra normalmente; como a
    /// lista de dias ficou incompleta, nenhum dia local ausente da resposta
    /// é apagado pela limpeza T5.
    @Test func falhaNaSegundaPaginaDeDiasAplicaOPrimeiroBlocoENaoLimpa() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let aberto = ciclo(7)
        let antigo = dia(999, em: aberto)
        try ctx.save()

        let base = Calendar.current.startOfDay(for: .now)
        let diasServidor = (0..<100).map { indice -> DiaSoftex in
            let dia = DiaSoftex(
                data: Calendar.current.date(byAdding: .day, value: indice, to: base)!,
                saldo: 100
            )
            dia.backendId = 1000 + indice
            dia.syncStatus = .synced
            return dia
        }
        let api = FakeListasAPI(paginas: [[cicloDoServidor(7)]], dias: diasServidor)
        api.falharDias(naChamada: 2)
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        #expect(api.diasBuscados == [7, 7])
        let diasNoBanco = try ctx.fetch(FetchDescriptor<DiaSoftex>())
        #expect(diasNoBanco.filter { ($0.backendId ?? 0) >= 1000 }.count == 100)
        #expect(diasNoBanco.contains { $0.id == antigo.id })
    }

    /// A lista não apaga a viagem 7, mas muda as datas de modo que a 8 vira
    /// a viagem da abertura. Os dias baixados antecipadamente da 7 não podem
    /// entrar; a 8 é lida pelo caminho normal.
    @Test func listaTrocandoViagemAbertaDescartaDiasAntecipadosSemApagarViagem() async throws {
        let usuarioAnterior = AuthService.shared.currentUser
        AuthService.shared.currentUser = UserModel(
            id: userId, nome: "Teste", username: "teste", email: "t@t.com"
        )
        defer { AuthService.shared.currentUser = usuarioAnterior }

        let antiga = ciclo(7)
        antiga.periodo = periodoDeTeste(inicioEm: 0, fimEm: 1)
        let outra = ciclo(8)
        outra.periodo = periodoDeTeste(inicioEm: -10, fimEm: -5)
        try ctx.save()

        let diaDescartado = DiaSoftex(data: .now, saldo: 100)
        diaDescartado.backendId = 51
        diaDescartado.syncStatus = .synced

        let antigaServidor = cicloDoServidor(7)
        let outraServidor = cicloDoServidor(8)
        outraServidor.periodo = periodoDeTeste(inicioEm: -1, fimEm: 1)
        let api = FakeListasAPI(
            paginas: [[antigaServidor, outraServidor]],
            diasPorCiclo: [7: [diaDescartado], 8: []]
        )
        let portaoResumo = api.segurar(.resumo)
        let portaoDias = api.segurar(.dias)
        var envios = 0
        let vm = CiclosViewModel(api: api, estaConectado: { true })
        vm.pedirEnvio = { envios += 1 }
        vm.modelContext = ctx

        vm.fetchCiclosResumo()
        async let chegadaResumo = portaoChegou(portaoResumo)
        async let chegadaDias = portaoChegou(portaoDias)
        #expect(await chegadaResumo)
        #expect(await chegadaDias)

        await portaoResumo.liberar()
        var trocou = false
        for _ in 0..<100 {
            if vm.atualCiclo.backendId == 8 {
                trocou = true
                break
            }
            do { try await Task.sleep(nanoseconds: 10_000_000) } catch { break }
        }
        await portaoDias.liberar()
        await vm.loadCiclosTask?.value
        await vm.loadMoreDiasTask?.value

        #expect(trocou)
        #expect(vm.allCiclos.count == 2)
        #expect(try idsDeDias().isEmpty)
        #expect(api.diasBuscados.first == 7)
        #expect(api.diasBuscados.contains(8))
    }
}

}  // extension UsuarioGlobalTests
