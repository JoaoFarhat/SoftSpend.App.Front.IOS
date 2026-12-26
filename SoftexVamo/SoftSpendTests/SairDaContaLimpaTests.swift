import Testing
import Foundation
@testable import SoftSpend

/// Limpeza de privacidade em toda saída de sessão: os avisos de diária
/// não ficam na Central, os relatórios exportados não ficam no aparelho e
/// as últimas cotações não passam para a próxima conta.
@Suite(.serialized)
@MainActor
struct SairDaContaLimpaTests {
    private final class Contagem {
        var avisos = 0
        var relatorios = 0
        var cotacoes = 0
    }

    private func servicoContando() -> (auth: AuthService, contagem: Contagem) {
        let contagem = Contagem()
        let auth = AuthService.deTeste()
        auth.encerrarSync = {}
        auth.encerrarTokens = { nil }
        auth.apagarResumoDoWidget = {}
        auth.desligarBloqueio = {}
        auth.apagarAvisosDeDiaria = { contagem.avisos += 1 }
        auth.apagarRelatoriosExportados = { contagem.relatorios += 1 }
        auth.apagarCotacoes = { contagem.cotacoes += 1 }
        return (auth, contagem)
    }

    private func esperarUmaChamadaDeCada(em contagem: Contagem) {
        #expect(contagem.avisos == 1)
        #expect(contagem.relatorios == 1)
        #expect(contagem.cotacoes == 1)
    }

    @Test func logoutChamaCadaCosturaUmaVez() {
        let (auth, contagem) = servicoContando()

        auth.logout()

        esperarUmaChamadaDeCada(em: contagem)
    }

    @Test func sessaoRecusadaChamaCadaCosturaUmaVez() {
        let (auth, contagem) = servicoContando()

        auth.logoutPorSessaoRecusada()

        esperarUmaChamadaDeCada(em: contagem)
    }

    @Test func loginIlegivelChamaCadaCosturaUmaVez() {
        let (auth, contagem) = servicoContando()

        auth.logoutPorLoginIlegivel()

        esperarUmaChamadaDeCada(em: contagem)
    }

    @Test func exclusaoDeContaChamaCadaCosturaUmaVez() async {
        let (auth, contagem) = servicoContando()
        auth.deletarContaNoServidor = {}
        auth.apagarDadosLocais = { _ in }

        await auth.deleteAccount()

        esperarUmaChamadaDeCada(em: contagem)
    }

    @Test func prefixoDeAvisoAceitaOsDoisTiposERecusaLembrete() {
        let cicloId = UUID(uuidString: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")!

        #expect(AvisoDiaria.ehIdDeAviso("80-\(cicloId.uuidString)-2026-07-21"))
        #expect(AvisoDiaria.ehIdDeAviso("80-2026-07-21"))
        #expect(AvisoDiaria.ehIdDeAviso("passou-2026-07-21"))
        #expect(AvisoDiaria.ehIdDeAviso("passou-\(cicloId.uuidString)-2026-07-21"))
        #expect(!AvisoDiaria.ehIdDeAviso("lembrete-\(cicloId.uuidString)-2026-07-21"))
    }

    @Test func limpezaEmPastaTiraSoOsRelatorios() throws {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("sair-conta-limpa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pasta) }

        let saem = ["relatorio_cuiaba.pdf", "relatorio_viagem.xlsx"]
        let ficam = ["outro.txt", "relatorio-antigo.pdf", "xrelatorio_cuiaba.pdf"]
        for nome in saem + ficam {
            try Data("dado".utf8).write(to: pasta.appendingPathComponent(nome))
        }

        try QuarentenaArquivo.apagarItens(
            em: pasta,
            comPrefixo: CiclosViewModel.prefixoArquivoExportacao)

        #expect(try FileManager.default.contentsOfDirectory(atPath: pasta.path).sorted() == ficam.sorted())
    }
}
