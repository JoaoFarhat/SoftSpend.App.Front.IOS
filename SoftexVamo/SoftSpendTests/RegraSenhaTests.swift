import Testing
@testable import SoftSpend

/// Contagem e números da senha como no servidor: code points Unicode e
/// dígitos decimais, não grafemas nem qualquer caractere "numérico".
struct RegraSenhaTests {
    let familia = "👨‍👩‍👧"

    @Test func maximoContaCodePointsDosEmojisComoOServidor() {
        let senha = String(repeating: "a", count: 120) + "A1!" + familia + familia
        #expect(senha.count == 125)
        #expect(senha.unicodeScalars.count == 133)

        let regra = RegraSenha(senha: senha)
        #expect(regra.temMinimo)
        #expect(!regra.cabeNoMaximo)
        #expect(!regra.valida)
    }

    @Test func minimoContaCodePointsDoEmojiComoOServidor() {
        let senha = "Ab1!" + familia
        #expect(senha.count == 5)
        #expect(senha.unicodeScalars.count == 9)

        let regra = RegraSenha(senha: senha)
        #expect(regra.temMinimo)
        #expect(regra.valida)
    }

    @Test func senhaComDigitoAsciiValida() {
        #expect(RegraSenha(senha: "Abcdef1!").valida)
    }

    @Test func fracaoNaoEhDigitoDecimal() {
        let regra = RegraSenha(senha: "Abcdefg½!")
        #expect(!regra.temNumero)
        #expect(!regra.valida)
    }

    @Test func numeroChinesNaoEhDigitoDecimal() {
        let regra = RegraSenha(senha: "Abcdefg五!")
        #expect(!regra.temNumero)
        #expect(!regra.valida)
    }

    @Test func digitoDecimalUnicodeEhNumero() {
        #expect(RegraSenha(senha: "Abcdef١!").valida)
    }
}
