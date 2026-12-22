import Testing
@testable import SoftSpend

struct RequisitosSenhaTests {

    @Test func senhaCom129CaracteresSoReprovaOMaximo() {
        let regra = RegraSenha(senha: "Aa1!" + String(repeating: "a", count: 125))
        let itens = RequisitosSenha.itens(regra)

        #expect(itens.count == 6)
        #expect(itens.map { $0.texto } == [
            "Mínimo 8 caracteres",
            "No máximo 128 caracteres",
            "Uma letra maiúscula",
            "Uma letra minúscula",
            "Um número",
            "Um caractere especial (!@#$...)",
        ])
        #expect(itens.map { $0.atende } == [true, false, true, true, true, true])
        #expect(!regra.valida)
    }

    @Test func senhaValidaAtendeOsSeis() {
        let regra = RegraSenha(senha: "Aa1!aaaa")
        let itens = RequisitosSenha.itens(regra)

        #expect(itens.count == 6)
        #expect(itens.allSatisfy { $0.atende })
        #expect(regra.valida)
    }

    @Test func senhaVaziaAtendeOMaximo() {
        let itens = RequisitosSenha.itens(RegraSenha(senha: ""))

        #expect(itens.count == 6)
        #expect(itens[1].texto == "No máximo 128 caracteres")
        #expect(itens[1].atende)
    }
}
