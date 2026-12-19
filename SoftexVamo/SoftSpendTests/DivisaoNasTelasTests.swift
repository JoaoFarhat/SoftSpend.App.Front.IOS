import Testing
import Foundation
@testable import SoftSpend

/// Estado das telas da divisão (plano "Dividir a viagem", tarefa das telas),
/// sem SwiftData: a seção "Grupo" da edição da viagem (`EdicaoGrupo`), o
/// "Pagou"/"Dividir entre" do gasto (`EdicaoDivisao`) e o modelo da tela
/// "Dividir a viagem" (`ModeloDividirViagem`).
@MainActor
struct DivisaoNasTelasTests {
    func dec(_ texto: String) -> Decimal {
        Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))!
    }

    static let ana = Participante(id: "ana", nome: "Ana")
    static let beto = Participante(id: "beto", nome: "Beto")
    static let grupo = [ana, beto]

    // MARK: Grupo da viagem

    @Test func adicionarCriaIdNovoQueNaoMudaAoRenomear() throws {
        var g = EdicaoGrupo(participantes: Self.grupo)
        #expect(g.mudou == false)
        #expect(g.paraSalvar == nil)

        g.novoNome = "  Carla  "
        #expect(g.podeAdicionar)
        let adicionou = g.adicionar()
        #expect(adicionou)
        #expect(g.novoNome.isEmpty)
        let carla = try #require(g.participantes.last)
        #expect(carla.nome == "Carla")
        #expect(carla.id != "eu" && carla.id != "ana" && carla.id != "beto")
        #expect(carla.id.hasPrefix("p") && carla.id.count == 9)

        g.renomear(carla.id, para: "Carla M.")
        #expect(g.participantes.last == Participante(id: carla.id, nome: "Carla M."))
        #expect(g.paraSalvar == [Self.ana, Self.beto, Participante(id: carla.id, nome: "Carla M.")])
        // Renomear quem já existia também mantém o id.
        g.renomear("ana", para: "Ana Paula")
        #expect(g.participantes.first == Participante(id: "ana", nome: "Ana Paula"))
    }

    @Test func soSaiDoGrupoQuemNaoEstaEmGasto() {
        var g = EdicaoGrupo(participantes: Self.grupo, idsEmGasto: ["eu", "ana"])
        #expect(g.podeTirar("ana") == false)
        let anaSaiu = g.tirar("ana")
        #expect(anaSaiu == false)
        #expect(g.participantes == Self.grupo)

        #expect(g.podeTirar("beto"))
        let betoSaiu = g.tirar("beto")
        #expect(betoSaiu)
        #expect(g.participantes == [Self.ana])
        #expect(g.paraSalvar == [Self.ana])
    }

    @Test func tirarTodosMandaListaVaziaParaApagarOGrupo() {
        var g = EdicaoGrupo(participantes: Self.grupo)
        g.tirar("ana")
        g.tirar("beto")
        #expect(g.temGrupo == false)
        // `[]` (e não `nil`): o PUT manda a lista vazia e o servidor tira o grupo.
        #expect(g.paraSalvar == [])
    }

    @Test func viagemSemGrupoSemMudancaNaoMandaNada() {
        let g = EdicaoGrupo(participantes: [])
        #expect(g.temGrupo == false)
        #expect(g.paraSalvar == nil)
        #expect(g.erro == nil)
    }

    @Test func nomeRepetidoVazioOuVoceNaoEntram() {
        var g = EdicaoGrupo(participantes: Self.grupo)
        g.novoNome = "ana"
        #expect(g.podeAdicionar == false)
        #expect(g.motivoNaoAdiciona == "ana já está no grupo.")
        g.novoNome = "Você"
        #expect(g.podeAdicionar == false)
        #expect(g.motivoNaoAdiciona == "Você já está no grupo.")
        g.novoNome = "   "
        #expect(g.podeAdicionar == false)
        #expect(g.motivoNaoAdiciona == nil)
        let vazioEntrou = g.adicionar()
        #expect(vazioEntrou == false)
        #expect(g.participantes == Self.grupo)

        // Renomear para vazio ou para um nome repetido barra o salvar.
        g.renomear("beto", para: "  ")
        #expect(g.erro == "Dê um nome para cada pessoa do grupo.")
        g.renomear("beto", para: "Ána")
        #expect(g.erro != nil)
        g.renomear("beto", para: "Beto")
        #expect(g.erro == nil)
    }

    @Test func grupoTemTetoDeVintePessoasEQuarentaLetras() {
        var g = EdicaoGrupo(participantes: [])
        for i in 1...EdicaoGrupo.maxPessoas {
            g.novoNome = "Pessoa \(i)"
            let adicionou = g.adicionar()
            #expect(adicionou)
        }
        #expect(g.participantes.count == 20)
        #expect(Set(g.participantes.map(\.id)).count == 20)
        #expect(g.cabeMais == false)
        g.novoNome = "Mais uma"
        let alemDoTetoEntrou = g.adicionar()
        #expect(alemDoTetoEntrou == false)
        #expect(g.motivoNaoAdiciona == "O grupo já tem 20 pessoas além de você.")

        g.renomear(g.participantes[0].id, para: String(repeating: "a", count: 60))
        #expect(g.participantes[0].nome.count == EdicaoGrupo.maxNome)
    }

    // MARK: Pagou e Dividir entre

    @Test func gastoNovoComecaPagoPorVoceEDivididoPorTodos() {
        let d = EdicaoDivisao(grupo: Self.grupo)
        #expect(d.pessoas.map(\.id) == ["eu", "ana", "beto"])
        #expect(d.pessoas.first?.nome == "Você")
        #expect(d.pagoPor == "eu")
        #expect(d.modo == .igual)
        #expect(d.selecionados == ["eu", "ana", "beto"])
        #expect(d.confere(valor: 100))
        // 100 ÷ 3: o centavo do resto vai para o primeiro do grupo.
        #expect(d.parte(de: "eu", valor: 100) == dec("33.34"))
        #expect(d.parte(de: "ana", valor: 100) == dec("33.33"))
        #expect(d.divisao(valor: 100) == DivisaoDoGasto(pagoPor: "eu", modo: .igual,
                                                         entre: ["eu", "ana", "beto"], partes: nil))
    }

    @Test func valoresSoLiberaComASomaExata() {
        var d = EdicaoDivisao(grupo: Self.grupo)
        d.alternar("beto")
        d.trocarModo(.valores, valor: dec("55"))
        // Ao trocar, os campos já vêm com a parte igual (27,50 cada).
        #expect(d.texto(de: "eu") == "27,50")
        #expect(d.texto(de: "ana") == "27,50")
        #expect(d.confere(valor: dec("55")))

        d.editarValor("eu", "30,50")
        #expect(d.confere(valor: dec("55")) == false)
        #expect(d.diferenca(valor: dec("55")) == dec("-3"))
        #expect(d.textoSoma(valor: dec("55")) == "A soma passa R$ 3,00 do valor do gasto.")

        d.editarValor("ana", "20")
        #expect(d.confere(valor: dec("55")) == false)
        #expect(d.textoSoma(valor: dec("55")) == "Faltam R$ 4,50 para a soma bater.")

        // Um centavo a menos ainda não libera.
        d.editarValor("ana", "24,49")
        #expect(d.confere(valor: dec("55")) == false)

        d.editarValor("ana", "24,50")
        #expect(d.confere(valor: dec("55")))
        #expect(d.textoSoma(valor: dec("55")) == "A soma bate com o valor do gasto.")
        #expect(d.divisao(valor: dec("55")) == DivisaoDoGasto(
            pagoPor: "eu", modo: .valores, entre: ["eu", "ana"],
            partes: ["eu": dec("30.5"), "ana": dec("24.5")]))
    }

    @Test func ninguemNaDivisaoNaoSalva() {
        var d = EdicaoDivisao(grupo: Self.grupo)
        d.alternar("eu")
        d.alternar("ana")
        d.alternar("beto")
        #expect(d.selecionados.isEmpty)
        #expect(d.confere(valor: 10) == false)
    }

    @Test func voceSozinhoEPagandoViraGastoSemDivisao() {
        var d = EdicaoDivisao(grupo: Self.grupo)
        d.alternar("ana")
        d.alternar("beto")
        #expect(d.soDoDono)
        #expect(d.divisao(valor: 10) == nil)
        // Pago por outro, mesmo só para você, é divisão.
        d.pagoPor = "ana"
        #expect(d.divisao(valor: 10) == DivisaoDoGasto(pagoPor: "ana", modo: .igual, entre: ["eu"], partes: nil))
    }

    @Test func edicaoAbreComADivisaoGuardada() throws {
        let guardada = DivisaoDoGasto(pagoPor: "ana", modo: .valores, entre: ["eu", "ana"],
                                      partes: ["eu": dec("30.5"), "ana": dec("24.5")])
        let d = try #require(EdicaoDivisao(grupo: Self.grupo, divisao: guardada))
        #expect(d.pagoPor == "ana")
        #expect(d.modo == .valores)
        #expect(d.selecionados == ["eu", "ana"])
        #expect(d.texto(de: "eu") == "30,50")
        #expect(d.divisao(valor: dec("55")) == guardada)

        // Sem divisão: abre "só seu", que salva sem divisão de novo.
        let semDivisao = try #require(EdicaoDivisao(grupo: Self.grupo, divisao: nil))
        #expect(semDivisao.soDoDono)
        #expect(semDivisao.divisao(valor: 10) == nil)

        // Alguém de fora do grupo: a tela não mostra (e não mexe).
        let fora = DivisaoDoGasto(pagoPor: "eu", modo: .igual, entre: ["eu", "zeca"], partes: nil)
        #expect(EdicaoDivisao(grupo: Self.grupo, divisao: fora) == nil)
    }

    // MARK: Tela "Dividir a viagem"

    func gasto(_ titulo: String, _ valor: String, _ divisao: DivisaoDoGasto?) -> AcertoDaViagem.Gasto {
        AcertoDaViagem.Gasto(id: UUID(), titulo: titulo, valor: dec(valor), divisao: divisao)
    }

    @Test func saldosETransferenciasViramUmaFrasePorLinha() {
        let jantar = gasto("Jantar", "90",
                           DivisaoDoGasto(pagoPor: "eu", modo: .igual, entre: ["eu", "ana", "beto"]))
        let m = ModeloDividirViagem.montar(titulo: "Praia", participantes: Self.grupo, gastos: [jantar])

        #expect(m.saldos.map(\.frase) == ["Você recebe R$ 60,00", "Ana paga R$ 30,00", "Beto paga R$ 30,00"])
        #expect(m.saldos.map(\.situacao) == ["recebe R$ 60,00", "paga R$ 30,00", "paga R$ 30,00"])
        #expect(m.saldos.map(\.saldo).reduce(0, +) == 0)
        #expect(m.transferencias.map(\.frase) == ["Ana paga R$ 30,00 a você", "Beto paga R$ 30,00 a você"])
        #expect(m.pendencias.isEmpty)
        #expect(m.podeCompartilhar)
        #expect(m.textoCompartilhar == "Acerto da viagem Praia\nAna paga R$ 30,00 a você\nBeto paga R$ 30,00 a você")
    }

    @Test func voceDevendoComecaAFraseComVoce() {
        let hotel = gasto("Hotel", "200",
                          DivisaoDoGasto(pagoPor: "ana", modo: .igual, entre: ["eu", "ana"]))
        let m = ModeloDividirViagem.montar(titulo: "Praia", participantes: Self.grupo, gastos: [hotel])
        #expect(m.saldos.map(\.frase) == ["Você paga R$ 100,00", "Ana recebe R$ 100,00", "Beto está quite"])
        #expect(m.transferencias.map(\.frase) == ["Você paga R$ 100,00 a Ana"])
    }

    @Test func centavoDoRestoNaoQuebraASomaZero() {
        let taxi = gasto("Táxi", "100",
                         DivisaoDoGasto(pagoPor: "beto", modo: .igual, entre: ["eu", "ana", "beto"]))
        let m = ModeloDividirViagem.montar(titulo: "Praia", participantes: Self.grupo, gastos: [taxi])
        #expect(m.saldos.map(\.saldo) == [dec("-33.34"), dec("-33.33"), dec("66.67")])
        #expect(m.saldos.map(\.saldo).reduce(0, +) == 0)
        #expect(m.transferencias.count <= 2)
    }

    @Test func pendenciaFicaForaDoAcertoEBloqueiaOCompartilhar() {
        let certo = gasto("Jantar", "90",
                          DivisaoDoGasto(pagoPor: "eu", modo: .igual, entre: ["eu", "ana", "beto"]))
        // R$ 60 por valores, mas o gasto mudou para R$ 70: a refazer.
        let aRefazer = gasto("Passeio", "70",
                             DivisaoDoGasto(pagoPor: "ana", modo: .valores, entre: ["eu", "ana"],
                                            partes: ["eu": 30, "ana": 30]))
        let ilegivel = gasto("Mercado", "40", nil)
        let m = ModeloDividirViagem.montar(titulo: "Praia", participantes: Self.grupo,
                                           gastos: [certo, aRefazer], ilegiveis: [ilegivel])

        #expect(m.pendencias.map(\.titulo) == ["Passeio", "Mercado"])
        #expect(m.pendencias.map(\.motivo) == [.aRefazer, .versaoNova])
        #expect(m.pendencias.first?.frase == "Passeio, R$ 70,00. Divisão a refazer")
        // O acerto segue só com o jantar, e fecha.
        #expect(m.saldos.map(\.frase) == ["Você recebe R$ 60,00", "Ana paga R$ 30,00", "Beto paga R$ 30,00"])
        #expect(m.podeCompartilhar == false)
    }

    @Test func semGastoDivididoNinguemDeve() {
        let soMeu = gasto("Café", "12", nil)
        let m = ModeloDividirViagem.montar(titulo: "Praia", participantes: Self.grupo, gastos: [soMeu])
        #expect(m.saldos.map(\.frase) == ["Você está quite", "Ana está quite", "Beto está quite"])
        #expect(m.quites)
        #expect(m.podeCompartilhar == false)
    }
}
