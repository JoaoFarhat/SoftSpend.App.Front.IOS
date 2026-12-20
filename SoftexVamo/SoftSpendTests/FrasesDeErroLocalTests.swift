import Testing
@testable import SoftSpend

struct FrasesDeErroLocalTests {

    @Test func leituraTemTituloEMensagemProntos() {
        #expect(FrasesDeErroLocal.tituloLeitura == "Não deu certo")
        #expect(FrasesDeErroLocal.leitura == "Não foi possível ler suas viagens agora. Tente de novo.")
    }

    @Test func gravacaoTemMensagemPronta() {
        #expect(FrasesDeErroLocal.gravacao == "Não foi possível guardar no iPhone agora. Tente de novo.")
    }

    @Test func semUsuarioTemMensagemPronta() {
        #expect(FrasesDeErroLocal.semUsuario == "Entre na sua conta de novo.")
    }

    @Test func exportarSemEnvioTemMensagemPronta() {
        #expect(FrasesDeErroLocal.exportarSemEnvio == "A viagem ainda não foi enviada. Conecte-se à internet e tente de novo.")
    }
}
