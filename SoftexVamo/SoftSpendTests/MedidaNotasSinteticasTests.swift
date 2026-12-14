import Testing
import Foundation
@testable import SoftSpend

/// Medida sintética da T2 (`docs/leitura-local-notas.md` §6). O interpretador
/// antigo fica congelado em `InterpretadorComprovanteLegado` só para a régua:
/// o conjunto inteiro roda nos dois e o CI impede regressão de erro caso a
/// caso.
struct MedidaNotasSinteticasTests {

    @Test func fixturesSaoVinteEQuatroCasosSinteticosCompletosESemDadosPessoais() throws {
        let casos = try CarregadorNotasSinteticas.carregar()

        #expect(casos.count == 24)
        #expect(Set(casos.map(\.nome)).count == 24)

        for caso in casos {
            #expect(!caso.linhas.isEmpty, "\(caso.nome)")
            #expect(!caso.trechos.isEmpty, "\(caso.nome)")
            #expect(caso.gabarito.valorDecimal != nil, "\(caso.nome)")
            #expect((caso.gabarito.loja_contem?.isEmpty) == false, "\(caso.nome)")

            #expect(caso.gabarito.data != nil, "\(caso.nome)")
            if let data = caso.gabarito.data {
                #expect(
                    data.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
                    "\(caso.nome)"
                )
            }

            for trecho in caso.trechos {
                #expect(!trecho.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(caso.nome)")
                #expect((0...1).contains(trecho.x), "\(caso.nome)")
                #expect((0...1).contains(trecho.y), "\(caso.nome)")
                #expect(trecho.largura > 0 && trecho.largura <= 1, "\(caso.nome)")
                #expect(trecho.altura > 0 && trecho.altura <= 1, "\(caso.nome)")
            }

            // Fixtures do repositório são inventadas: nada de CPF, chave de
            // acesso de 44 dígitos ou número de cartão. O CNPJ permitido é só
            // o fictício 00.000.000/0001-00.
            let texto = (caso.linhas + caso.trechos.map(\.texto)).joined(separator: "\n")
            #expect(!texto.lowercased().contains("cpf"), "\(caso.nome)")
            #expect(texto.range(of: #"\d{44}"#, options: .regularExpression) == nil, "\(caso.nome)")
            #expect(!texto.lowercased().contains("cartao final"), "\(caso.nome)")
        }
    }

    @Test func dataELojaSaoLidasNasFixtures() throws {
        let casos = try CarregadorNotasSinteticas.carregar()
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let hoje = try #require(calendario.date(from: DateComponents(
            year: 2026, month: 8, day: 10, hour: 15)))

        let medidaData = try MedidaDeAcerto.medirData(casos: casos) {
            InterpretadorComprovante.encontrarData(
                em: $0, calendario: calendario, hoje: hoje
            )
        }
        let medidaLoja = try MedidaDeAcerto.medirLoja(casos: casos) {
            InterpretadorComprovante.encontrarTitulo(em: $0)
        }

        print(MedidaDeAcerto.resumo(nome: "nova leitura", campo: "data", resultado: medidaData))
        print(MedidaDeAcerto.resumo(nome: "nova leitura", campo: "loja", resultado: medidaLoja))

        #expect(medidaData.total == casos.count)
        #expect(medidaData.acertou == casos.count)
        #expect(medidaData.vazio == 0)
        #expect(medidaData.errou == 0)
        #expect(medidaLoja.total == casos.count)
        #expect(medidaLoja.acertou == casos.count)
        #expect(medidaLoja.vazio == 0)
        #expect(medidaLoja.errou == 0)
    }

    @Test func valorSobeSemRegressaoDeErroEmNenhumCaso() throws {
        let casos = try CarregadorNotasSinteticas.carregar()
        let base = try MedidaDeAcerto.medirValor(casos: casos) {
            InterpretadorComprovanteLegado.encontrarValor(em: $0)
        }
        let novo = try MedidaDeAcerto.medirValor(casos: casos) {
            InterpretadorComprovante.encontrarValor(em: $0)
        }

        // Estas duas linhas são o resumo copiado para o corpo do PR.
        print(MedidaDeAcerto.resumo(nome: "linha de base", resultado: base))
        print(MedidaDeAcerto.resumo(nome: "nova leitura", resultado: novo))

        // Linha de base medida com o código anterior nas mesmas 24 fixtures.
        #expect(base.acertou == 12)
        #expect(base.vazio == 0)
        #expect(base.errou == 12)

        // Nova leitura: 22 acertos, dois vazios intencionais (nota sem rótulo nem
        // repetição; despedida sem valor confiável) e nenhum erro confiante.
        #expect(novo.acertou == 22)
        #expect(novo.vazio == 2)
        #expect(novo.errou == 0)
        #expect(novo.statusPorCaso["nota-14-sem-repeticao-retorna-vazio"] == .vazio)
        #expect(novo.statusPorCaso["nota-21-obrigado-pela-compra-sem-valor"] == .vazio)

        #expect(novo.acertou > base.acertou)
        #expect(novo.errou <= base.errou)

        for caso in casos {
            let antes = base.statusPorCaso[caso.nome]
            let depois = novo.statusPorCaso[caso.nome]
            #expect(antes != nil, "\(caso.nome)")
            #expect(depois != nil, "\(caso.nome)")

            if antes != .errou {
                #expect(depois != .errou, "\(caso.nome) passou a errar")
            }
        }
    }
}
