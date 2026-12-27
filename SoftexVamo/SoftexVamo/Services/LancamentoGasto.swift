import SwiftUI
import UniformTypeIdentifiers
import os

// MARK: - Consentimento

/// Resposta do usuário à leitura automática de comprovante ou fatura
/// (Claude (Anthropic)). Exigência do `AGENTS.md` (LGPD): sem `true`, a foto ou o
/// arquivo nunca sai para leitura.
enum Consentimento {
    static let chave = "consentimentoLeituraAutomatica"
    /// §2.8: quem respondeu "sim" antes aceitou só o comprovante, e a fatura
    /// tem mais dado pessoal — a primeira importação mostra um aviso de uma
    /// tela, guardado aqui (é informativo, não um segundo interruptor).
    static let chaveAvisoFatura = "consentimentoAvisoFatura"

    /// `nil` = ainda não perguntado; `true` = permitiu; `false` = "Agora não".
    static var leituraAutomatica: Bool? {
        get { leitura(em: .standard) }
        set { gravar(newValue, em: .standard) }
    }

    /// `true` = o aviso da primeira importação de fatura já foi aceito com
    /// "Continuar". "Agora não" não grava: o aviso aparece de novo na próxima.
    static var avisoFatura: Bool {
        get { avisoFatura(em: .standard) }
        set { gravarAvisoFatura(newValue, em: .standard) }
    }

    static func leitura(em defaults: UserDefaults) -> Bool? {
        defaults.object(forKey: chave) as? Bool
    }

    static func gravar(_ valor: Bool?, em defaults: UserDefaults) {
        if let valor {
            defaults.set(valor, forKey: chave)
        } else {
            defaults.removeObject(forKey: chave)
        }
    }

    static func avisoFatura(em defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: chaveAvisoFatura)
    }

    static func gravarAvisoFatura(_ valor: Bool, em defaults: UserDefaults) {
        defaults.set(valor, forKey: chaveAvisoFatura)
    }

    /// Apaga só a escolha da leitura e o aviso da fatura; as demais
    /// preferências do aparelho ficam como estão.
    static func apagar(em defaults: UserDefaults) {
        defaults.removeObject(forKey: chave)
        defaults.removeObject(forKey: chaveAvisoFatura)
    }
}

// MARK: - Cálculo

/// Quanto ainda dá para gastar hoje depois de um gasto de `valor`
/// (`livreHoje − valor`). Negativo = passa da diária.
func sobraDepois(de valor: Decimal, resumo: ResumoViagem) -> Decimal {
    resumo.livreHoje - valor
}

/// 43.10 → "43,10", como o campo de valor mostra.
func textoValorBRL(_ valor: Decimal) -> String {
    formatarValorSemSimbolo(valor)
}

// MARK: - Nota fiscal

/// Codificação da foto do comprovante: a nota guardada mantém a resolução
/// original quando ela cabe no teto; só a cópia enviada para leitura é
/// sempre reduzida.
///
/// O enum inteiro é `nonisolated`: codificar JPEG e redesenhar uma foto de
/// dezenas de megapixels são trabalho de segundo plano, nunca do MainActor.
nonisolated enum NotaFiscal {
    /// Teto de upload da nota: 9 MB, um passo abaixo dos 10 MB que o
    /// servidor aceita na rota do comprovante (o mesmo teto do PDF).
    static let tamanhoMaximo = 9 * 1024 * 1024
    static let limiteLeituraImagem = 48 * 1024 * 1024

    /// `UIImage` é imutável; a caixa deixa a referência cruzar uma vez para o
    /// filho detached sem declarar toda `UIImage` do app como `Sendable`.
    nonisolated struct ImagemParaProcessamento: @unchecked Sendable {
        let imagem: UIImage
    }

    /// Codifica em um filho detached, como o `CarregadorComprovante`: o
    /// MainActor espera suspenso e segue desenhando a tela. `processar` é a
    /// costura que o teste usa para registrar a thread em que `codificar` rodou.
    static func codificarEmSegundoPlano(
        _ imagem: ImagemParaProcessamento,
        processar: @escaping @Sendable (UIImage) -> Data? = { Self.codificar($0) }
    ) async -> Data? {
        await emSegundoPlano(imagem, processar: processar)
    }

    /// Reduz para OCR no mesmo tipo de filho detached; o redesenho de uma
    /// foto grande também não pode acontecer na thread principal.
    static func comprimirParaOCREmSegundoPlano(_ imagem: ImagemParaProcessamento) async -> Data? {
        await emSegundoPlano(imagem) { Self.comprimirParaOCR($0) }
    }

    /// Abre o arquivo no mesmo tipo de filho detached: baixar do iCloud e
    /// decodificar a imagem também não podem acontecer na thread principal.
    /// `abrir` é a costura que o teste usa para registrar a thread da leitura.
    static func abrirEmSegundoPlano(
        _ url: URL,
        abrir: @escaping @Sendable (URL) -> Arquivo = { Self.abrir($0) }
    ) async -> Arquivo {
        await Task.detached(priority: .userInitiated) {
            abrir(url)
        }.value
    }

    private static func emSegundoPlano<T: Sendable>(
        _ imagem: ImagemParaProcessamento,
        processar: @escaping @Sendable (UIImage) -> T
    ) async -> T {
        await Task.detached(priority: .userInitiated) {
            processar(imagem.imagem)
        }.value
    }

    /// Codifica a nota garantindo o `tamanhoMaximo`.
    ///
    /// A nota arquivada precisa continuar legível para fins fiscais, então o
    /// redimensionamento é o último recurso: primeiro cai só a qualidade do
    /// JPEG (o HEIC da galeria não é universalmente legível); se mesmo em
    /// 0,4 o arquivo passar do teto do servidor, a resolução desce em
    /// passos de 0,75 até caber.
    static func codificar(_ image: UIImage) -> Data? {
        var qualidade: CGFloat = 0.95
        var dados = image.jpegData(compressionQuality: qualidade)
        while let atual = dados, atual.count > tamanhoMaximo, qualidade > 0.4 {
            qualidade = max(0.4, qualidade - 0.15)
            dados = image.jpegData(compressionQuality: qualidade)
        }
        var reduzida = image
        while let atual = dados, atual.count > tamanhoMaximo,
              let menor = escalonada(reduzida, por: 0.75) {
            reduzida = menor
            dados = menor.jpegData(compressionQuality: qualidade)
        }
        return dados
    }

    /// Reduz a imagem para `fator` × as dimensões atuais; `nil` quando o
    /// resultado seria pequeno demais para servir de nota.
    private static func escalonada(_ image: UIImage, por fator: CGFloat) -> UIImage? {
        let novoTamanho = CGSize(
            width: image.size.width * fator,
            height: image.size.height * fator
        )
        guard novoTamanho.width >= 16, novoTamanho.height >= 16 else { return nil }
        let formato = UIGraphicsImageRendererFormat.default()
        formato.scale = 1
        return UIGraphicsImageRenderer(size: novoTamanho, format: formato).image { _ in
            image.draw(in: CGRect(origin: .zero, size: novoTamanho))
        }
    }

    /// Reduz a imagem (maior lado 1280px, JPEG 0.8) antes de enviar à leitura.
    ///
    /// O servidor reduz para 1280px antes de enviar ao Claude; subir a
    /// resolução total só gasta tempo de rede.
    static func comprimirParaOCR(_ image: UIImage) -> Data? {
        let ladoMaximo: CGFloat = 1280
        let maiorLado = max(image.size.width, image.size.height)
        guard maiorLado > 0 else { return nil }
        let escala = min(1, ladoMaximo / maiorLado)
        let novoTamanho = CGSize(width: image.size.width * escala, height: image.size.height * escala)

        let formato = UIGraphicsImageRendererFormat.default()
        formato.scale = 1
        let redimensionada = UIGraphicsImageRenderer(size: novoTamanho, format: formato).image { _ in
            image.draw(in: CGRect(origin: .zero, size: novoTamanho))
        }
        return redimensionada.jpegData(compressionQuality: 0.8)
    }

    nonisolated enum Arquivo: @unchecked Sendable {
        case imagem(UIImage)
        case pdf(Data)
        case erro(String)
    }

    /// Lê um arquivo escolhido em Arquivos: PDF (até o teto) ou imagem.
    static func abrir(_ url: URL) -> Arquivo {
        let acessou = url.startAccessingSecurityScopedResource()
        defer { if acessou { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let tipo = UTType(filenameExtension: ext) ?? .data
        let ehPdf = tipo.conforms(to: .pdf) || ext == "pdf"
        let limite = ehPdf ? tamanhoMaximo : limiteLeituraImagem
        let erroTamanho = ehPdf
            ? "O PDF passa do tamanho máximo permitido."
            : "Arquivo de imagem não reconhecido."

        let dados: Data
        switch ArquivoEscolhido.lerRespeitandoTeto(url, limite: limite) {
        case .dados(let lidos):
            dados = lidos
        case .acimaDoLimite:
            return .erro(erroTamanho)
        case .ilegivel:
            return .erro("Não foi possível ler o arquivo escolhido.")
        }

        if ehPdf { return .pdf(dados) }
        guard let imagem = ArquivoEscolhido.imagemDecodificada(dados) else {
            return .erro("Arquivo de imagem não reconhecido.")
        }
        return .imagem(imagem)
    }
}

// MARK: - Leitura do comprovante

enum LeituraComprovante {
    private static let logger = Logger(subsystem: "br.com.softspend", category: "LeituraComprovante")

    /// Aviso mostrado no lançamento quando a assinatura barra a leitura por
    /// IA (§3.5): a tela de planos abre junto; o preenchimento à mão segue livre.
    static let avisoAssinatura =
        "A leitura por IA faz parte da assinatura. Os campos seguem livres para preencher à mão."

    /// Aviso do 429 `daily_ai_limit` (teto diário de leituras por IA,
    /// `limite_ia.py`): só libera amanhã — diferente do 429 por minuto,
    /// que pede só uma espera curta.
    static let avisoLimiteDiarioIA =
        "Você chegou ao limite de leituras por IA de hoje. Preencha os campos à mão."

    /// Leitura no aparelho e depois no servidor (Claude), aplicando cada
    /// resultado em `aplicar`. Não faz nada sem `Consentimento.leituraAutomatica == true`.
    ///
    /// `acesso`, `lerLocal` e `extrair` são as costuras de teste: em produção
    /// são o `AssinaturaViewModel.shared`, o OCR no aparelho e a leitura por
    /// IA do servidor.
    ///
    /// - Returns: aviso para mostrar ao usuário quando a leitura do servidor falha
    ///   ou a assinatura barra; `nil` em sucesso, cancelamento ou sem consentimento.
    @MainActor
    static func ler(
        _ imagem: UIImage,
        acesso: AssinaturaViewModel = .shared,
        lerLocal: (UIImage) async -> GastoLocalExtraido = {
            await ComprovanteOCRLocal.extrair(de: $0)
        },
        extrair: (Data) async throws -> GastoExtraidoResponse = {
            try await NetworkManager.shared.extrairGastoDeImagem(imageData: $0)
        },
        aplicar: @MainActor (_ titulo: String?, _ valor: Decimal?, _ categoria: Categoria?) -> Void
    ) async -> String? {
        guard Consentimento.leituraAutomatica == true else { return nil }
        // §3.5: sem acesso conhecido a leitura por IA não roda — abre os planos.
        guard acesso.exigirAcesso() else { return avisoAssinatura }
        let imagemParaOCR = NotaFiscal.ImagemParaProcessamento(imagem: imagem)
        guard let dadosOCR = await NotaFiscal.comprimirParaOCREmSegundoPlano(imagemParaOCR) else { return nil }
        guard !Task.isCancelled else { return nil }

        let local = await lerLocal(imagem)
        guard !Task.isCancelled else { return nil }
        let teveLeituraLocal = local.temAlgoUtil
        if teveLeituraLocal {
            aplicar(local.titulo, local.valor, local.categoria)
        }
        guard !Task.isCancelled else { return nil }

        do {
            let resultado = try await extrair(dadosOCR)
            guard !Task.isCancelled else { return nil }
            aplicar(resultado.titulo, resultado.valor, resultado.categoria)
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            // 403 `subscription_required` direto: planos, não "Erro no servidor".
            if acesso.tratarErroDeAcesso(error) { return avisoAssinatura }
            // 429 do teto diário: a leitura do aparelho (se houve) já foi
            // aplicada acima e fica nos campos.
            if (error as? APIError)?.limiteDiarioIA == true {
                return avisoLimiteDiarioIA
            }
            logger.error("Erro ao extrair gasto: \(error.localizedDescription, privacy: .public)")
            return teveLeituraLocal
                ? "Leitura feita no aparelho. Confira os valores antes de salvar."
                : "Não foi possível ler o comprovante. Preencha os campos."
        }
    }
}

typealias LeituraDeComprovante = @MainActor (
    _ imagem: UIImage,
    _ aplicar: @MainActor (_ titulo: String?, _ valor: Decimal?, _ categoria: Categoria?) -> Void
) async -> String?

typealias AberturaDeArquivo = @Sendable (_ url: URL) -> NotaFiscal.Arquivo

/// JPEG da foto do comprovante; `nil` quando a imagem não pode ser codificada.
/// Costura de teste do `RascunhoGasto` — produção usa `NotaFiscal.codificarEmSegundoPlano`.
typealias CodificacaoDeComprovante = @Sendable (
    _ imagem: NotaFiscal.ImagemParaProcessamento
) async -> Data?

// MARK: - Rascunho do gasto

/// Estado e ações do gasto sendo lançado ou editado (tela 10), sem visual.
///
/// Salva com as mesmas funções do `CiclosViewModel` (SwiftData primeiro,
/// sincronização em segundo plano); o comprovante sobe depois que o gasto existe.
@MainActor
@Observable
final class RascunhoGasto {
    enum Campo: Hashable { case titulo, valor, categoria }

    var titulo: String = ""
    var valorTexto: String = ""
    var categoria: Categoria = .ALIMENTACAO
    var dia: DiaSoftex?
    /// Hora mostrada: a do gasto em edição, ou a hora de agora.
    var criadoEm: Date = .now

    var imagem: UIImage?
    var dadosComprovante: Data?
    var mime: String = "image/jpeg"
    var urlSalva: String?
    /// O gasto em edição já tinha comprovante (enviado ou pendente de envio).
    private(set) var comprovanteSalvo = false
    var removerSalvo = false

    var lendo = false
    /// Algum resultado da leitura já preencheu os campos.
    var leuComprovante = false
    private var avisoGuardado: String?
    /// Sem `didSet`: o `@Observable` não aceita observador em propriedade armazenada.
    var aviso: String? {
        get { avisoGuardado }
        set {
            avisoGuardado = newValue
            if newValue != nil { tentativasComErro += 1 }
        }
    }
    private(set) var tentativasComErro = 0
    var salvando = false

    private(set) var camposEditados: Set<Campo> = []
    private(set) var gastoId: UUID?
    /// Valor (em reais) e dia do gasto antes da edição (já contados no resumo do dia).
    private(set) var valorAntesDaEdicao: Decimal = 0
    private(set) var diaOriginal: DiaSoftex?
    private var tarefaLeitura: Task<Void, Never>?
    /// Codificação da foto nova. O trabalho pesado roda fora do MainActor; o
    /// Salvar espera por ela para um toque rápido não gravar o gasto sem o
    /// comprovante.
    private(set) var tarefaPreparacaoComprovante: Task<Data?, Never>?
    /// Abertura do arquivo escolhido, antes de ele substituir o anexo
    /// atual. Fica separada da codificação para um arquivo inválido não
    /// derrubar uma foto que ainda estava sendo preparada.
    private(set) var tarefaAberturaArquivo: Task<Void, Never>?
    /// Cada troca efetiva/remoção do anexo invalida a preparação anterior: ela pode
    /// terminar no filho detached, mas não volta a escrever no rascunho.
    private var geracaoComprovante: UInt64 = 0
    /// Só ordena as aberturas de Arquivos entre si: escolher um arquivo
    /// não invalida o comprovante atual antes de saber se ele abre.
    private var geracaoArquivo: UInt64 = 0
    /// A miniatura é de uma foto anexada agora — não do comprovante que o
    /// gasto em edição já tinha. Se ela não virar JPEG, o gasto não grava sem a nota.
    private var imagemNova = false
    private let lerComprovante: LeituraDeComprovante
    private let abrirArquivo: AberturaDeArquivo
    private let codificarComprovante: CodificacaoDeComprovante

    // MARK: Moeda (gasto em outra moeda)

    /// Código ISO da moeda em que `valorTexto` está. Real (`"BRL"`) = gasto em
    /// reais, sem cotação. Muda só por `trocarMoeda(_:)`.
    private(set) var moeda: String
    /// Campo da cotação (reais por 1 unidade da moeda), como aparece na tela.
    private(set) var cotacaoTexto: String = ""
    /// A pessoa digitou a cotação (ou ela veio guardada no gasto em edição):
    /// a sugestão que chega depois não a troca.
    private(set) var cotacaoFixada = false
    private(set) var origemCotacao: OrigemCotacao?
    private(set) var buscandoCotacao = false
    /// A busca em andamento (os testes esperam por ela).
    private(set) var tarefaCotacao: Task<Void, Never>?
    private let cotacaoAPI: any CotacaoAPI
    private let defaults: UserDefaults

    /// De onde veio a cotação que está no campo. `nonisolated` para a função
    /// pura de texto em `MoedaNaTela` poder lê-la de qualquer actor.
    nonisolated enum OrigemCotacao: Equatable, Sendable {
        /// Sugestão do servidor (Banco Central), com o dia dela.
        case bancoCentral(data: String?)
        /// A busca falhou: a última usada nesta moeda.
        case ultimaUsada
        /// Digitada pela pessoa.
        case digitada
        /// A do gasto em edição, sem buscar de novo (regra 4).
        case guardada
    }

    var editando: Bool { gastoId != nil }
    var emReais: Bool { moeda == MoedaNaTela.real }
    /// O número digitado, na moeda escolhida: "43,10" ou "43.10" (teclado
    /// decimal em inglês) → 43.10, arredondado a 2 casas. Inválido = 0.
    var valorDigitado: Decimal { lerValorDigitado(valorTexto) ?? 0 }
    /// Cotação do campo; `nil` em reais ou com o campo vazio/zero/ilegível.
    var cotacao: Decimal? { emReais ? nil : MoedaNaTela.lerCotacao(cotacaoTexto) }
    /// O valor em reais — o que vai para o total, a diária e o teto. Em outra
    /// moeda, `valorDigitado × cotacao` (2 casas); sem cotação, 0.
    var valor: Decimal {
        if emReais { return valorDigitado }
        // Edição sem mexer em moeda, valor original e cotação: fica o valor em
        // reais guardado. O servidor aceita 1 centavo de diferença na conta, e
        // recalcular mudaria o total da viagem numa edição só do título.
        if let guardado = moedaGuardada, guardado.moeda == moeda,
           guardado.valor == valorDigitado, guardado.cotacao == cotacao {
            return valorAntesDaEdicao
        }
        return GastoEmMoeda.converter(valorOriginal: valorDigitado, cotacao: cotacao) ?? 0
    }
    /// Moeda, valor original e cotação do gasto em edição, como estavam.
    @ObservationIgnored
    private var moedaGuardada: (moeda: String, valor: Decimal, cotacao: Decimal)? = nil
    /// Outra moeda sem cotação válida: o Salvar fica desligado.
    var faltaCotacao: Bool { !emReais && cotacao == nil }

    // MARK: Divisão (viagem com grupo)

    /// "Pagou" e "Dividir entre". `nil` em viagem sem grupo (a tela fica
    /// como antes e o gasto salva sem divisão) e quando a divisão guardada
    /// não cabe no grupo (`divisaoIlegivel`).
    var divisao: EdicaoDivisao? = nil
    /// O gasto em edição tem uma divisão que esta versão não lê ou que cita
    /// alguém de fora do grupo: a tela avisa e o salvar não mexe nela.
    private(set) var divisaoIlegivel = false
    /// A divisão guardada no gasto em edição, para não regravar o que não mudou.
    @ObservationIgnored
    private var divisaoOriginal: DivisaoDoGasto? = nil

    /// Em `valores`, a soma precisa bater com o valor em reais (regra 4).
    var divisaoConfere: Bool { divisao?.confere(valor: valor) ?? true }

    /// O que o salvar faz com a divisão do gasto em edição.
    var mudancaNaDivisao: MudancaNaDivisao {
        guard let divisao else { return .manter }
        let nova = divisao.divisao(valor: valor)
        if nova == divisaoOriginal { return .manter }
        guard let nova else { return .remover }
        return .definir(nova)
    }

    // MARK: Quem pagou

    /// A marca escolhida no campo "Quem pagou" (`nil` = "Não informado").
    var quemPagou: QuemPagou? = nil
    /// A marca gravada no gasto em edição. `nil` no gasto novo e no "Lançar
    /// de novo", que não copia a marca.
    private(set) var quemPagouInicial: QuemPagou? = nil

    /// Escolher a mesma marca que já estava não manda `pago_por`: só a troca
    /// liga o `pagoPorMexido` (e o `PUT` leva a chave, `null` em "Não informado").
    var mudancaNoQuemPagou: MudancaNoQuemPagou {
        quemPagou == quemPagouInicial ? .manter : .definir(quemPagou)
    }

    var temComprovante: Bool {
        dadosComprovante != nil || imagem != nil || (comprovanteSalvo && !removerSalvo)
    }

    var comprovanteEhPdf: Bool {
        mime == "application/pdf" || (dadosComprovante == nil && (urlSalva?.contains(".pdf") ?? false))
    }

    var podeSalvar: Bool {
        !titulo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !faltaCotacao && valor > 0 && valor <= LimiteValor.maximo
            && valorDigitado <= LimiteValor.maximoOriginal && dia != nil && !salvando
            && divisaoConfere
    }

    /// Motivo mostrado no formulário quando o valor passa do teto do servidor:
    /// sem ele, o Salvar ficava desligado sem explicação e, se o valor
    /// entrasse por outro caminho, o gasto retentava o 422 para sempre.
    var erroValor: String? {
        if !emReais && valorDigitado > LimiteValor.maximoOriginal {
            return LimiteValor.mensagemOriginal
        }
        return valor > LimiteValor.maximo ? LimiteValor.mensagem : nil
    }

    /// `moeda`: a que vem marcada; o padrão é a da viagem do dia (regra 5).
    /// Em outra moeda, a busca da cotação só começa em `prepararCotacao()`
    /// (a tela chama ao aparecer): o `init` pode rodar várias vezes no
    /// `State(initialValue:)` da view.
    init(dia: DiaSoftex?, moeda: String? = nil,
         cotacaoAPI: any CotacaoAPI = NetworkManager.shared, defaults: UserDefaults = .standard,
         lerComprovante: @escaping LeituraDeComprovante = { imagem, aplicar in
             await LeituraComprovante.ler(imagem, aplicar: aplicar)
         },
         abrirArquivo: @escaping AberturaDeArquivo = { NotaFiscal.abrir($0) },
         codificarComprovante: @escaping CodificacaoDeComprovante = { imagem in
             await NotaFiscal.codificarEmSegundoPlano(imagem)
         }) {
        self.dia = dia
        self.moeda = MoedaNaTela.codigoValido(moeda ?? dia?.ciclo?.moeda)
        self.cotacaoAPI = cotacaoAPI
        self.defaults = defaults
        self.lerComprovante = lerComprovante
        self.abrirArquivo = abrirArquivo
        self.codificarComprovante = codificarComprovante
        divisao = GrupoDaViagem.participantes(dia?.ciclo).map { EdicaoDivisao(grupo: $0) }
    }

    /// Abre com a moeda, o valor original e a cotação guardados no gasto,
    /// sem buscar a cotação de novo (regra 4). Sem os três juntos, em reais.
    init(editando gasto: GastosDia, imagemComprovante: UIImage? = nil,
         cotacaoAPI: any CotacaoAPI = NetworkManager.shared, defaults: UserDefaults = .standard,
         lerComprovante: @escaping LeituraDeComprovante = { imagem, aplicar in
             await LeituraComprovante.ler(imagem, aplicar: aplicar)
         },
         abrirArquivo: @escaping AberturaDeArquivo = { NotaFiscal.abrir($0) },
         codificarComprovante: @escaping CodificacaoDeComprovante = { imagem in
             await NotaFiscal.codificarEmSegundoPlano(imagem)
         }) {
        self.cotacaoAPI = cotacaoAPI
        self.defaults = defaults
        self.lerComprovante = lerComprovante
        self.abrirArquivo = abrirArquivo
        self.codificarComprovante = codificarComprovante
        let guardado: (moeda: String, valor: Decimal, cotacao: Decimal)?
        if let codigo = GastoEmMoeda.moeda(codigo: gasto.moedaOriginal)?.codigo, codigo != MoedaNaTela.real,
           let original = gasto.valorOriginal, let cotacao = gasto.cotacao, cotacao > 0 {
            guardado = (codigo, original, cotacao)
        } else {
            guardado = nil
        }
        self.moeda = guardado?.moeda ?? MoedaNaTela.real
        moedaGuardada = guardado
        if let guardado {
            valorTexto = textoValorBRL(guardado.valor)
            cotacaoTexto = MoedaNaTela.textoCotacao(guardado.cotacao)
            cotacaoFixada = true
            origemCotacao = .guardada
        } else {
            valorTexto = textoValorBRL(gasto.valor)
        }
        gastoId = gasto.id
        titulo = gasto.titulo
        categoria = gasto.categoria
        dia = gasto.dia
        valorAntesDaEdicao = gasto.valor
        diaOriginal = gasto.dia
        criadoEm = gasto.criadoEm
        mime = gasto.comprovanteMime
        quemPagou = gasto.quemPagou
        quemPagouInicial = gasto.quemPagou
        if let grupo = GrupoDaViagem.participantes(gasto.dia?.ciclo) {
            let guardada = gasto.divisao
            if gasto.divisaoJSON != nil && guardada == nil {
                divisaoIlegivel = true
            } else if let edicao = EdicaoDivisao(grupo: grupo, divisao: guardada) {
                divisao = edicao
                divisaoOriginal = guardada
            } else {
                divisaoIlegivel = true
            }
        }
        // Remoção pendente de sync (feita offline): o comprovante já não conta.
        comprovanteSalvo = temComprovanteValido(gasto)
        urlSalva = comprovanteSalvo ? gasto.comprovanteUrl : nil
        if comprovanteSalvo {
            if let imagemComprovante {
                // O detalhe já decifrou/decodificou a nota: reutiliza em vez de
                // repetir AES-GCM e JPEG na thread principal ao abrir a edição.
                imagem = imagemComprovante
            } else if let dados = gasto.comprovanteData {
                // Comprovante local ainda não enviado: mostra a miniatura.
                imagem = UIImage(data: dados)
            }
        }
    }

    /// Abre o formulário de gasto novo com o que se repete do `gasto`
    /// ("Lançar de novo"): descrição, categoria e valor. Comprovante, data,
    /// hora, id e estado de envio ficam de fora; em outra moeda vêm a moeda e
    /// o valor nela, e a cotação é pedida de novo pelo `prepararCotacao()`.
    /// Os campos copiados não entram em `camposEditados`: a leitura da nota
    /// de hoje pode trocá-los, como em qualquer gasto novo.
    init(copiando gasto: GastosDia, dia: DiaSoftex?,
         cotacaoAPI: any CotacaoAPI = NetworkManager.shared, defaults: UserDefaults = .standard,
         lerComprovante: @escaping LeituraDeComprovante = { imagem, aplicar in
             await LeituraComprovante.ler(imagem, aplicar: aplicar)
         },
         abrirArquivo: @escaping AberturaDeArquivo = { NotaFiscal.abrir($0) },
         codificarComprovante: @escaping CodificacaoDeComprovante = { imagem in
             await NotaFiscal.codificarEmSegundoPlano(imagem)
         }) {
        self.cotacaoAPI = cotacaoAPI
        self.defaults = defaults
        self.lerComprovante = lerComprovante
        self.abrirArquivo = abrirArquivo
        self.codificarComprovante = codificarComprovante
        self.dia = dia
        let original: (moeda: String, valor: Decimal)?
        if let codigo = GastoEmMoeda.moeda(codigo: gasto.moedaOriginal)?.codigo, codigo != MoedaNaTela.real,
           let valorOriginal = gasto.valorOriginal {
            original = (codigo, valorOriginal)
        } else {
            original = nil
        }
        self.moeda = original?.moeda ?? MoedaNaTela.real
        titulo = gasto.titulo
        categoria = gasto.categoria
        valorTexto = textoValorBRL(original?.valor ?? gasto.valor)
        divisao = GrupoDaViagem.participantes(dia?.ciclo).map { EdicaoDivisao(grupo: $0) }
    }

    /// Edição feita pelo usuário: a leitura não sobrescreve mais esse campo.
    func marcarEditado(_ campo: Campo) {
        camposEditados.insert(campo)
    }

    // MARK: Moeda e cotação

    /// Troca a moeda do valor digitado. Real limpa a cotação (o gasto salva
    /// sem os três campos); outra moeda zera a cotação e busca a sugestão.
    /// O número digitado fica: a pessoa escolheu a moeda dele.
    func trocarMoeda(_ codigo: String) {
        let nova = MoedaNaTela.codigoValido(codigo)
        guard nova != moeda else { return }
        tarefaCotacao?.cancel()
        tarefaCotacao = nil
        buscandoCotacao = false
        moeda = nova
        cotacaoTexto = ""
        cotacaoFixada = false
        origemCotacao = nil
        prepararCotacao()
    }

    /// Cotação digitada: fica fixa, a sugestão que chegar depois não a troca.
    func editarCotacao(_ texto: String) {
        cotacaoTexto = texto
        cotacaoFixada = true
        origemCotacao = .digitada
    }

    /// Em outra moeda, sem cotação fixada nem busca em andamento e com o campo
    /// vazio, pede a sugestão ao servidor. A tela chama uma vez ao aparecer e
    /// depois de cada troca de moeda; falha não dispara outra busca sozinha.
    func prepararCotacao() {
        guard !emReais, !cotacaoFixada, !buscandoCotacao, cotacaoTexto.isEmpty else { return }
        buscarCotacao()
    }

    private func buscarCotacao() {
        let moeda = self.moeda
        let api = cotacaoAPI
        buscandoCotacao = true
        tarefaCotacao = Task { [weak self] in
            let resultado: Result<CotacaoSugerida, any Error>
            do {
                resultado = .success(try await api.cotacao(moeda: moeda))
            } catch {
                resultado = .failure(error)
            }
            guard let self, !Task.isCancelled, self.moeda == moeda else { return }
            self.buscandoCotacao = false
            self.receberSugestao(resultado, moeda: moeda)
        }
    }

    /// Sugestão do servidor, ou — na falha — a última cotação usada nesta
    /// moeda; sem nenhuma, o campo fica vazio para a pessoa digitar. Nunca
    /// mostra erro: o lançamento não trava por causa da busca.
    private func receberSugestao(_ resultado: Result<CotacaoSugerida, any Error>, moeda: String) {
        guard !cotacaoFixada else { return }
        switch resultado {
        case .success(let sugestao) where sugestao.cotacao > 0:
            cotacaoTexto = MoedaNaTela.textoCotacao(sugestao.cotacao)
            origemCotacao = .bancoCentral(data: sugestao.data)
        case .success, .failure:
            if case .failure(let erro) = resultado {
                Self.logger.info("Cotação sugerida indisponível (\(moeda, privacy: .public)): \(erro.localizedDescription, privacy: .public)")
            }
            if let ultima = GastoEmMoeda.ultimaCotacao(moeda: moeda, em: defaults) {
                cotacaoTexto = MoedaNaTela.textoCotacao(ultima)
                origemCotacao = .ultimaUsada
            }
        }
    }

    private static let logger = Logger(subsystem: "br.com.softspend", category: "RascunhoGasto")

    // MARK: Comprovante

    /// Anexa a foto (resolução original) e, se `ler` e houver consentimento,
    /// preenche os campos com a leitura. A imagem aparece na hora; a
    /// codificação pesada termina em segundo plano e o Salvar a aguarda.
    func receberImagem(_ nova: UIImage, ler: Bool) {
        let geracao = invalidarPreparacaoComprovante()
        aplicarImagemEscolhida(nova, ler: ler)

        let imagemParaCodificar = NotaFiscal.ImagemParaProcessamento(imagem: nova)
        let codificarComprovante = self.codificarComprovante
        let tarefa = Task<Data?, Never> { [weak self] in
            let dados = await codificarComprovante(imagemParaCodificar)
            guard let self else { return dados }
            return self.guardarComprovantePreparado(dados, geracao: geracao)
        }
        tarefaPreparacaoComprovante = tarefa
    }

    private func aplicarImagemEscolhida(_ nova: UIImage, ler: Bool) {
        imagem = nova
        imagemNova = true
        dadosComprovante = nil
        mime = "image/jpeg"
        removerSalvo = false

        guard ler, Consentimento.leituraAutomatica == true else { return }
        iniciarLeitura(nova)
    }

    private func guardarComprovantePreparado(_ dados: Data?, geracao: UInt64) -> Data? {
        guard geracaoComprovante == geracao else { return dados }
        dadosComprovante = dados
        tarefaPreparacaoComprovante = nil
        return dados
    }

    /// Imagem ou PDF escolhido em Arquivos (PDF não passa pela leitura).
    /// Escolher o arquivo ainda não substitui o anexo atual: a geração do
    /// comprovante só é invalidada depois que ele abre, para um arquivo com
    /// erro não derrubar uma foto que ainda estava sendo codificada.
    func receberArquivo(_ url: URL, ler: Bool) {
        tarefaAberturaArquivo?.cancel()
        geracaoArquivo += 1
        let geracaoArquivo = self.geracaoArquivo
        let geracaoComprovanteInicial = geracaoComprovante
        let abrirArquivo = self.abrirArquivo
        let tarefa = Task<Void, Never> { [weak self] in
            let arquivo = await NotaFiscal.abrirEmSegundoPlano(url, abrir: abrirArquivo)
            guard let self,
                  self.geracaoArquivo == geracaoArquivo,
                  self.geracaoComprovante == geracaoComprovanteInicial else { return }
            switch arquivo {
            case .pdf(let dados):
                self.cancelarLeitura()
                self.tarefaAberturaArquivo = nil
                _ = self.invalidarPreparacaoComprovante()
                self.dadosComprovante = dados
                self.mime = "application/pdf"
                self.imagem = nil
                self.imagemNova = false
                self.removerSalvo = false
            case .imagem(let nova):
                self.cancelarLeitura()
                self.tarefaAberturaArquivo = nil
                self.receberImagem(nova, ler: ler)
            case .erro(let mensagem):
                self.aviso = mensagem
                self.tarefaAberturaArquivo = nil
            }
        }
        tarefaAberturaArquivo = tarefa
    }

    func removerComprovante() {
        cancelarLeitura()
        _ = invalidarPreparacaoComprovante()
        imagemNova = false
        if imagem != nil || dadosComprovante != nil {
            imagem = nil
            dadosComprovante = nil
            mime = "image/jpeg"
        }
        if comprovanteSalvo {
            removerSalvo = true
        }
    }

    private func invalidarPreparacaoComprovante() -> UInt64 {
        geracaoComprovante += 1
        tarefaPreparacaoComprovante?.cancel()
        tarefaPreparacaoComprovante = nil
        tarefaAberturaArquivo?.cancel()
        tarefaAberturaArquivo = nil
        return geracaoComprovante
    }

    /// O Salvar pode chegar antes da preparação da nota nova: esperar o filho
    /// terminar mantém o comportamento de sempre (o gasto sobe com a nota)
    /// sem bloquear a thread principal enquanto isso.
    private func aguardarPreparacaoComprovante() async {
        if let abertura = tarefaAberturaArquivo {
            _ = await abertura.value
        }
        if let preparacao = tarefaPreparacaoComprovante {
            _ = await preparacao.value
        }
    }

    private func iniciarLeitura(_ foto: UIImage) {
        tarefaLeitura?.cancel()
        lendo = true
        aviso = nil
        let lerComprovante = self.lerComprovante
        tarefaLeitura = Task { [weak self] in
            let aviso = await lerComprovante(foto) { titulo, valor, categoria in
                self?.aplicar(titulo: titulo, valor: valor, categoria: categoria)
            }
            guard let self, !Task.isCancelled else { return }
            self.aviso = aviso
            self.lendo = false
        }
    }

    func cancelarLeitura() {
        tarefaLeitura?.cancel()
        tarefaLeitura = nil
        lendo = false
    }

    private func aplicar(titulo: String?, valor: Decimal?, categoria: Categoria?) {
        if let titulo, !titulo.isEmpty, !camposEditados.contains(.titulo) {
            // O servidor não corta o título lido pela IA: entra já no limite.
            self.titulo = LimiteTexto.titulo(titulo)
            leuComprovante = true
        }
        if let valor, valor > 0, !camposEditados.contains(.valor) {
            valorTexto = textoValorBRL(valor)
            leuComprovante = true
        }
        if let categoria, !camposEditados.contains(.categoria) {
            self.categoria = categoria
        }
    }

    // MARK: Salvar

    /// Marca o salvamento como em andamento. `false` se já estava salvando ou
    /// se ainda não dá para salvar: o segundo toque é ignorado.
    func iniciarSalvamento() -> Bool {
        guard podeSalvar else { return false }
        salvando = true
        return true
    }

    /// Cria ou edita o gasto com as funções de hoje do `CiclosViewModel`.
    /// O `CiclosViewModel` precisa estar apontado para o ciclo do dia (`garantirAtual`).
    ///
    /// Quem chama deve usar `iniciarSalvamento()` de forma síncrona antes de
    /// criar a `Task`, para que dois toques seguidos não criem dois gastos.
    func salvar(em viewModel: CiclosViewModel) async throws {
        salvando = true
        defer { salvando = false }
        guard let dia else { return }
        // Outra moeda sem cotação nunca grava (regra: nada de cotação vazia
        // ou zero). `podeSalvar` já barra; isto cobre troca no meio do toque.
        let moedaDoGasto: MoedaDoGasto
        if emReais {
            moedaDoGasto = .reais
        } else if let cotacao {
            moedaDoGasto = .definir(moeda: moeda, valor: valorDigitado, cotacao: cotacao)
        } else {
            throw CotacaoFaltando()
        }
        cancelarLeitura()
        // A sugestão que ainda estiver a caminho não troca o que foi salvo.
        tarefaCotacao?.cancel()
        buscandoCotacao = false
        let titulo = self.titulo.trimmingCharacters(in: .whitespaces)
        let valor = self.valor
        // `valores` que não somam o valor nunca gravam (regra 4); o
        // `CiclosViewModel` também recusa, isto só evita a ida até lá.
        guard divisaoConfere else { throw ErroDivisaoNaoFecha() }
        await aguardarPreparacaoComprovante()
        if imagemNova, imagem != nil, dadosComprovante == nil {
            throw FotoNaoCodificou()
        }
        let dadosDoComprovante = dadosComprovante
        let mimeDoComprovante = mime
        let removerComprovanteSalvo = removerSalvo

        if let gastoId {
            try await viewModel.editGasto(gastoId: gastoId, novoDia: dia, titulo: titulo,
                                          value: valor, categoria: categoria, moeda: moedaDoGasto,
                                          divisao: mudancaNaDivisao, quemPagou: mudancaNoQuemPagou)
            lembrarCotacao(moedaDoGasto)
            do {
                if let dadosDoComprovante {
                    try await viewModel.anexarComprovante(gastoId: gastoId, imageData: dadosDoComprovante, mime: mimeDoComprovante)
                } else if removerComprovanteSalvo {
                    try await viewModel.removerComprovante(gastoId: gastoId)
                }
            } catch let erro as GastoApagado {
                throw erro
            } catch {
                // O gasto já foi salvo; só o comprovante falhou.
                throw FalhaComprovante(causa: error)
            }
        } else {
            var moedaOriginal: String?
            var valorOriginal: Decimal?
            var cotacaoUsada: Decimal?
            if case let .definir(codigo, original, taxa) = moedaDoGasto {
                moedaOriginal = codigo
                valorOriginal = original
                cotacaoUsada = taxa
            }
            try await viewModel.createNewGasto(title: titulo, value: valor, dia: dia, categoria: categoria,
                                               comprovante: dadosDoComprovante, comprovanteMime: mimeDoComprovante,
                                               moedaOriginal: moedaOriginal, valorOriginal: valorOriginal,
                                               cotacao: cotacaoUsada,
                                               divisao: divisao?.divisao(valor: valor),
                                               quemPagou: mudancaNoQuemPagou)
            lembrarCotacao(moedaDoGasto)
        }
    }

    /// Guarda a cotação do gasto salvo como "última usada" da moeda: é a que
    /// a próxima busca usa quando o servidor não responde.
    private func lembrarCotacao(_ moedaDoGasto: MoedaDoGasto) {
        guard case let .definir(codigo, _, taxa) = moedaDoGasto else { return }
        GastoEmMoeda.gravarUltimaCotacao(taxa, moeda: codigo, em: defaults)
    }
}

/// A foto anexada apareceu no formulário, mas não virou JPEG: o gasto não
/// grava sem a nota. Mesma frase do anexo pelo detalhe.
struct FotoNaoCodificou: LocalizedError {
    var errorDescription: String? { "Não foi possível ler a imagem do comprovante." }
}

/// A edição do gasto foi salva, mas anexar ou remover o comprovante falhou.
struct FalhaComprovante: Error {
    let causa: Error
}

/// Gasto em outra moeda sem cotação: não grava.
struct CotacaoFaltando: LocalizedError {
    var errorDescription: String? { "Informe a cotação para salvar." }
}

/// O gasto tem comprovante que vale: enviado ou pendente de envio, e sem
/// remoção pendente (`comprovanteParaRemover`, feita offline).
nonisolated func temComprovanteValido(_ gasto: GastosDia) -> Bool {
    !gasto.comprovanteParaRemover && (gasto.comprovanteUrl != nil || gasto.comprovanteDataCriptografado != nil)
}

func diasValidos(_ ciclo: CicloSoftex) -> [DiaSoftex] {
    // Um dia por data: com duplicata antiga ainda no aparelho, fica o que já está no servidor
    // (ou o que tem gastos), para o gasto não ir para a cópia (10/11).
    let vivos = (ciclo.dias ?? []).filter { $0.deletadoEm == nil }
    let porData = Dictionary(grouping: vivos) { $0.diaCivil }
    return porData.values.compactMap { mesmos in
        mesmos.max { a, b in
            ((a.backendId != nil ? 1 : 0), a.gastos.count) < ((b.backendId != nil ? 1 : 0), b.gastos.count)
        }
    }
    .sorted { $0.diaCivil < $1.diaCivil }
}

/// Destino do "Lançar de novo": sempre um dia de data igual a hoje — nunca o
/// primeiro dia da viagem por falta de hoje. A viagem do gasto tem preferência
/// quando contém hoje; se ela é de convidado e uma viagem própria também contém
/// hoje, vale a escolha do registro rápido (`RegistroApplePay.viagemEDia`).
@MainActor
enum LancarDeNovo {
    static let avisoSemViagemHoje =
        "Hoje não está em nenhuma viagem. Crie a viagem para lançar este gasto de novo."
    static let avisoErroLeituraViagens = FrasesDeErroLocal.leitura

    static func destino(gasto: GastosDia, ciclos: [CicloSoftex], hoje: Date,
                        calendario: Calendar) -> (ciclo: CicloSoftex, dia: DiaSoftex)? {
        guard let userId = gasto.dia?.ciclo?.userId, !userId.isEmpty else { return nil }
        let diaHoje = DiaCivil(instante: hoje, fuso: calendario.timeZone)
        if let cicloDoGasto = gasto.dia?.ciclo,
           cicloDoGasto.deletadoEm == nil,
           let dia = diasValidos(cicloDoGasto).first(where: { $0.diaCivil == diaHoje }) {
            if !cicloDoGasto.ehConvidado { return (cicloDoGasto, dia) }
            if let destino = RegistroApplePay.viagemEDia(para: hoje, userId: userId,
                                                         ciclos: ciclos, calendario: calendario),
               !destino.ciclo.ehConvidado {
                return destino
            }
            return (cicloDoGasto, dia)
        }
        return RegistroApplePay.viagemEDia(para: hoje, userId: userId, ciclos: ciclos,
                                           calendario: calendario)
    }
}
