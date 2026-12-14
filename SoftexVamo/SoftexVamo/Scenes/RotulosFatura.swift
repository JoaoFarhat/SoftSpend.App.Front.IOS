import Foundation

nonisolated enum RotulosFatura {
    static func marcar(descricao: String, valor: Decimal, marcada: Bool) -> String {
        rotulo(acao: marcada ? "Desmarcar" : "Marcar", descricao: descricao, valor: valor)
    }

    static func confirmar(descricao: String, valor: Decimal) -> String {
        rotulo(acao: "Confirmar", descricao: descricao, valor: valor)
    }

    static func desvincular(descricao: String, valor: Decimal) -> String {
        rotulo(acao: "Desvincular", descricao: descricao, valor: valor)
    }

    static func vincularDeNovo(descricao: String, valor: Decimal) -> String {
        rotulo(acao: "Vincular de novo", descricao: descricao, valor: valor)
    }

    private static func rotulo(acao: String, descricao: String, valor: Decimal) -> String {
        "\(acao) compra \(InterpretadorComprovante.formatarTitulo(descricao)), \(formatarBRL(valor))"
    }
}
