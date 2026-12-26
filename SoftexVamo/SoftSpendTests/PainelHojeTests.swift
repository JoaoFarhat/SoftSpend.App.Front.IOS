import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// `Compartilhado/PainelHoje.swift` + `Services/PainelHojeApp.swift`: o app
/// grava o resumo "quanto posso gastar hoje" num `UserDefaults` do App Group
/// e o widget o lê de lá (o banco SwiftData fica fora do grupo). Os testes
/// usam um `UserDefaults(suiteName:)` próprio e um calendário gregoriano de
/// fuso fixo, para não dependerem do fuso do CI.
/// `.serialized`: o `atualizar` dispara o `PainelHojeApp.recarregarWidget`,
/// estado global do app (o `WidgetCenter` em produção).
@Suite(.serialized)
@MainActor
struct PainelHojeTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let container: ModelContainer
    let ctx: ModelContext
    let fila: ComprasAguardandoViagem
    let cartoes: CartoesApplePay
    let defaults: UserDefaults
    let userId = "u1"

    private enum ErroLeitura: Error { case falhou }

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self, UserModel.self,
                 CartaoOpenFinance.self, FaturaCartao.self, TransacaoCartao.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        let dir = FileManager.default.temporaryDirectory
        fila = ComprasAguardandoViagem(
            arquivo: dir.appendingPathComponent("fila-\(UUID().uuidString).json"))
        cartoes = CartoesApplePay(
            arquivo: dir.appendingPathComponent("cartoes-\(UUID().uuidString).json"))
        defaults = try #require(
            UserDefaults(suiteName: "PainelHojeTests-\(UUID().uuidString)"))
    }

    // MARK: Apoio

    func d(_ s: String, _ hora: Int = 10, _ min: Int = 0) -> Date {
        let p = s.split(separator: "/").map { Int($0)! }
        return cal.date(from: DateComponents(year: 2026, month: p[1], day: p[0],
                                             hour: hora, minute: min))!
    }

    /// Viagem de 3 dias (10–12/07/2026), diária 180, do `userId`.
    func viagem(userId: String? = nil) -> CicloSoftex {
        let c = CicloSoftex(userId: userId ?? self.userId, valor_total: 540,
                            gasto_total: 0, periodo: "10/07 - 12/07",
                            diaria: 180, titulo: "Cuiabá, MT")
        ctx.insert(c)
        for n in 10...12 {
            let dia = DiaSoftex(data: d("\(n)/07"), fuso: cal.timeZone, saldo: 180)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }

    /// Viagem com dias contínuos dentro do mesmo mês, para montar pares de
    /// viagens encadeadas sem depender do caso fixo de Cuiabá.
    func viagem(titulo: String, de inicio: Int, ate fim: Int, mes: Int = 7,
                diaria: Decimal = 180) -> CicloSoftex {
        let total = diaria * Decimal(fim - inicio + 1)
        let c = CicloSoftex(
            userId: userId, valor_total: total, gasto_total: 0,
            periodo: String(format: "%02d/%02d - %02d/%02d", inicio, mes, fim, mes),
            diaria: diaria, titulo: titulo
        )
        ctx.insert(c)
        for n in inicio...fim {
            let dia = DiaSoftex(data: d("\(n)/\(mes)"), fuso: cal.timeZone, saldo: diaria)
            ctx.insert(dia)
            dia.ciclo = c
        }
        return c
    }

    func diaDo(_ c: CicloSoftex, _ n: Int) -> DiaSoftex {
        c.dias!.first { $0.diaCivil.dia == n }!
    }

    @discardableResult
    func gasto(_ valor: String, em dia: DiaSoftex, deletado: Bool = false) -> GastosDia {
        let g = GastosDia(valor: Decimal(string: valor)!, titulo: "x",
                          categoria: .ALIMENTACAO, dia: dia)
        ctx.insert(g)
        if deletado { g.deletadoEm = d("11/07", 20) }
        return g
    }

    func montar(_ ciclos: [CicloSoftex], userId: String? = nil,
                hoje: String = "11/07") -> PainelHoje? {
        PainelHojeApp.montar(ciclos: ciclos, userId: userId ?? self.userId,
                             hoje: d(hoje), calendario: cal)
    }

    // MARK: situacao

    /// Viagem de 3 dias, diária 180 e R$ 96 gastos hoje (2º dia):
    /// `.durante(livre: 84, gasto: 96, dia: 2, de: 3)`.
    @Test func duranteComLivreEGastoDoDia() throws {
        let c = viagem()
        gasto("96", em: diaDo(c, 11))

        let painel = try #require(montar([c]))
        #expect(painel.versao == 1)
        #expect(painel.userId == userId && painel.cicloId == c.id)
        #expect(painel.cidade == "Cuiabá, MT" && painel.diaria == 180)
        #expect(painel.dias.map(\.data) == ["2026-07-10", "2026-07-11", "2026-07-12"])
        #expect(painel.dias[1].gasto == 96)

        #expect(painel.situacao(em: d("11/07"), calendario: cal)
            == .durante(livre: 84, gasto: 96, dia: 2, de: 3))
    }

    /// Regra 7 da divisão: em viagem com grupo o painel grava a parte de
    /// "eu" no dia (R$ 200 ÷ 4 = R$ 50), porque ele sai do `ResumoViagem`.
    @Test func viagemComGrupoGravaSuaParteNoDia() throws {
        let c = viagem()
        c.definirParticipantes([
            Participante(id: "ana", nome: "Ana"),
            Participante(id: "beto", nome: "Beto"),
            Participante(id: "caio", nome: "Caio"),
        ])
        let jantar = gasto("200", em: diaDo(c, 11))
        jantar.divisaoJSON = JSONLivre.texto(de: DivisaoDoGasto(
            pagoPor: "ana", modo: .igual,
            entre: ["eu", "ana", "beto", "caio"], partes: nil
        ))

        let painel = try #require(montar([c]))
        #expect(painel.dias[1].gasto == 50)
        #expect(painel.situacao(em: d("11/07"), calendario: cal)
            == .durante(livre: 130, gasto: 50, dia: 2, de: 3))
    }

    /// Gasto com `deletadoEm` não entra no dia (e dia com `deletadoEm` sai
    /// do resumo — o intervalo encolhe).
    @Test func apagadosNaoContam() throws {
        let c = viagem()
        gasto("96", em: diaDo(c, 11), deletado: true)
        gasto("12", em: diaDo(c, 11))

        let painel = try #require(montar([c]))
        #expect(painel.dias[1].gasto == 12)
        #expect(painel.situacao(em: d("11/07"), calendario: cal)
            == .durante(livre: 168, gasto: 12, dia: 2, de: 3))
    }

    @Test func diaApagadoEncolheAViagem() throws {
        let c = viagem()
        diaDo(c, 10).deletadoEm = d("11/07")

        let painel = try #require(montar([c]))
        #expect(painel.dias.map(\.data) == ["2026-07-11", "2026-07-12"])
        #expect(painel.situacao(em: d("11/07"), calendario: cal)
            == .durante(livre: 180, gasto: 0, dia: 1, de: 2))
    }

    /// Passar da diária deixa o `livre` negativo — o widget mostra quanto estourou.
    @Test func livreNegativoQuandoPassaDaDiaria() throws {
        let c = viagem()
        gasto("200", em: diaDo(c, 11))

        let painel = try #require(montar([c]))
        #expect(painel.situacao(em: d("11/07"), calendario: cal)
            == .durante(livre: -20, gasto: 200, dia: 2, de: 3))
    }

    /// O mesmo resumo gravado, relido depois da meia-noite, dá o dia
    /// seguinte com gasto 0 — o widget não precisa de regravação na virada.
    @Test func depoisDaMeiaNoiteDiaSeguinteComGastoZero() throws {
        let c = viagem()
        gasto("96", em: diaDo(c, 11))

        let painel = try #require(montar([c]))
        #expect(painel.situacao(em: d("11/07", 23, 59), calendario: cal)
            == .durante(livre: 84, gasto: 96, dia: 2, de: 3))
        #expect(painel.situacao(em: d("12/07", 0, 1), calendario: cal)
            == .durante(livre: 180, gasto: 0, dia: 3, de: 3))
    }

    @Test func antesDoPrimeiroDia() throws {
        let painel = try #require(montar([viagem()]))
        #expect(painel.situacao(em: d("09/07"), calendario: cal) == .antes(diasFaltando: 1))
        #expect(painel.situacao(em: d("08/07"), calendario: cal) == .antes(diasFaltando: 2))
    }

    @Test func depoisDoUltimoDiaEncerrada() throws {
        let painel = try #require(montar([viagem()]))
        #expect(painel.situacao(em: d("13/07"), calendario: cal) == .encerrada)
        #expect(painel.situacao(em: d("01/08"), calendario: cal) == .encerrada)
    }

    // MARK: vigente e próxima viagem

    /// A termina em 10/07 e B começa em 11/07. À 00:01 de 11/07, sem o app
    /// regravar nada, o painel vigente é o de B e já conta o primeiro dia dela.
    @Test func vigenteDepoisDoFimPassaParaAProxima() throws {
        let a = viagem(titulo: "Cuiabá, MT", de: 8, ate: 10, diaria: 180)
        let b = viagem(titulo: "Belém, PA", de: 11, ate: 13, diaria: 220)

        let painel = try #require(montar([a, b], hoje: "10/07"))
        #expect(painel.cicloId == a.id)
        let proxima = try #require(painel.proxima)
        #expect(proxima.cicloId == b.id)
        #expect(painel.vigente(em: d("10/07", 23, 59), calendario: cal).cicloId == a.id)

        let momento = d("11/07", 0, 1)
        let vigente = painel.vigente(em: momento, calendario: cal)
        #expect(vigente.cicloId == b.id)
        #expect(vigente.diaria == 220)
        #expect(vigente.situacao(em: momento, calendario: cal)
            == .durante(livre: 220, gasto: 0, dia: 1, de: 3))
    }

    /// Sem `proxima` guardada, passar do último dia continua encerrada na atual.
    @Test func vigenteSemProximaContinuaEncerradaDepoisDoFim() throws {
        let a = viagem()
        let painel = try #require(montar([a]))
        #expect(painel.proxima == nil)

        let vigente = painel.vigente(em: d("13/07", 0, 1), calendario: cal)
        #expect(vigente.cicloId == a.id)
        #expect(vigente.situacao(em: d("13/07", 0, 1), calendario: cal) == .encerrada)
    }

    /// Entre duas candidatas entra a que começa primeiro; começar exatamente
    /// 2 dias depois do fim da atual ainda está dentro do limite.
    @Test func proximaEhAMaisProximaEAteDoisDiasDepoisDoFim() throws {
        let a = viagem(titulo: "Cuiabá, MT", de: 10, ate: 12, diaria: 180)
        let perto = viagem(titulo: "Belém, PA", de: 13, ate: 14, diaria: 220)
        let noLimite = viagem(titulo: "Manaus, AM", de: 14, ate: 15, diaria: 240)

        let painel = try #require(montar([noLimite, a, perto], hoje: "12/07"))
        #expect(painel.proxima?.cicloId == perto.id)

        let soNoLimite = try #require(montar([a, noLimite], hoje: "12/07"))
        #expect(soNoLimite.proxima?.cicloId == noLimite.id)
    }

    /// B começando em D+5 não entra no resumo de A.
    @Test func proximaComecandoMaisDeDoisDiasDepoisNaoEntra() throws {
        let a = viagem(titulo: "Cuiabá, MT", de: 10, ate: 12, diaria: 180)
        let b = viagem(titulo: "Belém, PA", de: 17, ate: 19, diaria: 220)

        let painel = try #require(montar([a, b], hoje: "12/07"))
        #expect(painel.cicloId == a.id)
        #expect(painel.proxima == nil)
    }

    /// A próxima tem a mesma exigência da atual: viva e do usuário do painel.
    @Test func proximaApagadaOuDeOutroUsuarioNaoEntra() throws {
        let a = viagem(titulo: "Cuiabá, MT", de: 10, ate: 12, diaria: 180)
        let apagada = viagem(titulo: "Manaus, AM", de: 13, ate: 15, diaria: 220)
        apagada.deletadoEm = d("12/07", 20)
        let deOutro = viagem(titulo: "Belém, PA", de: 13, ate: 15, diaria: 220)
        deOutro.userId = "u2"

        let painel = try #require(montar([a, apagada, deOutro], hoje: "12/07"))
        #expect(painel.proxima == nil)
    }

    /// Sem resumo (ou viagem sem dias), o widget mostra "sem viagem"; viagem
    /// de outro usuário não entra no painel.
    @Test func semViagemEDeOutroUsuario() {
        #expect(montar([]) == nil)
        #expect(montar([viagem(userId: "u2")]) == nil)
        let vazio = PainelHoje(userId: "u1", cicloId: UUID(), cidade: "", diaria: 0, dias: [])
        #expect(vazio.situacao(em: d("11/07"), calendario: cal) == .semViagem)
    }

    // MARK: Gravação no App Group

    /// `userId` vazio não grava nada (montar devolve nil e a chave fica vazia).
    @Test func userIdVazioNaoGrava() {
        let c = viagem()
        #expect(montar([c], userId: "") == nil)
        PainelHojeApp.atualizar(ciclos: [c], userId: "", hoje: d("11/07"),
                                defaults: defaults, calendario: cal)
        #expect(PainelHoje.ler(de: defaults) == nil)
    }

    /// `gravar` devolve `true` na primeira gravação e `false` ao regravar o
    /// mesmo resumo — é o sinal de "mudou" que dispara a recarga do widget.
    @Test func gravarDevolveTrueSoNaMudanca() throws {
        let painel = try #require(montar([viagem()]))
        #expect(PainelHoje.gravar(painel, em: defaults) == true)
        #expect(PainelHoje.gravar(painel, em: defaults) == false)
    }

    /// O que `gravar` escreve é o que `ler` devolve — o widget lê o mesmo
    /// resumo que o app gravou.
    @Test func lerDevolveOResumoGravado() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)
        #expect(PainelHoje.ler(de: defaults) == painel)
    }

    /// `atualizar` devolve `true` quando o resumo muda e `false` na
    /// repetição — a recarga do widget é a consequência desse retorno.
    /// Não conta chamadas no `recarregarWidget` (global) porque suítes de
    /// outros arquivos chamam `atualizar` em paralelo pelos caminhos do
    /// `CiclosViewModel` e inflariam a contagem.
    @Test func atualizarDevolveTrueNaMudanca() throws {
        #expect(PainelHojeApp.atualizar(ciclos: [viagem()], userId: userId,
                                      hoje: d("11/07"), defaults: defaults,
                                      calendario: cal) == true)
    }

    @Test func atualizarMesmoResumoDevolveFalse() throws {
        let c = viagem()
        let painel = try #require(montar([c]))
        PainelHojeApp.atualizar(ciclos: [c], userId: userId, hoje: d("11/07"),
                                defaults: defaults, calendario: cal)
        #expect(PainelHojeApp.atualizar(ciclos: [c], userId: userId, hoje: d("11/07"),
                                      defaults: defaults, calendario: cal) == false)
        #expect(PainelHoje.ler(de: defaults) == painel)
    }

    /// O caminho do `scenePhase == .background` lê as viagens do banco —
    /// `allCiclos` pode estar vazia ou ter só a primeira página.
    @Test func atualizarPeloContextoLeAsViagensDoBanco() throws {
        let c = viagem()
        gasto("96", em: diaDo(c, 11))
        try ctx.save()

        #expect(PainelHojeApp.atualizar(contexto: ctx, userId: userId,
                                        hoje: d("11/07"), defaults: defaults,
                                        calendario: cal) == true)
        #expect(PainelHoje.ler(de: defaults) == montar([c]))
    }

    /// Erro do banco não é "sem viagem": o resumo gravado fica como estava,
    /// nada é apagado e o retorno `false` não dispara recarga do widget.
    @Test func buscaQueLancaMantemOResumoEDevolveFalse() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)

        let mudou = PainelHojeApp.atualizar(
            contexto: ctx, userId: userId, hoje: d("11/07"), defaults: defaults,
            calendario: cal,
            buscarCiclos: { (_: String, _: ModelContext) throws -> [CicloSoftex] in
                throw ErroLeitura.falhou
            }
        )

        #expect(mudou == false)
        #expect(PainelHoje.ler(de: defaults) == painel)
    }

    /// Uma leitura boa e vazia é mesmo "sem viagem": segue apagando o resumo.
    @Test func buscaBoaEVaziaSegueApagandoOResumo() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)

        let mudou = PainelHojeApp.atualizar(
            contexto: ctx, userId: userId, hoje: d("11/07"), defaults: defaults,
            calendario: cal,
            buscarCiclos: { _, _ in [] }
        )

        #expect(mudou == true)
        #expect(PainelHoje.ler(de: defaults) == nil)
    }

    // MARK: Banco só em memória

    /// Sem espaço no iPhone o banco abre só em memória e vazio: essa lista
    /// vazia não é "sem viagem". O resumo bom fica gravado e o retorno
    /// `false` não recarrega o widget.
    @Test func bancoSoEmMemoriaMantemOResumoEDevolveFalse() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)

        let mudou = PainelHojeApp.atualizar(
            ciclos: [], userId: userId, hoje: d("11/07"), defaults: defaults,
            calendario: cal, soEmMemoria: true
        )

        #expect(mudou == false)
        #expect(PainelHoje.ler(de: defaults) == painel)
    }

    /// O caminho do `scenePhase == .background` também sai antes de ler o
    /// banco em memória — a leitura vazia não pode apagar o resumo bom.
    @Test func bancoSoEmMemoriaPeloContextoNemLeAsViagens() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)
        var leituras = 0

        let mudou = PainelHojeApp.atualizar(
            contexto: ctx, userId: userId, hoje: d("11/07"), defaults: defaults,
            calendario: cal, soEmMemoria: true,
            buscarCiclos: { _, _ in
                leituras += 1
                return []
            }
        )

        #expect(mudou == false)
        #expect(leituras == 0)
        #expect(PainelHoje.ler(de: defaults) == painel)
    }

    /// Com "Bloquear o app" ligado o resumo sai mesmo com o banco só em
    /// memória: esconder os valores não depende de ler viagem nenhuma.
    @Test func bloqueioLigadoApagaOResumoMesmoComBancoSoEmMemoria() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)
        PainelHoje.gravarBloqueioAtivo(true, em: defaults)

        let mudou = PainelHojeApp.atualizar(
            ciclos: [], userId: userId, hoje: d("11/07"), defaults: defaults,
            calendario: cal, soEmMemoria: true
        )

        #expect(mudou == true)
        #expect(PainelHoje.ler(de: defaults) == nil)
    }

    /// O mesmo vale no caminho do contexto: o bloqueio é conferido antes da
    /// saída por banco em memória.
    @Test func bloqueioLigadoApagaOResumoPeloContextoMesmoComBancoSoEmMemoria() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)
        PainelHoje.gravarBloqueioAtivo(true, em: defaults)
        var leituras = 0

        let mudou = PainelHojeApp.atualizar(
            contexto: ctx, userId: userId, hoje: d("11/07"), defaults: defaults,
            calendario: cal, soEmMemoria: true,
            buscarCiclos: { _, _ in
                leituras += 1
                return []
            }
        )

        #expect(mudou == true)
        #expect(leituras == 0)
        #expect(PainelHoje.ler(de: defaults) == nil)
    }

    /// `soEmMemoria: false` mantém o comportamento de antes: uma lista lida
    /// e vazia apaga o resumo.
    @Test func bancoEmDiscoListaVaziaApagaOResumoComoAntes() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)

        let mudou = PainelHojeApp.atualizar(
            ciclos: [], userId: userId, hoje: d("11/07"), defaults: defaults,
            calendario: cal, soEmMemoria: false
        )

        #expect(mudou == true)
        #expect(PainelHoje.ler(de: defaults) == nil)
    }

    /// Logout/exclusão: apagar devolve `true` quando havia resumo e tira a
    /// chave para o widget não mostrar os gastos da conta que saiu.
    @Test func apagarTiraOResumoEAvisaMudanca() throws {
        let painel = try #require(montar([viagem()]))
        PainelHoje.gravar(painel, em: defaults)

        #expect(PainelHojeApp.apagar(defaults: defaults) == true)
        #expect(PainelHoje.ler(de: defaults) == nil)
        #expect(PainelHojeApp.apagar(defaults: defaults) == false)
    }

    /// Exclusão de conta: a limpeza local também tira o resumo do App Group.
    @Test func apagarDadosLocaisLimpaAChave() throws {
        // Pasta que não existe: sem relatório nem quarentena para apagar.
        let pastaVazia = FileManager.default.temporaryDirectory
            .appendingPathComponent("vazia-\(UUID().uuidString)", isDirectory: true)
        let c = viagem()
        let painel = try #require(montar([c]))
        PainelHoje.gravar(painel, em: defaults)
        #expect(PainelHoje.ler(de: defaults) != nil)

        try ApagarDadosLocais.apagar(userId: userId, contexto: ctx,
                                     fila: fila, cartoes: cartoes, defaults: defaults,
                                     pastaTemporaria: pastaVazia, pastaDoBanco: pastaVazia)
        #expect(PainelHoje.ler(de: defaults) == nil)
    }

    /// O JSON volta igual: o que o app grava é o que o widget decodifica.
    @Test func jsonVoltaIgual() throws {
        let painel = PainelHoje(
            userId: "u1", cicloId: UUID(), cidade: "Cuiabá, MT",
            diaria: Decimal(string: "180.5")!,
            dias: [DiaPainel(data: "2026-07-10", gasto: Decimal(string: "12.5")!),
                   DiaPainel(data: "2026-07-11", gasto: 0)],
            proxima: ViagemPainel(
                cicloId: UUID(), cidade: "Belém, PA",
                diaria: Decimal(string: "220.5")!,
                dias: [DiaPainel(data: "2026-07-12", gasto: 0),
                       DiaPainel(data: "2026-07-13", gasto: Decimal(string: "30.5")!)]
            )
        )
        let dados = try JSONEncoder().encode(painel)
        #expect(try JSONDecoder().decode(PainelHoje.self, from: dados) == painel)

        PainelHoje.gravar(painel, em: defaults)
        #expect(PainelHoje.ler(de: defaults) == painel)
    }

    /// O formato antigo não tinha `proxima`: a chave ausente lê como `nil`,
    /// sem subir a `versao` e sem tornar o resumo ilegível.
    @Test func jsonAntigoSemProximaLeComoNil() throws {
        let json = """
        {"versao":1,"userId":"u1","cicloId":"3F7C0E1A-0000-4000-8000-000000000001","cidade":"Cuiabá, MT","diaria":180,"dias":[{"data":"2026-07-10","gasto":0}]}
        """
        defaults.set(Data(json.utf8), forKey: PainelHoje.chave)

        let lido = try #require(PainelHoje.ler(de: defaults))
        #expect(lido.versao == 1)
        #expect(lido.cidade == "Cuiabá, MT")
        #expect(lido.diaria == 180)
        #expect(lido.proxima == nil)
    }
}
