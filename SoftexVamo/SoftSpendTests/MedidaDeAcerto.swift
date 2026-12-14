import Foundation
@testable import SoftSpend

enum StatusMedidaDeAcerto: String, Equatable {
    case acertou
    case vazio
    case errou
}

struct ResultadoMedidaDeAcerto {
    var acertou = 0
    var vazio = 0
    var errou = 0
    var statusPorCaso: [String: StatusMedidaDeAcerto] = [:]

    var total: Int {
        acertou + vazio + errou
    }
}

enum ErroMedidaDeAcerto: Error {
    case gabaritoDeValorInvalido(String)
    case gabaritoDeDataInvalido(String)
    case gabaritoDeLojaInvalido(String)
}

/// Medida da §6: para cada nota, o valor extraído só pode acertar o gabarito,
/// ficar vazio ou errar. A métrica é pequena de propósito para servir igual à
/// linha de base, ao conjunto sintético do CI e, depois, às notas reais.
enum MedidaDeAcerto {

    static func medirValor(
        casos: [FixtureNotaSintetica],
        interpretar: ([String]) -> Decimal?
    ) throws -> ResultadoMedidaDeAcerto {
        var resultado = ResultadoMedidaDeAcerto()

        for caso in casos {
            guard let esperado = caso.gabarito.valorDecimal else {
                throw ErroMedidaDeAcerto.gabaritoDeValorInvalido(caso.nome)
            }

            let encontrado = interpretar(caso.linhas)
            let status: StatusMedidaDeAcerto
            if encontrado == nil {
                status = .vazio
                resultado.vazio += 1
            } else if encontrado == esperado {
                status = .acertou
                resultado.acertou += 1
            } else {
                status = .errou
                resultado.errou += 1
            }
            resultado.statusPorCaso[caso.nome] = status
        }

        return resultado
    }

    static func medirData(
        casos: [FixtureNotaSintetica],
        interpretar: ([String]) -> DiaMesAno?
    ) throws -> ResultadoMedidaDeAcerto {
        var resultado = ResultadoMedidaDeAcerto()

        for caso in casos {
            guard let texto = caso.gabarito.data else { continue }
            guard let esperado = diaMesAno(de: texto) else {
                throw ErroMedidaDeAcerto.gabaritoDeDataInvalido(caso.nome)
            }

            let encontrado = interpretar(caso.linhas)
            let status: StatusMedidaDeAcerto
            if encontrado == nil {
                status = .vazio
                resultado.vazio += 1
            } else if encontrado == esperado {
                status = .acertou
                resultado.acertou += 1
            } else {
                status = .errou
                resultado.errou += 1
            }
            resultado.statusPorCaso[caso.nome] = status
        }

        return resultado
    }

    static func medirLoja(
        casos: [FixtureNotaSintetica],
        interpretar: ([String]) -> String?
    ) throws -> ResultadoMedidaDeAcerto {
        var resultado = ResultadoMedidaDeAcerto()

        for caso in casos {
            guard let gabarito = caso.gabarito.loja_contem else { continue }
            let esperado = normalizarLoja(gabarito)
            guard !esperado.isEmpty else {
                throw ErroMedidaDeAcerto.gabaritoDeLojaInvalido(caso.nome)
            }

            let encontrado = interpretar(caso.linhas)
            let status: StatusMedidaDeAcerto
            if encontrado == nil {
                status = .vazio
                resultado.vazio += 1
            } else if normalizarLoja(encontrado ?? "").contains(esperado) {
                status = .acertou
                resultado.acertou += 1
            } else {
                status = .errou
                resultado.errou += 1
            }
            resultado.statusPorCaso[caso.nome] = status
        }

        return resultado
    }

    private static func diaMesAno(de texto: String) -> DiaMesAno? {
        let partes = texto.split(separator: "-", omittingEmptySubsequences: false)
        guard partes.count == 3,
              partes[0].count == 4, partes[1].count == 2, partes[2].count == 2,
              let ano = Int(partes[0]), let mes = Int(partes[1]), let dia = Int(partes[2])
        else { return nil }

        return DiaMesAno(ano: ano, mes: mes, dia: dia)
    }

    private static func normalizarLoja(_ texto: String) -> String {
        InterpretadorComprovante.palavrasDo(
            InterpretadorComprovante.normalizar(texto).lowercased()
        ).joined(separator: " ")
    }

    static func resumo(nome: String, resultado: ResultadoMedidaDeAcerto) -> String {
        resumo(nome: nome, campo: "valor", resultado: resultado)
    }

    static func resumo(nome: String, campo: String, resultado: ResultadoMedidaDeAcerto) -> String {
        "\(nome) — \(campo): acertou \(resultado.acertou)/\(resultado.total), "
            + "vazio \(resultado.vazio), errou \(resultado.errou)"
    }
}
