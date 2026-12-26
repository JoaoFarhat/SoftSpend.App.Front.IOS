import Testing
import Foundation
@testable import SoftSpend

struct RespostaQuantoPossoTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let userId = "u1"
    let neutra = "Não achei uma viagem em andamento. Abra o SoftSpend."

    func d(_ s: String, _ hora: Int = 10, _ min: Int = 0) -> Date {
        let p = s.split(separator: "/").map { Int($0)! }
        return cal.date(from: DateComponents(year: 2026, month: p[1], day: p[0],
                                             hour: hora, minute: min))!
    }

    func painel(diaria: Decimal = Decimal(180), gastoHoje: Decimal = Decimal(96),
                dias: [DiaPainel]? = nil) -> PainelHoje {
        PainelHoje(
            userId: userId,
            cicloId: UUID(),
            cidade: "Cuiabá, MT",
            diaria: diaria,
            dias: dias ?? [
                DiaPainel(data: "2026-07-10", gasto: 0),
                DiaPainel(data: "2026-07-11", gasto: gastoHoje),
                DiaPainel(data: "2026-07-12", gasto: 0),
            ]
        )
    }

    func texto(painel: PainelHoje?, userId: String? = "u1", agora: Date) -> String {
        let conteudo: ConteudoWidget
        if let painel {
            conteudo = .painel(painel)
        } else {
            conteudo = .semViagem
        }
        return texto(conteudo: conteudo, userId: userId, agora: agora)
    }

    func texto(conteudo: ConteudoWidget, userId: String? = "u1", agora: Date) -> String {
        RespostaQuantoPosso.texto(conteudo: conteudo, userIdAtual: userId,
                                  agora: agora, calendario: cal)
    }

    @Test func sobraMostraLivreGastoEDiaria() {
        #expect(texto(painel: painel(), agora: d("11/07"))
            == "Hoje em Cuiabá você ainda pode gastar R$ 84,00. Já gastou R$ 96,00 da diária de R$ 180,00.")
    }

    @Test func gastoIgualADiariaUsouToda() {
        #expect(texto(painel: painel(gastoHoje: Decimal(180)), agora: d("11/07"))
            == "Você usou toda a diária de hoje em Cuiabá (R$ 180,00).")
    }

    @Test func gastoAcimaDaDiariaMostraQuantoPassou() {
        #expect(texto(painel: painel(gastoHoje: Decimal(192)), agora: d("11/07"))
            == "Você passou R$ 12,00 da diária de hoje em Cuiabá.")
    }

    @Test func diariaZeroSoInformaOGasto() {
        #expect(texto(painel: painel(diaria: 0), agora: d("11/07"))
            == "Você gastou R$ 96,00 hoje em Cuiabá.")
    }

    @Test func depoisDaMeiaNoiteFalaDoDiaSeguinteComADiariaInteira() {
        #expect(texto(painel: painel(), agora: d("11/07", 23, 59))
            == "Hoje em Cuiabá você ainda pode gastar R$ 84,00. Já gastou R$ 96,00 da diária de R$ 180,00.")
        #expect(texto(painel: painel(), agora: d("12/07", 0, 1))
            == "Hoje em Cuiabá você ainda pode gastar R$ 180,00. Já gastou R$ 0,00 da diária de R$ 180,00.")
    }

    @Test func antesDaViagemContaOsDiasEAmanha() {
        #expect(texto(painel: painel(), agora: d("05/07"))
            == "Sua viagem para Cuiabá começa em 5 dias")
        #expect(texto(painel: painel(), agora: d("09/07"))
            == "Sua viagem para Cuiabá começa amanhã")
    }

    @Test func depoisDoUltimoDiaAvisaQueTerminou() {
        #expect(texto(painel: painel(), agora: d("13/07"))
            == "Sua viagem para Cuiabá já terminou.")
    }

    /// A viagem de Cuiabá terminou em 12/07 e a de Belém começa em 13/07:
    /// na virada, sem regravar o painel, a resposta já usa cidade e diária de Belém.
    @Test func depoisDoFimDaAtualRespondeComAProxima() {
        var comProxima = painel()
        comProxima.proxima = ViagemPainel(
            cicloId: UUID(),
            cidade: "Belém, PA",
            diaria: Decimal(220),
            dias: [
                DiaPainel(data: "2026-07-13", gasto: 0),
                DiaPainel(data: "2026-07-14", gasto: 0),
                DiaPainel(data: "2026-07-15", gasto: 0),
            ]
        )

        #expect(texto(painel: comProxima, agora: d("13/07", 0, 1))
            == "Hoje em Belém você ainda pode gastar R$ 220,00. Já gastou R$ 0,00 da diária de R$ 220,00.")
    }

    @Test func semViagemDentroDoPainelDaRespostaNeutra() {
        let vazio = painel(dias: [])
        let resposta = texto(painel: vazio, agora: d("11/07"))
        #expect(resposta == neutra)
        #expect(!resposta.contains("Cuiabá"))
        #expect(!resposta.contains("R$"))
    }

    @Test func painelNuloDaRespostaNeutraSemCidadeNemValor() {
        let resposta = texto(painel: nil, agora: d("11/07"))
        #expect(resposta == neutra)
        #expect(!resposta.contains("Cuiabá"))
        #expect(!resposta.contains("R$"))
    }

    @Test func usuarioNuloVazioOuDeOutraContaDaRespostaNeutra() {
        let usuarios: [String?] = [nil, "", "u2"]
        for usuario in usuarios {
            let resposta = texto(painel: painel(), userId: usuario, agora: d("11/07"))
            #expect(resposta == neutra)
            #expect(!resposta.contains("Cuiabá"))
            #expect(!resposta.contains("R$"))
        }
    }

    @Test func bloqueioLigadoComResumoGravadoDaFraseSemCidadeNemValor() throws {
        let defaults = try #require(UserDefaults(suiteName: "RespostaBloqueada-\(UUID().uuidString)"))
        PainelHoje.gravar(painel(), em: defaults)
        PainelHoje.gravarBloqueioAtivo(true, em: defaults)

        let resposta = texto(conteudo: PainelHoje.conteudoDoWidget(de: defaults), agora: d("11/07"))

        #expect(PainelHoje.ler(de: defaults) != nil)
        #expect(resposta == RespostaQuantoPosso.bloqueado)
        #expect(resposta == "Abra o SoftSpend para ver o saldo de hoje.")
        #expect(!resposta.contains("Cuiabá"))
        #expect(!resposta.contains("R$"))
    }

    @Test func bloqueioLigadoSemResumoDaMesmaFrase() throws {
        let defaults = try #require(UserDefaults(suiteName: "RespostaBloqueada-\(UUID().uuidString)"))
        PainelHoje.gravarBloqueioAtivo(true, em: defaults)

        let resposta = texto(conteudo: PainelHoje.conteudoDoWidget(de: defaults), agora: d("11/07"))

        #expect(PainelHoje.ler(de: defaults) == nil)
        #expect(resposta == RespostaQuantoPosso.bloqueado)
        #expect(resposta == "Abra o SoftSpend para ver o saldo de hoje.")
        #expect(!resposta.contains("Cuiabá"))
        #expect(!resposta.contains("R$"))
    }

    @Test func bloqueioDesligadoLeResumoPelaLeituraDoWidget() throws {
        let defaults = try #require(UserDefaults(suiteName: "RespostaLiberada-\(UUID().uuidString)"))
        PainelHoje.gravar(painel(), em: defaults)
        PainelHoje.gravarBloqueioAtivo(false, em: defaults)

        let resposta = texto(conteudo: PainelHoje.conteudoDoWidget(de: defaults), agora: d("11/07"))

        #expect(resposta == "Hoje em Cuiabá você ainda pode gastar R$ 84,00. Já gastou R$ 96,00 da diária de R$ 180,00.")
    }
}
