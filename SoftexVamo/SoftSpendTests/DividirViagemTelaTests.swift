import Testing
import Foundation
import SwiftData
@testable import SoftSpend

// Em série com as outras suítes do usuário global (o `CiclosViewModel` casa os
// ciclos pelo usuário logado): ver `UsuarioGlobalTests`.
extension UsuarioGlobalTests {

/// Telas da divisão com banco em memória: o lançamento e a edição do gasto
/// pelo `RascunhoGasto` (viagem sem grupo igual a hoje; "valores" só salva
/// com a soma certa), o "Grupo" da edição da viagem pelo `editCiclo` e a
/// leitura da viagem para a tela "Dividir a viagem".
@MainActor
struct DividirViagemTelaTests {
    let container: ModelContainer
    let userId: String
    let crypto = ComprovanteCrypto(armazem: ArmazemDeChaveFalso())

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        userId = AuthService.shared.currentUser?.id ?? ""
    }

    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    static let grupo = [Participante(id: "ana", nome: "Ana"), Participante(id: "beto", nome: "Beto")]

    struct Local {
        let ctx: ModelContext
        let ciclo: CicloSoftex
        let dia: DiaSoftex
    }

    /// Viagem (já no servidor, `backendId` 10) com um dia, com ou sem grupo.
    func viagem(comGrupo: Bool) throws -> Local {
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(userId: userId, valor_total: 3000, gasto_total: 0,
                                periodo: "01/09 - 03/09", diaria: 1000, titulo: "Praia, SC", dias: [])
        ciclo.backendId = 10
        if comGrupo { ciclo.definirParticipantes(Self.grupo) }
        ctx.insert(ciclo)
        let dia = DiaSoftex(data: Calendar.current.startOfDay(for: .now), saldo: 1000)
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()
        return Local(ctx: ctx, ciclo: ciclo, dia: dia)
    }

    @discardableResult
    func gasto(_ local: Local, _ titulo: String, _ valor: Decimal, divisao: DivisaoDoGasto? = nil,
               dia: DiaSoftex? = nil) throws -> GastosDia {
        let g = GastosDia(valor: valor, titulo: titulo, categoria: .ALIMENTACAO, dia: dia ?? local.dia)
        g.divisaoJSON = JSONLivre.texto(de: divisao)
        local.ctx.insert(g)
        local.ciclo.gasto_total += valor
        try local.ctx.save()
        return g
    }

    func viewModel(_ local: Local) -> CiclosViewModel {
        let vm = CiclosViewModel(estaConectado: { false }, crypto: crypto)
        vm.pedirEnvio = {}
        vm.modelContext = local.ctx
        vm.allCiclos = [local.ciclo]
        vm.atualCiclo = local.ciclo
        return vm
    }

    // MARK: Lançar e editar gasto

    @Test func viagemSemGrupoLancaComoHoje() async throws {
        let local = try viagem(comGrupo: false)
        let r = RascunhoGasto(dia: local.dia)
        // Sem grupo, nada de "Pagou" nem "Dividir entre".
        #expect(r.divisao == nil)
        #expect(r.divisaoIlegivel == false)
        r.titulo = "Almoço"
        r.valorTexto = "55"
        #expect(r.podeSalvar)
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))

        let salvo = try #require(local.dia.gastos.first)
        #expect(salvo.divisaoJSON == nil)
    }

    @Test func viagemSemGrupoEditaSemMexerNaDivisao() async throws {
        let local = try viagem(comGrupo: false)
        let g = try gasto(local, "Almoço", 55)
        let r = RascunhoGasto(editando: g)
        #expect(r.divisao == nil)
        #expect(r.mudancaNaDivisao == .manter)
        r.valorTexto = "60"
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))
        #expect(g.valor == 60)
        #expect(g.divisaoJSON == nil)
    }

    @Test func viagemComGrupoLancaDivididoPorTodos() async throws {
        let local = try viagem(comGrupo: true)
        let r = RascunhoGasto(dia: local.dia)
        let divisao = try #require(r.divisao)
        #expect(divisao.selecionados == ["eu", "ana", "beto"])
        r.titulo = "Jantar"
        r.valorTexto = "90"
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))

        let salvo = try #require(local.dia.gastos.first)
        #expect(salvo.divisao == DivisaoDoGasto(pagoPor: "eu", modo: .igual,
                                                entre: ["eu", "ana", "beto"], partes: nil))
    }

    @Test func valoresSoSalvamComASomaCerta() async throws {
        let local = try viagem(comGrupo: true)
        let r = RascunhoGasto(dia: local.dia)
        r.titulo = "Almoço"
        r.valorTexto = "55"
        r.divisao?.pagoPor = "ana"
        r.divisao?.alternar("beto")
        r.divisao?.trocarModo(.valores, valor: r.valor)
        r.divisao?.editarValor("eu", "30,50")
        r.divisao?.editarValor("ana", "20")

        // A soma (50,50) não bate com os R$ 55: o Salvar fica desligado.
        #expect(r.divisaoConfere == false)
        #expect(r.podeSalvar == false)
        #expect(r.iniciarSalvamento() == false)
        // Mesmo chamado direto, não grava.
        await #expect(throws: ErroDivisaoNaoFecha.self) {
            try await r.salvar(em: viewModel(local))
        }
        #expect(local.dia.gastos.isEmpty)

        r.divisao?.editarValor("ana", "24,50")
        #expect(r.podeSalvar)
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))

        let salvo = try #require(local.dia.gastos.first)
        #expect(salvo.divisao == DivisaoDoGasto(pagoPor: "ana", modo: .valores, entre: ["eu", "ana"],
                                                partes: ["eu": dec("30.5"), "ana": dec("24.5")]))
    }

    @Test func mudarOValorDeUmGastoPorValoresPedeRefazerAsPartes() async throws {
        let local = try viagem(comGrupo: true)
        let guardada = DivisaoDoGasto(pagoPor: "ana", modo: .valores, entre: ["eu", "ana"],
                                      partes: ["eu": dec("30.5"), "ana": dec("24.5")])
        let g = try gasto(local, "Almoço", 55, divisao: guardada)
        let r = RascunhoGasto(editando: g)
        #expect(r.divisao?.divisao(valor: 55) == guardada)
        #expect(r.podeSalvar)

        r.valorTexto = "60"
        #expect(r.podeSalvar == false)
        r.divisao?.editarValor("eu", "35,50")
        #expect(r.podeSalvar)
    }

    @Test func edicaoSemMexerMantemADivisaoComoVeio() async throws {
        let local = try viagem(comGrupo: true)
        let g = try gasto(local, "Jantar", 90,
                          divisao: DivisaoDoGasto(pagoPor: "eu", modo: .igual, entre: ["eu", "ana", "beto"]))
        // Como veio do servidor (texto próprio): a edição só do título não o reescreve.
        let textoGuardado = #"{"entre":["eu","ana","beto"],"modo":"igual","pago_por":"eu"}"#
        g.divisaoJSON = textoGuardado
        let r = RascunhoGasto(editando: g)
        r.titulo = "Jantar na praia"
        #expect(r.mudancaNaDivisao == .manter)
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))
        #expect(g.titulo == "Jantar na praia")
        #expect(g.divisaoJSON == textoGuardado)
    }

    @Test func gastoSoSeuEmViagemComGrupoContinuaSemDivisao() async throws {
        let local = try viagem(comGrupo: true)
        let g = try gasto(local, "Café", 12)
        let r = RascunhoGasto(editando: g)
        let divisao = try #require(r.divisao)
        #expect(divisao.soDoDono)
        #expect(r.mudancaNaDivisao == .manter)

        // Incluir a Ana divide o gasto; voltar a só você tira a divisão.
        r.divisao?.alternar("ana")
        #expect(r.mudancaNaDivisao == .definir(DivisaoDoGasto(pagoPor: "eu", modo: .igual,
                                                              entre: ["eu", "ana"], partes: nil)))
        r.divisao?.alternar("ana")
        #expect(r.mudancaNaDivisao == .manter)
    }

    @Test func divisaoIlegivelNaoApareceENaoEApagada() async throws {
        let local = try viagem(comGrupo: true)
        let g = try gasto(local, "Mercado", 40)
        let estranha = #"{"pago_por":"eu","modo":"porcentagem","entre":["eu"]}"#
        g.divisaoJSON = estranha
        let r = RascunhoGasto(editando: g)
        #expect(r.divisao == nil)
        #expect(r.divisaoIlegivel)
        #expect(r.mudancaNaDivisao == .manter)
        r.valorTexto = "45"
        #expect(r.iniciarSalvamento())
        try await r.salvar(em: viewModel(local))
        #expect(g.divisaoJSON == estranha)
    }

    // MARK: Grupo na edição da viagem

    func editar(_ vm: CiclosViewModel, _ local: Local, participantes: [Participante]?,
                titulo: String? = nil) async throws {
        let portador = CicloSoftex(userId: userId, valor_total: local.ciclo.valor_total,
                                   gasto_total: local.ciclo.gasto_total, periodo: local.ciclo.periodo,
                                   diaria: local.ciclo.diaria, titulo: titulo ?? local.ciclo.titulo, dias: nil)
        try await vm.editCiclo(cicloId: 10, ciclo: portador, participantes: participantes)
    }

    @Test func grupoNovoEntraNaViagemEPedeEnvio() async throws {
        let local = try viagem(comGrupo: false)
        local.ciclo.syncStatus = .synced
        let vm = viewModel(local)
        var grupo = EdicaoGrupo(participantes: local.ciclo.participantes ?? [])
        grupo.novoNome = "Carla"
        grupo.adicionar()
        try await editar(vm, local, participantes: grupo.paraSalvar)

        #expect(local.ciclo.participantes?.map(\.nome) == ["Carla"])
        #expect(local.ciclo.syncStatus == .pending)
    }

    @Test func editarSemMudarOGrupoNaoMexeNele() async throws {
        let local = try viagem(comGrupo: false)
        let vm = viewModel(local)
        try await editar(vm, local, participantes: EdicaoGrupo(participantes: []).paraSalvar)
        // Viagem sem grupo continua sem nada gravado (o PUT não manda a chave).
        #expect(local.ciclo.participantesJSON == nil)
        #expect(local.ciclo.participantesParaEnvio == nil)
    }

    @Test func quemEstaEmGastoNaoSaiDoGrupo() async throws {
        let local = try viagem(comGrupo: true)
        try gasto(local, "Táxi", 30,
                  divisao: DivisaoDoGasto(pagoPor: "beto", modo: .igual, entre: ["eu", "beto"]))
        // Gasto apagado não conta.
        let apagado = try gasto(local, "Sorvete", 10,
                                divisao: DivisaoDoGasto(pagoPor: "ana", modo: .igual, entre: ["ana"]))
        apagado.deletadoEm = .now
        try local.ctx.save()

        #expect(GrupoDaViagem.idsEmGasto(local.ciclo) == ["eu", "beto"])
        let vm = viewModel(local)
        let antes = local.ciclo.participantesJSON
        await #expect(throws: ErroGrupoComGasto.self) {
            try await editar(vm, local, participantes: [Participante(id: "ana", nome: "Ana")])
        }
        #expect(local.ciclo.participantesJSON == antes)

        // A Ana (sem gasto vivo) sai.
        try await editar(vm, local, participantes: [Participante(id: "beto", nome: "Beto")])
        #expect(local.ciclo.participantes == [Participante(id: "beto", nome: "Beto")])
    }

    /// Um gasto vivo cuja divisão esta versão não lê pode citar qualquer
    /// pessoa do grupo. Sem saber quem é, ninguém sai — e o bloqueio acontece
    /// antes de qualquer escrita da edição da viagem.
    @Test func divisaoIlegivelTravaASaidaDeTodosDoGrupoSemGravar() async throws {
        let local = try viagem(comGrupo: true)
        let estranho = try gasto(local, "Mercado", 40)
        estranho.divisaoJSON = #"{"pago_por":"eu","modo":"porcentagem","entre":["eu"]}"#
        try local.ctx.save()
        local.ciclo.syncStatus = .synced

        let ids = GrupoDaViagem.idsEmGasto(local.ciclo)
        #expect(ids == ["eu", "ana", "beto"])
        var edicao = EdicaoGrupo(participantes: Self.grupo, idsEmGasto: ids)
        #expect(edicao.podeTirar("ana") == false)
        #expect(edicao.podeTirar("beto") == false)
        let anaSaiu = edicao.tirar("ana")
        let betoSaiu = edicao.tirar("beto")
        #expect(anaSaiu == false)
        #expect(betoSaiu == false)

        let vm = viewModel(local)
        let participantesAntes = local.ciclo.participantesJSON
        await #expect(throws: ErroGrupoComGasto.self) {
            try await editar(vm, local, participantes: [Participante(id: "beto", nome: "Beto")],
                             titulo: "Serra, SC")
        }
        await #expect(throws: ErroGrupoComGasto.self) {
            try await editar(vm, local, participantes: [Participante(id: "ana", nome: "Ana")],
                             titulo: "Serra, SC")
        }

        #expect(local.ciclo.participantesJSON == participantesAntes)
        #expect(local.ciclo.titulo == "Praia, SC")
        #expect(local.ciclo.syncStatus == .synced)
    }

    /// O gasto apagado já não conta para o acerto nem para o servidor; a
    /// divisão ilegível nele não pode travar o grupo.
    @Test func divisaoIlegivelEmGastoApagadoNaoTravaOGrupo() async throws {
        let local = try viagem(comGrupo: true)
        let apagado = try gasto(local, "Mercado", 40)
        apagado.divisaoJSON = #"{"pago_por":"eu","modo":"porcentagem","entre":["eu"]}"#
        apagado.deletadoEm = .now
        try local.ctx.save()

        #expect(GrupoDaViagem.idsEmGasto(local.ciclo).isEmpty)
        try await editar(viewModel(local), local, participantes: [Participante(id: "beto", nome: "Beto")])
        #expect(local.ciclo.participantes == [Participante(id: "beto", nome: "Beto")])
    }

    // MARK: Leitura para "Dividir a viagem"

    @Test func telaLeSoGastosVivosEMarcaDivisaoIlegivel() throws {
        let local = try viagem(comGrupo: true)
        try gasto(local, "Jantar", 90,
                  divisao: DivisaoDoGasto(pagoPor: "eu", modo: .igual, entre: ["eu", "ana", "beto"]))
        let apagado = try gasto(local, "Hotel", 500,
                                divisao: DivisaoDoGasto(pagoPor: "ana", modo: .igual, entre: ["eu", "ana"]))
        apagado.deletadoEm = .now
        let estranho = try gasto(local, "Mercado", 40)
        estranho.divisaoJSON = #"{"pago_por":"eu","modo":"porcentagem","entre":["eu"]}"#
        // Dia apagado leva os gastos dele junto.
        let outroDia = DiaSoftex(data: Calendar.current.date(byAdding: .day, value: 1,
                                                             to: Calendar.current.startOfDay(for: .now))!,
                                 saldo: 1000)
        local.ctx.insert(outroDia)
        outroDia.ciclo = local.ciclo
        outroDia.deletadoEm = .now
        try gasto(local, "Passeio", 300,
                  divisao: DivisaoDoGasto(pagoPor: "beto", modo: .igual, entre: ["eu", "beto"]), dia: outroDia)
        try local.ctx.save()

        let m = ModeloDividirViagem.montar(ciclo: local.ciclo)
        #expect(m.saldos.map(\.frase) == ["Você recebe R$ 60,00", "Ana paga R$ 30,00", "Beto paga R$ 30,00"])
        #expect(m.pendencias.map(\.titulo) == ["Mercado"])
        #expect(m.pendencias.first?.motivo == .versaoNova)
        #expect(m.textoCompartilhar.hasPrefix("Acerto da viagem Praia\n"))
    }

    @Test func menuSoMostraDividirEmViagemComGrupo() throws {
        let semGrupo = try viagem(comGrupo: false)
        #expect(GrupoDaViagem.participantes(semGrupo.ciclo) == nil)
        semGrupo.ciclo.definirParticipantes([])
        #expect(GrupoDaViagem.participantes(semGrupo.ciclo) == nil)

        let comGrupo = try viagem(comGrupo: true)
        #expect(GrupoDaViagem.participantes(comGrupo.ciclo) == Self.grupo)
    }
}

}
