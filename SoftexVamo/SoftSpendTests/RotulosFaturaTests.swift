import Testing
import Foundation
@testable import SoftSpend

struct RotulosFaturaTests {
    private let uber = Decimal(string: "23.9")!

    @Test func marcarCompraDesmarcada() {
        #expect(RotulosFatura.marcar(descricao: "UBER", valor: uber, marcada: false) == "Marcar compra Uber, R$ 23,90")
    }

    @Test func desmarcarCompraMarcada() {
        #expect(RotulosFatura.marcar(descricao: "UBER", valor: uber, marcada: true) == "Desmarcar compra Uber, R$ 23,90")
    }

    @Test func confirmarCompra() {
        #expect(RotulosFatura.confirmar(descricao: "UBER", valor: uber) == "Confirmar compra Uber, R$ 23,90")
    }

    @Test func desvincularCompra() {
        #expect(RotulosFatura.desvincular(descricao: "UBER", valor: uber) == "Desvincular compra Uber, R$ 23,90")
    }

    @Test func vincularCompraDeNovo() {
        #expect(RotulosFatura.vincularDeNovo(descricao: "UBER", valor: uber) == "Vincular de novo compra Uber, R$ 23,90")
    }

    @Test func tituloLongoEValorComCentavos() {
        let descricao = "SUPERMERCADO BOM PRECO AVENIDA CENTRAL"
        let valor = Decimal(string: "1234.56")!
        let compra = "compra Supermercado Bom Preco Avenida Central, R$ 1.234,56"

        #expect(RotulosFatura.marcar(descricao: descricao, valor: valor, marcada: false) == "Marcar \(compra)")
        #expect(RotulosFatura.confirmar(descricao: descricao, valor: valor) == "Confirmar \(compra)")
        #expect(RotulosFatura.desvincular(descricao: descricao, valor: valor) == "Desvincular \(compra)")
        #expect(RotulosFatura.vincularDeNovo(descricao: descricao, valor: valor) == "Vincular de novo \(compra)")
    }
}
