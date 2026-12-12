import Foundation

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

    static func resumo(nome: String, resultado: ResultadoMedidaDeAcerto) -> String {
        "\(nome) — valor: acertou \(resultado.acertou)/\(resultado.total), "
            + "vazio \(resultado.vazio), errou \(resultado.errou)"
    }
}
