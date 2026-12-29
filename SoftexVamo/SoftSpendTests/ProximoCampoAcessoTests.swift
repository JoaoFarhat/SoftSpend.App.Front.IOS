import Testing
@testable import SoftSpend

struct ProximoCampoAcessoTests {
    @Test func loginVaiDoEmailParaSenhaENaoTemProximoNaSenha() {
        #expect(proximoCampoLogin(.email) == .senha)
        #expect(proximoCampoLogin(.senha) == nil)
    }

    @Test func cadastroPassaPorTodosOsCamposENaoTemProximoNaConfirmacao() {
        #expect(proximoCampoCadastro(.nome) == .email)
        #expect(proximoCampoCadastro(.email) == .senha)
        #expect(proximoCampoCadastro(.senha) == .confirmarSenha)
        #expect(proximoCampoCadastro(.confirmarSenha) == nil)
    }
}
