import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Casos de borda das regras que não podem variar entre Android e iOS
/// (`CasosDeBordaDecimaisEDatasTest.kt`): arredondamento de dinheiro no
/// `.plain`/`HALF_UP`, decimais exatos no JSON e datas que não dependem do
/// fuso do aparelho. Onde o Android testa o conversor do Room, aqui a prova é
/// a ida e volta pelo SwiftData nos limites que o domínio persiste.
@MainActor
struct CasosDeBordaDecimaisEDatasTests {

    // MARK: - Apoio

    private func dec(_ texto: String) -> Decimal { Decimal(string: texto)! }
    private func utf8(_ texto: String) -> Data { Data(texto.utf8) }

    private func textoJSON(_ valor: Decimal) throws -> String {
        String(decoding: try DatasDaAPI.encoder().encode(valor), as: UTF8.self)
    }

    private func instanteUTC(
        ano: Int = 2026, mes: Int = 11, dia: Int = 25,
        hora: Int = 10, minuto: Int = 30, segundo: Int = 0
    ) throws -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return try #require(cal.date(from: DateComponents(
            year: ano, month: mes, day: dia,
            hour: hora, minute: minuto, second: segundo
        )))
    }

    private func calendario(_ fuso: String) throws -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: fuso))
        return cal
    }

    private func pastaTemporaria() throws -> URL {
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("borda-decimais-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        return pasta
    }

    private func abrirBanco(em url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: SoftSpendSchemaV2.self)
        let config = ModelConfiguration("borda-decimais", schema: schema, url: url,
                                        allowsSave: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, migrationPlan: SoftSpendMigrationPlan.self,
                                  configurations: [config])
    }

    // MARK: - Arredondamento monetário

    /// Meio centavo sobe, como o `HALF_UP` do Android; a diária sai sempre com
    /// duas casas antes de virar saldo do dia.
    @Test func diariaArredondaMeioCentavoParaCima() {
        #expect(ValoresViagem.diaria(total: dec("1"), dias: 200) == dec("0.01"))
        #expect(ValoresViagem.diaria(total: dec("1"), dias: 201) == dec("0.00"))
        #expect(ValoresViagem.diaria(total: dec("200"), dias: 3) == dec("66.67"))
        #expect(ValoresViagem.diaria(total: dec("100"), dias: 4) == dec("25.00"))
    }

    /// Não é arredondamento bancário: 10,545 vira 10,55 e 10,535 vira 10,54.
    @Test func leituraDoFormularioArredondaMeioCentavoParaCima() {
        #expect(lerValorDigitado("10,545") == dec("10.55"))
        #expect(lerValorDigitado("10,535") == dec("10.54"))
        #expect(lerValorDigitado("0,005") == dec("0.01"))
        #expect(lerValorDigitado("0,004") == dec("0.00"))
    }

    /// Os mesmos vetores do Android: pt-BR fixo, com e sem centavos, negativo.
    @Test func formatarBRLEmPortuguesComSemCentavosENegativo() {
        #expect(formatarBRL(dec("1183")) == "R$ 1.183,00")
        #expect(formatarBRL(dec("1517.4"), centavos: false) == "R$ 1.517")
        #expect(formatarBRL(dec("-38")) == "-R$ 38,00")
        #expect(formatarBRL(dec("302.3")) == "R$ 302,30")
        // O aparelho em inglês/alemão não entra na conta: o locale é pt_BR fixo
        // na implementação (Locale.current não pode ser trocado no teste).
        #expect(formatarBRL(dec("1234.56")) == "R$ 1.234,56")
    }

    // MARK: - Decimal no JSON da API

    /// O número JSON é lido pelo texto decimal: casas finais e precisão grande
    /// não passam por `Double`.
    @Test func decimalDaApiLeNumeroSemPassarPorPontoFlutuante() throws {
        let grande = "12345678901234567890.123456789"
        #expect(try DatasDaAPI.decoder().decode(Decimal.self, from: utf8(grande)) == dec(grande))
        #expect(try DatasDaAPI.decoder().decode(Decimal.self, from: utf8("1.10")) == dec("1.10"))
        #expect(try DatasDaAPI.decoder().decode(Decimal.self, from: utf8("0.1")) == dec("0.1"))
    }

    /// No fio é número JSON (sem aspas) e em notação comum, mesmo quando o
    /// `Decimal` nasceu com expoente.
    @Test func decimalDaApiEscreveNumeroSemNotacaoCientifica() throws {
        #expect(try textoJSON(dec("1E+3")) == "1000")
        #expect(try textoJSON(dec("1E-8")) == "0.00000001")

        let grande = "12345678901234567890.123456789"
        let texto = try textoJSON(dec(grande))
        #expect(texto == grande)
        #expect(!texto.hasPrefix("\""))
    }

    @Test(arguments: ["null", "true", "\"abc\"", "{}", "[]"])
    func decimalDaApiRecusaJsonQueNaoEUmDecimal(json: String) {
        #expect(throws: DecodingError.self) {
            _ = try DatasDaAPI.decoder().decode(Decimal.self, from: utf8(json))
        }
    }

    /// O iOS não tem um conversor como o do Room: quem persiste é o SwiftData.
    /// A ida e volta precisa ser exata nos limites do domínio — inclusive o
    /// teto de `max_digits=10, decimal_places=2` e uma cotação de 4 casas.
    @Test func decimalPersistidoFazIdaEVoltaNosLimitesDoDominio() throws {
        let pasta = try pastaTemporaria()
        defer { try? FileManager.default.removeItem(at: pasta) }
        let url = pasta.appendingPathComponent("decimais.sqlite")
        let valores: [(titulo: String, valor: Decimal)] = [
            ("zero", dec("0.00")),
            ("um-centavo", dec("0.01")),
            ("trailing-zero", dec("1.10")),
            ("comum", dec("42.37")),
            ("teto", dec("99999999.99")),
        ]

        try autoreleasepool {
            let container = try abrirBanco(em: url)
            let ctx = ModelContext(container)
            let ciclo = CicloSoftex(userId: "u1", valor_total: dec("99999999.99"), gasto_total: 0,
                                    periodo: "21/07 - 21/07", diaria: dec("99999999.99"), titulo: "Limites")
            ctx.insert(ciclo)
            let dia = DiaSoftex(data: .now, saldo: dec("99999999.99"))
            dia.ciclo = ciclo
            ctx.insert(dia)
            for item in valores {
                let gasto = GastosDia(valor: item.valor, titulo: item.titulo, categoria: .OUTROS, dia: dia)
                if item.titulo == "teto" {
                    gasto.moedaOriginal = "USD"
                    gasto.valorOriginal = dec("19000.00")
                    gasto.cotacao = dec("5.2631")
                }
                ctx.insert(gasto)
            }
            try ctx.save()
        }

        let container = try abrirBanco(em: url)
        let lidos = try ModelContext(container).fetch(FetchDescriptor<GastosDia>())
        #expect(lidos.count == valores.count)
        for item in valores {
            let relido = lidos.first { $0.titulo == item.titulo }
            #expect(relido?.valor == item.valor)
        }
        let teto = lidos.first { $0.titulo == "teto" }
        #expect(teto?.moedaOriginal == "USD")
        #expect(teto?.valorOriginal == dec("19000.00"))
        #expect(teto?.cotacao == dec("5.2631"))
    }

    // MARK: - Datas da API sem fuso

    /// `"yyyy-MM-dd'T'HH:mm:ss"` é UTC no servidor. O aparelho não entra na
    /// conta: 00:30 sem fuso é 00:30Z, não 00:30 no fuso local.
    @Test func dataSemFusoEhUtcSemDependerDoFusoDoAparelho() throws {
        let esperado = try instanteUTC()
        #expect(DatasDaAPI.ler("2026-11-25T10:30:00") == esperado)
        #expect(DatasDaAPI.ler("2026-11-25T10:30:00Z") == esperado)
        #expect(DatasDaAPI.ler("2026-11-25T07:30:00-03:00") == esperado)

        let json = #"{"id":1,"client_id":"c1","data":"2026-11-25T10:30:00","saldo":10}"#
        let dia = try DatasDaAPI.decoder().decode(DiaSoftexResponse.self, from: utf8(json))
        #expect(dia.data == esperado)
    }

    /// A escrita do encoder usado pelo `NetworkManager` também fixa UTC e
    /// corta a fração — como o `Instant.truncatedTo(SECONDS)` do Android.
    @Test func escritaDaDataSaiEmUtcSemFracao() throws {
        let instante = try instanteUTC().addingTimeInterval(0.123456789)
        let texto = String(decoding: try DatasDaAPI.encoder().encode(instante), as: UTF8.self)
        #expect(texto == "\"2026-11-25T10:30:00Z\"")
    }

    /// Os formatos parecidos não são normalizados: fração sem fuso, espaço no
    /// lugar do `T`, sufixo `UTC`, largura errada e data inexistente caem fora.
    @Test(arguments: [
        "2026-11-25T10:30:00.123",
        "2026-11-25 10:30:00",
        "2026-11-25T10:30:00UTC",
        "2026-7-5T10:30:00",
        "2026-02-30T10:30:00",
    ])
    func formatosParecidosNaoViramDataSemFuso(texto: String) {
        #expect(DatasDaAPI.ler(texto) == nil)
    }

    // MARK: - Datas de calendário

    /// `"yyyy-MM-dd"` é uma data de calendário pura: a volta ao início do dia
    /// muda de instante conforme o fuso, mas o texto não muda — inclusive nas
    /// pontas do mapa (Auckland e Honolulu).
    @Test func diaDoCalendarioFazIdaEVoltaNasPontasDoMapa() throws {
        for nome in ["America/Sao_Paulo", "Europe/Paris", "Pacific/Auckland", "Pacific/Honolulu"] {
            let cal = try calendario(nome)
            let inicio = try #require(DiaDoCalendario.inicioDoDia(de: "2024-02-29", calendario: cal))
            #expect(DiaDoCalendario.texto(de: inicio, calendario: cal) == "2024-02-29", "\(nome)")
        }
    }

    /// Como no Android, texto fora do formato nunca é normalizado para outra data.
    @Test(arguments: ["2024-02-30", "2024-2-29", "29/02/2024", "2024-02-29T00:00:00Z"])
    func diaDoCalendarioRecusaTextoForaDoFormato(texto: String) throws {
        let cal = try calendario("America/Sao_Paulo")
        #expect(DiaDoCalendario.inicioDoDia(de: texto, calendario: cal) == nil)
    }

    /// A data da fatura é dia de calendário: data inexistente ou com largura
    /// errada não vira outra data silenciosamente.
    @Test(arguments: ["2026-02-30", "2026-7-21"])
    func compraDaFaturaRecusaDataDeCalendarioInvalida(texto: String) {
        let json = """
        {"compras":[{"indice":0,"data":"\(texto)","descricao":"COMPRA","valor":1}]}
        """
        #expect(throws: DecodingError.self) {
            _ = try DatasDaAPI.decoder().decode(FaturaLida.self, from: utf8(json))
        }
    }

    /// O mesmo formato estrito vale para fechamento/vencimento, não só para a compra.
    @Test func fechamentoDaFaturaRecusaDataForaDoFormato() {
        let json = #"{"fechamento":"2026-7-25","compras":[]}"#
        #expect(throws: DecodingError.self) {
            _ = try DatasDaAPI.decoder().decode(FaturaLida.self, from: utf8(json))
        }
    }

    /// A contagem da viagem inclui os dois limites (decisão de 08/11/2026) e
    /// não muda em virada de mês/ano, ano bissexto ou horário de verão.
    @Test func contagemDeDiasIncluiIdaEVoltaNasViradas() throws {
        let utc = try calendario("UTC")
        func data(_ ano: Int, _ mes: Int, _ dia: Int, _ cal: Calendar) throws -> Date {
            try #require(cal.date(from: DateComponents(year: ano, month: mes, day: dia)))
        }

        #expect(utc.datesBetween(try data(2026, 9, 1, utc), and: try data(2026, 9, 7, utc)) == 7)
        #expect(utc.datesBetween(try data(2024, 2, 27, utc), and: try data(2024, 2, 29, utc)) == 3)
        #expect(utc.datesBetween(try data(2026, 12, 31, utc), and: try data(2027, 1, 1, utc)) == 2)

        let novaIorque = try calendario("America/New_York")
        // 08/03/2026 começa o horário de verão: 07/03 a 09/03 continuam sendo 3 dias.
        #expect(novaIorque.datesBetween(try data(2026, 3, 7, novaIorque), and: try data(2026, 3, 9, novaIorque)) == 3)
    }
}
