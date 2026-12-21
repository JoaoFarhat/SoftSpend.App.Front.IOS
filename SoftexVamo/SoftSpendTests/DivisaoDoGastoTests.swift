import Testing
import Foundation
@testable import SoftSpend

/// Montagem do acerto da viagem a partir do JSON de participantes/divisão do
/// servidor (`Services/DivisaoDoGasto.swift`): ordem do grupo nos centavos,
/// saldos que somam zero, pendências fora do acerto e texto do compartilhar.
struct DivisaoDoGastoTests {

    // MARK: apoio

    private func dec(_ texto: String) -> Decimal { Decimal(string: texto)! }

    private func grupo() -> [Participante] {
        [
            Participante(id: "ana", nome: "Ana"),
            Participante(id: "beto", nome: "Beto"),
        ]
    }

    private func gasto(
        _ valor: String,
        divisao: DivisaoDoGasto?,
        titulo: String = "Jantar",
        id: UUID = UUID()
    ) -> AcertoDaViagem.Gasto {
        AcertoDaViagem.Gasto(id: id, titulo: titulo, valor: dec(valor), divisao: divisao)
    }

    // MARK: montar

    /// 100 ÷ 3 não fecha em centavos. Mesmo com `entre` fora de ordem no
    /// JSON, o centavo a mais é de "eu", o primeiro **na ordem do grupo**:
    /// 33,34 / 33,33 / 33,33 para Você, Ana e Beto.
    @Test func cemReaisEntreTresSegueAOrdemDoGrupo() {
        let divisao = DivisaoDoGasto(
            pagoPor: "beto", modo: .igual,
            entre: ["beto", "ana", "eu"], partes: nil
        )
        let jantar = gasto("100.00", divisao: divisao)

        let resultado = AcertoDaViagem.montar(participantes: grupo(), gastos: [jantar])

        #expect(resultado.suaPartePorGasto[jantar.id] == dec("33.34"))
        #expect(resultado.saldos == [
            .init(id: "eu", nome: "Você", saldo: dec("-33.34")),
            .init(id: "ana", nome: "Ana", saldo: dec("-33.33")),
            .init(id: "beto", nome: "Beto", saldo: dec("66.67")),
        ])
    }

    /// Tudo que entra por `pagoPor` sai pelas partes; por isso a soma dos
    /// saldos do grupo zera, mesmo misturando divisão igual, por valores e
    /// gasto sem divisão.
    @Test func saldosDoGrupoSomamZero() {
        let gastos = [
            gasto("20.00", divisao: nil, titulo: "Café"),
            gasto("100.00", divisao: DivisaoDoGasto(
                pagoPor: "ana", modo: .igual,
                entre: ["eu", "ana", "beto"], partes: nil
            ), titulo: "Jantar"),
            gasto("30.00", divisao: DivisaoDoGasto(
                pagoPor: "beto", modo: .valores,
                entre: ["eu", "ana"],
                partes: ["eu": dec("10.00"), "ana": dec("20.00")]
            ), titulo: "Táxi"),
        ]

        let resultado = AcertoDaViagem.montar(participantes: grupo(), gastos: gastos)

        #expect(resultado.saldos.map(\.saldo).reduce(0, +) == 0)
    }

    /// Sem o campo `divisao` o gasto não é repartido com o grupo: a parte de
    /// "eu" é o valor inteiro e ninguém mais entra na conta.
    @Test func gastoSemDivisaoContaSoParaEu() {
        let almoco = gasto("42.50", divisao: nil, titulo: "Almoço")

        let resultado = AcertoDaViagem.montar(participantes: grupo(), gastos: [almoco])

        #expect(resultado.suaPartePorGasto[almoco.id] == dec("42.50"))
        #expect(resultado.saldos.allSatisfy { $0.saldo == 0 })
        #expect(resultado.transferencias.isEmpty)
        #expect(resultado.aRefazer.isEmpty)
    }

    /// No modo "valores", 30 + 30 não é 100: o gasto vira pendência e fica
    /// fora do acerto. O gasto válido continua fechando normalmente.
    @Test func valoresQueNaoSomamViramPendenciaENaoEntramNoAcerto() {
        let valido = gasto("80.00", divisao: DivisaoDoGasto(
            pagoPor: "ana", modo: .igual,
            entre: ["ana", "beto"], partes: nil
        ), titulo: "Passeio")
        let invalido = gasto("100.00", divisao: DivisaoDoGasto(
            pagoPor: "eu", modo: .valores,
            entre: ["eu", "ana"],
            partes: ["eu": dec("30.00"), "ana": dec("30.00")]
        ), titulo: "Mercado")

        let resultado = AcertoDaViagem.montar(participantes: grupo(), gastos: [valido, invalido])

        #expect(resultado.aRefazer == [invalido])
        #expect(resultado.suaPartePorGasto[invalido.id] == nil)
        #expect(resultado.saldos == [
            .init(id: "eu", nome: "Você", saldo: 0),
            .init(id: "ana", nome: "Ana", saldo: 40),
            .init(id: "beto", nome: "Beto", saldo: -40),
        ])
        #expect(resultado.transferencias == [
            .init(de: "beto", para: "ana", valor: 40),
        ])
    }

    /// 10,005 tem sub-centavo: `dividirIgual` arredonda antes de dividir e a
    /// soma das partes deixa de ser o valor do gasto. Ele vira pendência sem
    /// zerar o acerto do gasto válido.
    @Test func subCentavoNoModoIgualViraPendenciaSemZerarOutros() {
        let valido = gasto("80.00", divisao: DivisaoDoGasto(
            pagoPor: "ana", modo: .igual,
            entre: ["ana", "beto"], partes: nil
        ), titulo: "Passeio")
        let subCentavo = gasto("10.005", divisao: DivisaoDoGasto(
            pagoPor: "eu", modo: .igual,
            entre: ["eu", "ana"], partes: nil
        ), titulo: "Medição errada")

        let resultado = AcertoDaViagem.montar(participantes: grupo(), gastos: [valido, subCentavo])

        #expect(resultado.aRefazer == [subCentavo])
        #expect(resultado.saldos == [
            .init(id: "eu", nome: "Você", saldo: 0),
            .init(id: "ana", nome: "Ana", saldo: 40),
            .init(id: "beto", nome: "Beto", saldo: -40),
        ])
        #expect(resultado.transferencias == [
            .init(de: "beto", para: "ana", valor: 40),
        ])
    }

    /// Em "valores", as chaves de `partes` precisam ser exatamente os ids de
    /// `entre`; sobrando ou faltando alguém, o gasto é pendência.
    @Test func partesDiferentesDeEntreViramPendencia() {
        let furado = gasto("30.00", divisao: DivisaoDoGasto(
            pagoPor: "ana", modo: .valores,
            entre: ["eu", "ana"],
            partes: ["eu": dec("15.00"), "beto": dec("15.00")]
        ), titulo: "Táxi")

        let resultado = AcertoDaViagem.montar(participantes: grupo(), gastos: [furado])

        #expect(resultado.aRefazer == [furado])
        #expect(resultado.saldos.allSatisfy { $0.saldo == 0 })
        #expect(resultado.transferencias.isEmpty)
    }

    /// O texto do "Compartilhar" usa nomes (não ids), valores em pt-BR e uma
    /// transferência por linha, como combinado na tela de acerto.
    @Test func textoDoCompartilhar() {
        let passeio = gasto("80.00", divisao: DivisaoDoGasto(
            pagoPor: "ana", modo: .igual,
            entre: ["ana", "beto"], partes: nil
        ), titulo: "Passeio")

        let resultado = AcertoDaViagem.montar(participantes: grupo(), gastos: [passeio])

        #expect(resultado.textoCompartilhar(titulo: "Praia") == """
        Acerto da viagem Praia
        Beto paga R$ 40,00 a Ana
        """)
    }

    // MARK: JSON do servidor

    /// `participantes` é a lista ordenada de `{id, nome}`: ida e volta sem
    /// trocar chaves, nem perder a ordem.
    @Test func participantesFazemIdaEVoltaComOJsonDoServidor() throws {
        let json = """
        [
          {"id": "ana", "nome": "Ana"},
          {"id": "beto", "nome": "Beto"}
        ]
        """
        let entrada = Data(json.utf8)

        let participantes = try JSONDecoder().decode([Participante].self, from: entrada)
        let codificado = try JSONEncoder().encode(participantes)

        let objeto = try #require(try JSONSerialization.jsonObject(with: codificado) as? [[String: String]])

        #expect(participantes == grupo())
        #expect(objeto == [
            ["id": "ana", "nome": "Ana"],
            ["id": "beto", "nome": "Beto"],
        ])
    }

    /// No modo "valores" as partes são números JSON e o JSON volta no mesmo
    /// formato do servidor (`pago_por` em snake_case).
    @Test func divisaoPorValoresFazIdaEVoltaComOJsonDoServidor() throws {
        let json = """
        {
          "pago_por": "ana",
          "modo": "valores",
          "entre": ["eu", "ana", "beto"],
          "partes": {"eu": 33.34, "ana": 33.33, "beto": 33.33}
        }
        """
        let entrada = Data(json.utf8)

        let divisao = try JSONDecoder().decode(DivisaoDoGasto.self, from: entrada)
        let codificado = try JSONEncoder().encode(divisao)

        let objeto = try #require(try JSONSerialization.jsonObject(with: codificado) as? [String: Any])
        let partes = try #require(objeto["partes"] as? [String: Any])

        #expect(divisao.pagoPor == "ana")
        #expect(divisao.modo == .valores)
        #expect(divisao.partes?["eu"] == dec("33.34"))
        #expect(divisao.partes?["ana"] == dec("33.33"))
        #expect(divisao.partes?["beto"] == dec("33.33"))
        #expect(divisao.partes?.values.reduce(0, +) == dec("100.00"))
        #expect(Set(objeto.keys) == ["pago_por", "modo", "entre", "partes"])
        #expect(objeto["pago_por"] as? String == "ana")
        #expect(objeto["modo"] as? String == "valores")
        #expect(objeto["entre"] as? [String] == ["eu", "ana", "beto"])
        #expect((partes["eu"] as? NSNumber)?.decimalValue == dec("33.34"))
        #expect((partes["ana"] as? NSNumber)?.decimalValue == dec("33.33"))
        #expect((partes["beto"] as? NSNumber)?.decimalValue == dec("33.33"))
        #expect(((partes["eu"] as? NSNumber)?.decimalValue ?? 0)
            + ((partes["ana"] as? NSNumber)?.decimalValue ?? 0)
            + ((partes["beto"] as? NSNumber)?.decimalValue ?? 0) == dec("100.00"))
    }

    /// O servidor pode serializar `Decimal` como texto. Os valores de
    /// `partes` são lidos como número ou texto, sem derrubar o gasto inteiro.
    @Test func partesEmTextoNoJsonSaoLidas() throws {
        let json = """
        {
          "pago_por": "ana",
          "modo": "valores",
          "entre": ["eu", "ana"],
          "partes": {"eu": "10.00", "ana": "20.00"}
        }
        """

        let divisao = try JSONDecoder().decode(DivisaoDoGasto.self, from: Data(json.utf8))

        #expect(divisao.partes == [
            "eu": dec("10.00"),
            "ana": dec("20.00"),
        ])
    }

    /// No modo "igual" o servidor não aceita nem devolve `partes`; o JSON de
    /// ida e volta segue sem a chave.
    @Test func divisaoIgualFazIdaEVoltaSemPartes() throws {
        let json = """
        {
          "pago_por": "eu",
          "modo": "igual",
          "entre": ["eu", "ana", "beto"]
        }
        """
        let entrada = Data(json.utf8)

        let divisao = try JSONDecoder().decode(DivisaoDoGasto.self, from: entrada)
        let codificado = try JSONEncoder().encode(divisao)
        let objeto = try #require(try JSONSerialization.jsonObject(with: codificado) as? [String: Any])

        #expect(divisao == DivisaoDoGasto(
            pagoPor: "eu", modo: .igual,
            entre: ["eu", "ana", "beto"], partes: nil
        ))
        #expect(Set(objeto.keys) == ["pago_por", "modo", "entre"])
        #expect(objeto["partes"] == nil)
        #expect(objeto["pago_por"] as? String == "eu")
        #expect(objeto["modo"] as? String == "igual")
        #expect(objeto["entre"] as? [String] == ["eu", "ana", "beto"])
    }
}
