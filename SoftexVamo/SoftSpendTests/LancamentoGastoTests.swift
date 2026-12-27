import Testing
import Foundation
import UIKit
import SwiftData
@testable import SoftSpend

private func portaoChegou(_ portao: Portao, tentativas: Int = 200) async -> Bool {
    for _ in 0..<tentativas {
        if await portao.jaChegou { return true }
        do {
            try await Task.sleep(nanoseconds: 10_000_000)
        } catch {
            return false
        }
    }
    return await portao.jaChegou
}

private func esperarAte(_ condicao: @escaping @MainActor () -> Bool, tentativas: Int = 200) async -> Bool {
    for _ in 0..<tentativas {
        if condicao() { return true }
        do {
            try await Task.sleep(nanoseconds: 10_000_000)
        } catch {
            return false
        }
    }
    return condicao()
}

/// Trava síncrona da abertura injetada: ela roda na task destacada, então
/// bloquear esta trava não congela o MainActor do teste. A espera da chegada
/// vai para uma fila do Dispatch para não ocupar uma thread do Swift
/// Concurrency, e o prazo é folgado porque no Mac do CI uma task paralela
/// pode levar dezenas de segundos para começar.
nonisolated private final class TravaDeAberturaDeArquivo: @unchecked Sendable {
    private static let prazo = DispatchTimeInterval.seconds(120)
    private let chegou = DispatchSemaphore(value: 0)
    private let liberado = DispatchSemaphore(value: 0)

    func marcarChegada() {
        chegou.signal()
    }

    func segurar() {
        marcarChegada()
        _ = liberado.wait(timeout: .now() + Self.prazo)
    }

    func aguardarChegada() async -> Bool {
        await withCheckedContinuation { continuacao in
            DispatchQueue.global().async {
                continuacao.resume(returning: self.chegou.wait(timeout: .now() + Self.prazo) == .success)
            }
        }
    }

    func liberar() {
        liberado.signal()
    }
}

/// Abertura falsa com respostas prontas e travas por chamada, para testar as
/// corridas sem depender do tempo real de leitura do arquivo.
nonisolated private final class AberturaDeArquivoFalsa: @unchecked Sendable {
    private let lock = NSLock()
    private let respostas: [NotaFiscal.Arquivo]
    private let segurarChamadas: Set<Int>
    private let travas: [TravaDeAberturaDeArquivo]
    private var chamadas = 0
    private var foraDoMainActor = false

    init(respostas: [NotaFiscal.Arquivo], segurarChamadas: Set<Int> = []) {
        precondition(!respostas.isEmpty)
        self.respostas = respostas
        self.segurarChamadas = segurarChamadas
        self.travas = respostas.map { _ in TravaDeAberturaDeArquivo() }
    }

    func abrir(_: URL) -> NotaFiscal.Arquivo {
        let indice = lock.withLock {
            let indice = min(chamadas, respostas.count - 1)
            chamadas += 1
            foraDoMainActor = foraDoMainActor || !Thread.isMainThread
            return indice
        }
        if segurarChamadas.contains(indice) {
            travas[indice].segurar()
        } else {
            travas[indice].marcarChegada()
        }
        return respostas[indice]
    }

    func aguardarChegada(naChamada indice: Int) async -> Bool {
        guard respostas.indices.contains(indice) else { return false }
        return await travas[indice].aguardarChegada()
    }

    func liberar(chamada indice: Int) {
        travas[indice].liberar()
    }

    var chamadasFeitas: Int {
        lock.withLock { chamadas }
    }

    var executouForaDoMainActor: Bool {
        lock.withLock { foraDoMainActor }
    }
}

/// Registro thread-safe da thread em que a codificação injetada rodou: o
/// closure `@Sendable` não pode escrever num `var` do teste diretamente.
nonisolated private final class RegistroDeThreadDaCodificacao: @unchecked Sendable {
    private let lock = NSLock()
    private var foraDoMainActor = false

    func marcar() {
        let fora = !Thread.isMainThread
        lock.lock()
        foraDoMainActor = foraDoMainActor || fora
        lock.unlock()
    }

    var executouForaDoMainActor: Bool {
        lock.lock()
        defer { lock.unlock() }
        return foraDoMainActor
    }
}

@MainActor
private final class LeituraFalsa {
    let portao = Portao()
    let fim = Portao()
    let titulo: String
    let valor: Decimal
    let categoria: Categoria

    init(titulo: String, valor: Decimal, categoria: Categoria) {
        self.titulo = titulo
        self.valor = valor
        self.categoria = categoria
    }

    func ler(
        _ aplicar: @MainActor (_ titulo: String?, _ valor: Decimal?, _ categoria: Categoria?) -> Void
    ) async -> String? {
        await portao.esperar()
        if !Task.isCancelled {
            aplicar(titulo, valor, categoria)
        }
        await fim.esperar()
        return nil
    }
}

/// `.serialized` porque os testes de leitura mexem na chave real de
/// consentimento (mesmo cuidado de `BloqueiosAssinaturaTests`: guarda e
/// restaura).
@Suite(.serialized)
@MainActor
struct LancamentoGastoTests {
    func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    func valor(_ texto: String) -> Decimal {
        let r = RascunhoGasto(dia: nil)
        r.valorTexto = texto
        return r.valor
    }

    /// O teclado decimal digita "." em aparelhos em inglês e "," em pt-BR.
    @Test func valorAceitaPontoEVirgula() {
        #expect(valor("43.10") == dec("43.10"))
        #expect(valor("43,10") == dec("43.10"))
        #expect(valor("43.1") == dec("43.1"))
        #expect(valor("1.234,56") == dec("1234.56"))
    }

    @Test func valorArredondaEInvalidoVale0() {
        #expect(valor("12,345") == dec("12.35"))
        #expect(valor("") == 0)
        #expect(valor("abc") == 0)
    }

    @Test func valorColadoEmFormatoAmericanoViraMilhares() {
        let r = RascunhoGasto(dia: nil)
        r.valorTexto = "1,234.56"

        #expect(r.valorDigitado == dec("1234.56"))
    }

    /// Título só com espaços ou quebra de linha (colado da notificação, por
    /// exemplo) não libera o Salvar: antes `podeSalvar` aparava só
    /// `.whitespaces`, o envio aparava com `.whitespacesAndNewlines` e o
    /// servidor devolvia 422, deixando o gasto retentando com backoff.
    @Test func tituloSoComEspacosOuQuebraDeLinhaNaoLiberaSalvar() {
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 100))
        r.valorTexto = "10,00"

        r.titulo = "\n"
        #expect(r.podeSalvar == false)
        r.titulo = "  "
        #expect(r.podeSalvar == false)
        r.titulo = " \n "
        #expect(r.podeSalvar == false)

        r.titulo = "Almoço"
        #expect(r.podeSalvar == true)
    }

    // MARK: - Teto de valor do servidor

    /// `max_digits=10, decimal_places=2` no `valor` do gasto: R$ 99.999.999,99
    /// salva; acima o servidor devolve 422 e o gasto retentaria para sempre,
    /// então o Salvar desliga e o motivo aparece no formulário.
    @Test func valorNoTetoDoServidorLiberaSalvar() {
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 100))
        r.titulo = "Almoço"
        r.valorTexto = "99.999.999,99"

        #expect(r.podeSalvar == true)
        #expect(r.erroValor == nil)
    }

    @Test func valorAcimaDoTetoDoServidorBloqueiaEAvisa() {
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 100))
        r.titulo = "Almoço"
        r.valorTexto = "100.000.000,00"

        #expect(r.podeSalvar == false)
        #expect(r.erroValor == "O valor máximo é R$ 99.999.999,99")
    }

    @Test func valorOriginalAcimaDoTetoBloqueiaMesmoComReaisDentro() {
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 100), moeda: "COP")
        r.titulo = "Artesanato"
        r.valorTexto = "12.000.000.000"
        r.editarCotacao("0,0014")

        #expect(r.valor == dec("16800000"))
        #expect(r.podeSalvar == false)
        #expect(r.erroValor == "O valor máximo é 9.999.999.999,99")
    }

    @Test func valorOriginalNoTetoDoServidorLiberaSalvar() {
        let r = RascunhoGasto(dia: DiaSoftex(data: .now, saldo: 100), moeda: "COP")
        r.titulo = "Artesanato"
        r.valorTexto = "9.999.999.999,99"
        r.editarCotacao("0,0001")

        #expect(r.valorDigitado == LimiteValor.maximoOriginal)
        #expect(r.valor == dec("1000000"))
        #expect(r.podeSalvar == true)
        #expect(r.erroValor == nil)
    }

    // MARK: - Leitura por IA (costuras lerLocal/extrair)

    /// Liga `Consentimento.leituraAutomatica` (chave real de `.standard`) e
    /// devolve o restaurador, como `BloqueiosAssinaturaTests.permitirLeitura`.
    private func permitirLeitura() -> () -> Void {
        let padrao = UserDefaults.standard
        let salvo = padrao.object(forKey: Consentimento.chave)
        Consentimento.leituraAutomatica = true
        return {
            if let salvo { padrao.set(salvo, forKey: Consentimento.chave) }
            else { padrao.removeObject(forKey: Consentimento.chave) }
        }
    }

    /// PNG 8x8: `comprimirParaOCR` devolve dados para ela (`UIImage()` não tem).
    private func imagemTeste() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    /// Acesso desconhecido (estado nunca carregado) deixa a leitura passar
    /// (§3.5): quem decide no envio é o servidor.
    private func acessoLivre() -> AssinaturaViewModel {
        AssinaturaViewModel(
            loja: FakeLojaAssinatura(), api: FakeAssinaturaAPI(),
            usuarioLogado: { "usuario-1" }, sincronizar: {}
        )
    }

    private func arquivoPdfTemporario() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nota-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4\n".utf8).write(to: url)
        return url
    }

    @Test func removerComprovanteCancelaLeituraEmAndamento() async {
        let restaurar = permitirLeitura()
        defer { restaurar() }
        let leitura = LeituraFalsa(titulo: "Padaria", valor: 10, categoria: .ALIMENTACAO)
        let rascunho = RascunhoGasto(dia: nil, lerComprovante: { _, aplicar in
            return await leitura.ler(aplicar)
        })

        rascunho.receberImagem(imagemTeste(), ler: true)

        #expect(await portaoChegou(leitura.portao))
        #expect(rascunho.lendo)
        rascunho.removerComprovante()
        #expect(rascunho.lendo == false)

        await leitura.portao.liberar()
        #expect(await portaoChegou(leitura.fim))
        await leitura.fim.liberar()

        #expect(rascunho.titulo == "")
        #expect(rascunho.valorTexto == "")
        #expect(rascunho.lendo == false)
    }

    @Test func trocarPorPdfCancelaLeituraEmAndamento() async throws {
        let restaurar = permitirLeitura()
        defer { restaurar() }
        let url = try arquivoPdfTemporario()
        defer { try? FileManager.default.removeItem(at: url) }
        let leitura = LeituraFalsa(titulo: "Padaria", valor: 10, categoria: .ALIMENTACAO)
        let rascunho = RascunhoGasto(dia: nil, lerComprovante: { _, aplicar in
            return await leitura.ler(aplicar)
        })

        rascunho.receberImagem(imagemTeste(), ler: true)
        #expect(await portaoChegou(leitura.portao))

        rascunho.receberArquivo(url, ler: true)
        if let aberturaEmAndamento = rascunho.tarefaAberturaArquivo {
            _ = await aberturaEmAndamento.value
        }
        #expect(rascunho.comprovanteEhPdf)
        #expect(rascunho.lendo == false)

        await leitura.portao.liberar()
        #expect(await portaoChegou(leitura.fim))
        await leitura.fim.liberar()

        #expect(rascunho.titulo == "")
        #expect(rascunho.valorTexto == "")
        #expect(rascunho.lendo == false)
    }

    @Test func abrirArquivoEscolhidoRodaForaDoMainActor() async throws {
        let abertura = AberturaDeArquivoFalsa(
            respostas: [.pdf(Data([1, 2, 3]))], segurarChamadas: [0]
        )
        let rascunho = RascunhoGasto(dia: nil, abrirArquivo: { url in abertura.abrir(url) })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nota-injetada.pdf")

        rascunho.receberArquivo(url, ler: false)
        let aberturaEmAndamento = try #require(rascunho.tarefaAberturaArquivo)
        #expect(await abertura.aguardarChegada(naChamada: 0))
        abertura.liberar(chamada: 0)
        _ = await aberturaEmAndamento.value

        #expect(abertura.executouForaDoMainActor)
    }

    @Test func arquivoRemovidoDuranteAberturaNaoEntra() async throws {
        let abertura = AberturaDeArquivoFalsa(
            respostas: [.imagem(imagemTeste())], segurarChamadas: [0]
        )
        let rascunho = RascunhoGasto(dia: nil, abrirArquivo: { url in abertura.abrir(url) })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nota-injetada.png")

        rascunho.receberArquivo(url, ler: false)
        let aberturaEmAndamento = try #require(rascunho.tarefaAberturaArquivo)
        #expect(await abertura.aguardarChegada(naChamada: 0))
        rascunho.removerComprovante()
        abertura.liberar(chamada: 0)
        _ = await aberturaEmAndamento.value

        #expect(rascunho.imagem == nil)
        #expect(rascunho.dadosComprovante == nil)
        #expect(rascunho.temComprovante == false)
    }

    @Test func doisArquivosSeguidosFicaOSegundo() async throws {
        let pdfSegundo = Data([4, 5, 6])
        let abertura = AberturaDeArquivoFalsa(
            respostas: [.imagem(imagemTeste()), .pdf(pdfSegundo)], segurarChamadas: [0]
        )
        let rascunho = RascunhoGasto(dia: nil, abrirArquivo: { url in abertura.abrir(url) })
        let primeiro = FileManager.default.temporaryDirectory.appendingPathComponent("primeira.png")
        let segundo = FileManager.default.temporaryDirectory.appendingPathComponent("segundo.pdf")

        rascunho.receberArquivo(primeiro, ler: false)
        let aberturaPrimeiro = try #require(rascunho.tarefaAberturaArquivo)
        #expect(await abertura.aguardarChegada(naChamada: 0))

        rascunho.receberArquivo(segundo, ler: false)
        let aberturaSegundo = try #require(rascunho.tarefaAberturaArquivo)
        #expect(await abertura.aguardarChegada(naChamada: 1))
        _ = await aberturaSegundo.value
        #expect(rascunho.dadosComprovante == pdfSegundo)

        abertura.liberar(chamada: 0)
        _ = await aberturaPrimeiro.value

        #expect(abertura.chamadasFeitas == 2)
        #expect(rascunho.dadosComprovante == pdfSegundo)
        #expect(rascunho.mime == "application/pdf")
        #expect(rascunho.imagem == nil)
    }

    @Test func pdfEscolhidoChegaComMimeApplicationPdf() async throws {
        let url = try arquivoPdfTemporario()
        defer { try? FileManager.default.removeItem(at: url) }
        let dadosEsperados = try Data(contentsOf: url)
        let rascunho = RascunhoGasto(dia: nil)

        rascunho.receberArquivo(url, ler: false)
        if let aberturaEmAndamento = rascunho.tarefaAberturaArquivo {
            _ = await aberturaEmAndamento.value
        }

        #expect(rascunho.comprovanteEhPdf)
        #expect(rascunho.mime == "application/pdf")
        #expect(rascunho.dadosComprovante == dadosEsperados)
        #expect(rascunho.imagem == nil)
    }

    @Test func salvarLogoDepoisDeEscolherPdfGravaComANota() async throws {
        let cenario = try cenarioDeLancamento()
        let pdf = Data([7, 8, 9])
        let abertura = AberturaDeArquivoFalsa(respostas: [.pdf(pdf)], segurarChamadas: [0])
        let rascunho = RascunhoGasto(dia: cenario.dia, abrirArquivo: { url in abertura.abrir(url) })
        rascunho.titulo = "Almoço"
        rascunho.valorTexto = "25,00"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nota-injetada.pdf")

        rascunho.receberArquivo(url, ler: false)
        let aberturaEmAndamento = try #require(rascunho.tarefaAberturaArquivo)
        #expect(await abertura.aguardarChegada(naChamada: 0))
        let vm = cenario.vm
        let salvamento = Task { try await rascunho.salvar(em: vm) }
        #expect(await esperarAte { rascunho.salvando })
        #expect(try cenario.ctx.fetch(FetchDescriptor<GastosDia>()).isEmpty)

        abertura.liberar(chamada: 0)
        try await salvamento.value
        _ = await aberturaEmAndamento.value

        let gastos = try cenario.ctx.fetch(FetchDescriptor<GastosDia>())
        let gasto = try #require(gastos.first)
        #expect(gastos.count == 1)
        #expect(gasto.comprovanteMime == "application/pdf")
        let notaGravada = try #require(try gasto.lerComprovante(crypto: cenario.crypto))
        #expect(notaGravada == pdf)
    }

    @Test func erroDeArquivoNaoPerdeFotoEmCodificacaoAoSalvar() async throws {
        let cenario = try cenarioDeLancamento()
        let foto = imagemTeste()
        let dadosEsperados = try #require(NotaFiscal.codificar(foto))
        let portaoCodificacao = Portao()
        let abertura = AberturaDeArquivoFalsa(
            respostas: [.erro("arquivo inválido")], segurarChamadas: [0]
        )
        let rascunho = RascunhoGasto(
            dia: cenario.dia,
            abrirArquivo: { url in abertura.abrir(url) },
            codificarComprovante: { _ in
                await portaoCodificacao.esperar()
                return dadosEsperados
            }
        )
        rascunho.titulo = "Almoço"
        rascunho.valorTexto = "25,00"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("arquivo-invalido.pdf")

        rascunho.receberImagem(foto, ler: false)
        let codificacao = try #require(rascunho.tarefaPreparacaoComprovante)
        #expect(await portaoChegou(portaoCodificacao))

        rascunho.receberArquivo(url, ler: false)
        let aberturaEmAndamento = try #require(rascunho.tarefaAberturaArquivo)
        #expect(await abertura.aguardarChegada(naChamada: 0))
        abertura.liberar(chamada: 0)
        _ = await aberturaEmAndamento.value
        #expect(rascunho.aviso == "arquivo inválido")
        #expect(rascunho.imagem === foto)
        #expect(rascunho.dadosComprovante == nil)
        #expect(rascunho.tarefaPreparacaoComprovante != nil)

        let vm = cenario.vm
        let salvamento = Task { try await rascunho.salvar(em: vm) }
        #expect(await esperarAte { rascunho.salvando })
        #expect(try cenario.ctx.fetch(FetchDescriptor<GastosDia>()).isEmpty)

        await portaoCodificacao.liberar()
        try await salvamento.value
        _ = await codificacao.value

        let gastos = try cenario.ctx.fetch(FetchDescriptor<GastosDia>())
        let gasto = try #require(gastos.first)
        #expect(gastos.count == 1)
        #expect(gasto.comprovanteMime == "image/jpeg")
        let notaGravada = try #require(try gasto.lerComprovante(crypto: cenario.crypto))
        #expect(notaGravada == dadosEsperados)
    }

    @Test func trocarFotoNaoAplicaLeituraCanceladaDaAnterior() async {
        let restaurar = permitirLeitura()
        defer { restaurar() }
        let leituraA = LeituraFalsa(titulo: "Nota A", valor: 10, categoria: .ALIMENTACAO)
        let leituraB = LeituraFalsa(titulo: "Nota B", valor: 20, categoria: .TRANSPORTE)
        var chamadas = 0
        let rascunho = RascunhoGasto(dia: nil, lerComprovante: { _, aplicar in
            chamadas += 1
            let leitura = chamadas == 1 ? leituraA : leituraB
            return await leitura.ler(aplicar)
        })

        rascunho.receberImagem(imagemTeste(), ler: true)
        #expect(await portaoChegou(leituraA.portao))
        rascunho.receberImagem(imagemTeste(), ler: true)
        #expect(await portaoChegou(leituraB.portao))

        await leituraB.portao.liberar()
        #expect(await portaoChegou(leituraB.fim))
        await leituraB.fim.liberar()

        await leituraA.portao.liberar()
        #expect(await portaoChegou(leituraA.fim))
        await leituraA.fim.liberar()

        #expect(chamadas == 2)
        #expect(rascunho.titulo == "Nota B")
        #expect(rascunho.valor == 20)
        #expect(rascunho.categoria == .TRANSPORTE)
    }

    @Test func leituraCanceladaDuranteLocalNaoAplicaResultado() async {
        let restaurar = permitirLeitura()
        defer { restaurar() }
        let portao = Portao()
        var aplicacoes = 0

        let tarefa: Task<String?, Never> = Task {
            await LeituraComprovante.ler(
                imagemTeste(), acesso: acessoLivre(),
                lerLocal: { _ in
                    await portao.esperar()
                    return GastoLocalExtraido(titulo: "Padaria", valor: 10, categoria: .ALIMENTACAO)
                },
                extrair: { _ in
                    GastoExtraidoResponse(titulo: "Servidor", valor: 30, categoria: .ALIMENTACAO)
                },
                aplicar: { _, _, _ in
                    aplicacoes += 1
                }
            )
        }

        #expect(await portaoChegou(portao))
        tarefa.cancel()
        await portao.liberar()
        let aviso = await tarefa.value

        #expect(aviso == nil)
        #expect(aplicacoes == 0)
    }

    /// 429 `daily_ai_limit` (teto diário, limite_ia.py): aviso próprio, e a
    /// leitura feita no aparelho antes da chamada fica nos campos.
    @Test func limiteDiarioIAAvisaEMantemLeituraLocal() async {
        let restaurar = permitirLeitura()
        defer { restaurar() }
        var tituloAplicado: String?
        var valorAplicado: Decimal?

        let aviso = await LeituraComprovante.ler(
            imagemTeste(), acesso: acessoLivre(),
            lerLocal: { _ in
                GastoLocalExtraido(titulo: "Padaria", valor: 10, categoria: .ALIMENTACAO)
            },
            extrair: { _ in
                throw APIError.serverError(
                    message: "daily_ai_limit", requestId: "-", statusCode: 429)
            },
            aplicar: { titulo, valor, _ in
                tituloAplicado = titulo
                valorAplicado = valor
            }
        )

        #expect(aviso == LeituraComprovante.avisoLimiteDiarioIA)
        // Os campos da leitura no aparelho não foram apagados pelo 429.
        #expect(tituloAplicado == "Padaria")
        #expect(valorAplicado == 10)
    }

    /// Outro 429 (por minuto, slowapi) mantém o aviso genérico.
    @Test func outro429MantemAvisoGenerico() async {
        let restaurar = permitirLeitura()
        defer { restaurar() }

        let aviso = await LeituraComprovante.ler(
            imagemTeste(), acesso: acessoLivre(),
            lerLocal: { _ in GastoLocalExtraido() },
            extrair: { _ in
                throw APIError.serverError(
                    message: "Rate limit exceeded: 20 per 1 minute",
                    requestId: "-", statusCode: 429)
            },
            aplicar: { _, _, _ in }
        )

        #expect(aviso == "Não foi possível ler o comprovante. Preencha os campos.")
    }

    // MARK: - NotaFiscal.codificar

    /// Imagem só de ruído em tons de cinza: o JPEG quase não comprime e,
    /// sem canal de croma, o tamanho não depende do subsampling do encoder —
    /// ~0,4 B/px em qualidade baixa, então 6000² (~36 MP) passa do teto.
    private func imagemDeRuido(lado: Int) -> UIImage {
        imagemDeRuido(largura: lado, altura: lado)
    }

    private func imagemDeRuido(largura: Int, altura: Int) -> UIImage {
        var bytes = [UInt8](repeating: 0, count: largura * altura)
        arc4random_buf(&bytes, bytes.count)
        let provedor = CGDataProvider(data: Data(bytes) as CFData)!
        let imagem = CGImage(
            width: largura, height: altura,
            bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: largura,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provedor,
            decode: nil, shouldInterpolate: true,
            intent: .defaultIntent
        )!
        return UIImage(cgImage: imagem)
    }

    /// Foto que nem na qualidade 0,4 cabe no teto: `codificar` reduz a
    /// resolução em passos de 0,75 até o JPEG ficar abaixo de 9 MB — e o
    /// resultado continua sendo uma imagem válida (era o buraco em que a
    /// nota de 5–9 MB nunca subia: o app mandava e o servidor dava 413).
    @Test func notaQueNaoCabeNaMenorQualidadeDesceResolucao() throws {
        let original = imagemDeRuido(lado: 6000)
        // Pré-condição do cenário: o ruído passa do teto mesmo na qualidade mínima.
        let piorQualidade = try #require(original.jpegData(compressionQuality: 0.4))
        #expect(piorQualidade.count > NotaFiscal.tamanhoMaximo)

        let dados = try #require(NotaFiscal.codificar(original))

        #expect(dados.count <= NotaFiscal.tamanhoMaximo)
        let decodificada = try #require(UIImage(data: dados))
        #expect(decodificada.size.width < original.size.width)
        #expect(decodificada.size.height < original.size.height)
    }

    /// Foto de 48 MP no caminho usado pelo app: a costura registra a thread
    /// real em que `codificar` rodou. O JPEG final precisa continuar sob o
    /// teto de 9 MB do upload.
    @Test func codificarNotaDe48MPRodaForaDoMainActorECabeNoTeto() async throws {
        let original = imagemDeRuido(largura: 8000, altura: 6000)
        let registro = RegistroDeThreadDaCodificacao()

        let codificada = await NotaFiscal.codificarEmSegundoPlano(
            NotaFiscal.ImagemParaProcessamento(imagem: original),
            processar: { imagem in
                registro.marcar()
                return NotaFiscal.codificar(imagem)
            }
        )
        let dados = try #require(codificada)

        #expect(registro.executouForaDoMainActor)
        #expect(dados.count <= NotaFiscal.tamanhoMaximo)
        let decodificada = try #require(UIImage(data: dados))
        #expect(decodificada.size.width < original.size.width)
    }

    /// Nota que já cabe: só a conversão para JPEG, sem perda de resolução.
    @Test func notaPequenaMantemResolucao() throws {
        let original = imagemDeRuido(lado: 120)

        let dados = try #require(NotaFiscal.codificar(original))
        let decodificada = try #require(UIImage(data: dados))

        #expect(decodificada.size == original.size)
    }

    // MARK: - Cenário de gravação local e foto que não vira JPEG

    private func cenarioDeLancamento() throws -> (
        container: ModelContainer, ctx: ModelContext, ciclo: CicloSoftex, dia: DiaSoftex,
        vm: CiclosViewModel, crypto: ComprovanteCrypto
    ) {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            valor_total: 200, gasto_total: 0,
            periodo: "01/09 - 02/09", diaria: 100, titulo: "Cuiabá, MT", dias: []
        )
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        let dia = DiaSoftex(dia: DiaCivil.de("2026-09-01"), saldo: 100)
        dia.backendId = 50
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo
        try ctx.save()

        let crypto = ComprovanteCrypto(armazem: ArmazemDeChaveFalso())
        let vm = CiclosViewModel(
            estaConectado: { false },
            observarRede: false,
            crypto: crypto
        )
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.replanejarLembretes = { _, _ in }
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return (container, ctx, ciclo, dia, vm, crypto)
    }

    /// Foto com miniatura na tela cujo JPEG não sai (`jpegData` devolveu `nil`,
    /// aqui pelo codificador falso): o gasto novo não grava sem a nota.
    @Test func fotoQueNaoViraJPEGImpedeGastoNovoSemNota() async throws {
        let cenario = try cenarioDeLancamento()
        let rascunho = RascunhoGasto(dia: cenario.dia, codificarComprovante: { _ in nil })
        rascunho.titulo = "Táxi"
        rascunho.valorTexto = "32,00"
        rascunho.receberImagem(imagemTeste(), ler: false)

        #expect(rascunho.iniciarSalvamento())
        do {
            try await rascunho.salvar(em: cenario.vm)
            Issue.record("esperava FotoNaoCodificou")
        } catch let erro as FotoNaoCodificou {
            #expect(erro.localizedDescription == "Não foi possível ler a imagem do comprovante.")
        } catch {
            Issue.record("salvar lançou outro erro")
        }

        #expect(rascunho.salvando == false)
        #expect(try cenario.ctx.fetch(FetchDescriptor<GastosDia>()).isEmpty)
        #expect(cenario.ciclo.gasto_total == 0)
        #expect(cenario.dia.saldo == 100)
    }

    /// Mesma falha na edição: o erro sai antes do `editGasto`, então título,
    /// valor, saldos e estado de envio ficam como estavam.
    @Test func fotoQueNaoViraJPEGNaEdicaoNaoMudaGasto() async throws {
        let cenario = try cenarioDeEdicao()
        var escritas = 0
        cenario.vm.replanejarLembretes = { _, _ in escritas += 1 }
        let rascunho = RascunhoGasto(editando: cenario.gasto, codificarComprovante: { _ in nil })
        rascunho.titulo = "Jantar"
        rascunho.valorTexto = "40,00"
        rascunho.receberImagem(imagemTeste(), ler: false)

        #expect(rascunho.iniciarSalvamento())
        await #expect(throws: FotoNaoCodificou.self) {
            try await rascunho.salvar(em: cenario.vm)
        }

        #expect(rascunho.salvando == false)
        #expect(cenario.gasto.titulo == "Almoço")
        #expect(cenario.gasto.valor == 25)
        #expect(cenario.gasto.syncStatus == .synced)
        #expect(cenario.gasto.comprovanteDataCriptografado == nil)
        #expect(cenario.vm.atualCiclo.gasto_total == 25)
        #expect(cenario.dia.saldo == 75)
        #expect(escritas == 0)
    }

    /// A miniatura que já era da nota salva não é uma foto nova: editar outro
    /// campo não recodifica nem esbarra na recusa, mesmo com o codificador falso.
    @Test func edicaoComMiniaturaDaNotaSalvaSemTrocarFotoSalvaNormalmente() async throws {
        let cenario = try cenarioDeEdicao()
        cenario.vm.replanejarLembretes = { _, _ in }
        cenario.gasto.comprovanteUrl = "https://example.com/nota.jpg"
        try cenario.ctx.save()
        let rascunho = RascunhoGasto(
            editando: cenario.gasto, imagemComprovante: imagemTeste(),
            codificarComprovante: { _ in nil }
        )
        rascunho.titulo = "Jantar"

        #expect(rascunho.iniciarSalvamento())
        try await rascunho.salvar(em: cenario.vm)

        #expect(cenario.gasto.titulo == "Jantar")
        #expect(cenario.gasto.comprovanteUrl == "https://example.com/nota.jpg")
    }

    /// O formulário continua aberto depois do erro; sem a foto, o mesmo gasto
    /// pode ser gravado sem comprovante (a pessoa escolheu ficar sem a nota).
    @Test func depoisDeRemoverFotoQueNaoViraJPEGSalvarGravaSemNota() async throws {
        let cenario = try cenarioDeLancamento()
        let rascunho = RascunhoGasto(dia: cenario.dia, codificarComprovante: { _ in nil })
        rascunho.titulo = "Táxi"
        rascunho.valorTexto = "32,00"
        rascunho.receberImagem(imagemTeste(), ler: false)

        #expect(rascunho.iniciarSalvamento())
        await #expect(throws: FotoNaoCodificou.self) {
            try await rascunho.salvar(em: cenario.vm)
        }
        #expect(try cenario.ctx.fetch(FetchDescriptor<GastosDia>()).isEmpty)

        rascunho.removerComprovante()
        #expect(rascunho.iniciarSalvamento())
        try await rascunho.salvar(em: cenario.vm)

        let gasto = try #require(try cenario.ctx.fetch(FetchDescriptor<GastosDia>()).first)
        #expect(gasto.titulo == "Táxi")
        #expect(gasto.valor == 32)
        #expect(gasto.comprovanteDataCriptografado == nil)
        #expect(cenario.ciclo.gasto_total == 32)
    }

    /// Com o codificador de produção, a espera do Salvar termina com o JPEG no
    /// rascunho e o gasto grava a nota cifrada, como antes.
    @Test func fotoQueViraJPEGGravaGastoComNota() async throws {
        let cenario = try cenarioDeLancamento()
        let rascunho = RascunhoGasto(dia: cenario.dia)
        rascunho.titulo = "Táxi"
        rascunho.valorTexto = "32,00"
        rascunho.receberImagem(imagemTeste(), ler: false)

        #expect(rascunho.iniciarSalvamento())
        try await rascunho.salvar(em: cenario.vm)

        let gasto = try #require(try cenario.ctx.fetch(FetchDescriptor<GastosDia>()).first)
        #expect(gasto.comprovanteMime == "image/jpeg")
        let dados = try #require(try gasto.lerComprovante(crypto: cenario.crypto))
        #expect(UIImage(data: dados) != nil)
    }

    // MARK: - Gasto apagado no meio da edição

    private func cenarioDeEdicao() throws -> (
        container: ModelContainer, ctx: ModelContext, dia: DiaSoftex,
        gasto: GastosDia, vm: CiclosViewModel
    ) {
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        let ctx = ModelContext(container)
        let ciclo = CicloSoftex(
            valor_total: 200, gasto_total: 25,
            periodo: "01/09 - 02/09", diaria: 100, titulo: "Cuiabá, MT", dias: []
        )
        ciclo.backendId = 7
        ciclo.syncStatus = .synced
        ctx.insert(ciclo)
        let dia = DiaSoftex(dia: DiaCivil.de("2026-09-01"), saldo: 75)
        dia.backendId = 50
        dia.syncStatus = .synced
        ctx.insert(dia)
        dia.ciclo = ciclo
        let gasto = GastosDia(valor: 25, titulo: "Almoço", categoria: .ALIMENTACAO, dia: dia)
        gasto.backendId = 60
        gasto.syncStatus = .synced
        ctx.insert(gasto)
        try ctx.save()

        let vm = CiclosViewModel(
            estaConectado: { false },
            observarRede: false,
            crypto: ComprovanteCrypto(armazem: ArmazemDeChaveFalso())
        )
        vm.modelContext = ctx
        vm.pedirEnvio = {}
        vm.allCiclos = [ciclo]
        vm.atualCiclo = ciclo
        return (container, ctx, dia, gasto, vm)
    }

    private func rascunhoDeEdicao(_ gasto: GastosDia) -> RascunhoGasto {
        let rascunho = RascunhoGasto(editando: gasto)
        rascunho.titulo = "Jantar"
        rascunho.valorTexto = "40,00"
        rascunho.dadosComprovante = Data([1, 2, 3])
        return rascunho
    }

    /// A leitura da viagem tirou o gasto enquanto o formulário estava aberto:
    /// o Salvar avisa em vez de fechar como se tivesse gravado.
    @Test func salvarEdicaoDeGastoJaApagadoLancaGastoApagado() async throws {
        let cenario = try cenarioDeEdicao()
        let rascunho = rascunhoDeEdicao(cenario.gasto)
        cenario.ctx.delete(cenario.gasto)
        try cenario.ctx.save()

        await #expect(throws: GastoApagado.self) {
            try await rascunho.salvar(em: cenario.vm)
        }
    }

    /// A exclusão chega na estreita janela depois do `editGasto` e antes da
    /// nota: mesmo assim o erro não vira `FalhaComprovante`.
    @Test func salvarComGastoApagadoAntesDaNotaLancaGastoApagado() async throws {
        let cenario = try cenarioDeEdicao()
        var apagou = false
        cenario.vm.replanejarLembretes = { _, _ in
            guard !apagou else { return }
            apagou = true
            cenario.gasto.deletadoEm = .now
        }

        await #expect(throws: GastoApagado.self) {
            try await rascunhoDeEdicao(cenario.gasto).salvar(em: cenario.vm)
        }
    }

    private func salvarMostrandoAviso(_ rascunho: RascunhoGasto, vm: CiclosViewModel) async {
        do {
            try await rascunho.salvar(em: vm)
        } catch {
            rascunho.aviso = error.localizedDescription
        }
    }

    @Test func mesmoAvisoEmDoisSalvamentosContaCadaTentativa() async throws {
        let cenario = try cenarioDeEdicao()
        let rascunho = rascunhoDeEdicao(cenario.gasto)
        cenario.ctx.delete(cenario.gasto)
        try cenario.ctx.save()

        await salvarMostrandoAviso(rascunho, vm: cenario.vm)
        #expect(rascunho.aviso == "Este gasto foi apagado. A edição não foi salva.")
        #expect(rascunho.tentativasComErro == 1)

        await salvarMostrandoAviso(rascunho, vm: cenario.vm)
        #expect(rascunho.aviso == "Este gasto foi apagado. A edição não foi salva.")
        #expect(rascunho.tentativasComErro == 2)
    }

    @Test func limparAvisoNaoContaPostagem() {
        let rascunho = RascunhoGasto(dia: nil)
        rascunho.aviso = "Não foi possível salvar o gasto. Tente novamente."
        #expect(rascunho.tentativasComErro == 1)

        rascunho.aviso = nil
        #expect(rascunho.tentativasComErro == 1)
        rascunho.aviso = nil
        #expect(rascunho.tentativasComErro == 1)
    }
}
