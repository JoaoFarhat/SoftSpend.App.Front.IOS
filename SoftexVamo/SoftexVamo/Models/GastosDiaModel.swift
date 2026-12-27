//
//  GastosDiaModel.swift
//  SoftexVamo
//
//  Created by Joao Victor on 14/08/26.
//

import SwiftData
import Foundation
import os

@Model
nonisolated final class GastosDia {
    private static let logger = Logger(subsystem: "br.com.softspend", category: "GastosDiaModel")

    @Attribute(.unique) var id: UUID
    
    var clientId: String
    var backendId: Int?
    @Transient
    var diaId: Int? {
        return dia?.backendId
    }
    var dia: DiaSoftex?
    var valor: Decimal

    /// Gasto feito em outra moeda (campos do `SoftSpendSchemaV2`; `nil` nos
    /// gastos do V1 e nos feitos em reais): a moeda (ISO 4217), o valor
    /// nessa moeda e a cotação usada para chegar ao `valor`.
    var moedaOriginal: String? = nil
    var valorOriginal: Decimal? = nil
    var cotacao: Decimal? = nil

    /// Quem pagou e entre quem o gasto foi dividido: o JSON de
    /// `gastos.divisao` do servidor guardado como texto. Campo do
    /// `SoftSpendSchemaV4`; `nil` nos gastos antigos e nos só do dono.
    /// Guardado como veio (`JSONLivre`); leia pelo `divisao` e grave pelo
    /// `MudancaNaDivisao`.
    var divisaoJSON: String? = nil

    /// A divisão lida do `divisaoJSON`. `nil` sem divisão ou numa forma que
    /// esta versão não entende (o texto guardado fica intacto).
    @Transient
    var divisao: DivisaoDoGasto? {
        JSONLivre.ler(DivisaoDoGasto.self, de: divisaoJSON)
    }

    /// O `divisao` do pedido ao servidor; `nil` vai como `null` explícito.
    @Transient
    var divisaoParaEnvio: JSONLivre? {
        JSONLivre(textoJSON: divisaoJSON)
    }

    /// Só no gasto montado de uma resposta do servidor (nunca gravado): a
    /// resposta veio **sem** a chave `divisao` (servidor que não conhece o
    /// campo). Quem copia a resposta para o gasto do aparelho mantém a
    /// divisão que ele tem, em vez de apagá-la (`CampoDaResposta`).
    @Transient
    var divisaoAusenteNaResposta: Bool = false

    /// Copia a divisão de um gasto montado da resposta do servidor: resposta
    /// sem a chave `divisao` mantém a do aparelho; `null` tira e valor troca.
    /// Quem chama já conferiu que não há alteração local.
    func receberDivisaoDoServidor(de resposta: GastosDia) {
        guard !resposta.divisaoAusenteNaResposta else { return }
        divisaoJSON = resposta.divisaoJSON
    }

    /// "Divisão a refazer" (regra 4 do plano da divisão): dividido por
    /// valores e o valor do gasto mudou depois, então as partes não somam
    /// mais. O pedido não manda a chave `divisao` — o servidor mantém a que
    /// tem sem validar (com a chave, recusaria com 422 e o gasto ficaria
    /// falhando) — e o acerto mostra a pendência (`AcertoDaViagem.aRefazer`).
    @Transient
    var divisaoARefazer: Bool {
        guard let divisao else { return false }
        return !divisao.fecha(com: valor)
    }

    /// Quem pagou o gasto: o texto cru de `gastos.pago_por` (`PROPRIO`,
    /// `EMPRESA` ou `ADIANTAMENTO`). Campo do `SoftSpendSchemaV5`; `nil` =
    /// "não informado", inclusive nos gastos antigos. Leia pelo `quemPagou`
    /// e grave pelo `MudancaNoQuemPagou`.
    var pagoPor: String? = nil

    /// A pessoa mexeu na marca e o envio ainda não a levou. Só com ele o
    /// `PUT` manda a chave `pago_por` (`null` quando a marca foi limpa); sem
    /// ele a chave não vai e o servidor mantém a marca posta em outro
    /// aparelho. Volta a `false` depois do envio que levou a marca. Campo do
    /// `SoftSpendSchemaV5`.
    var pagoPorMexido: Bool = false

    /// A marca lida do `pagoPor`; `nil` = "não informado".
    @Transient
    var quemPagou: QuemPagou? {
        QuemPagou(texto: pagoPor)
    }

    /// Só no gasto montado de uma resposta do servidor (nunca gravado): a
    /// resposta veio **sem** a chave `pago_por`. Quem copia a resposta para
    /// o gasto do aparelho mantém a marca que ele tem (`CampoDaResposta`).
    @Transient
    var pagoPorAusenteNaResposta: Bool = false

    /// Copia a marca de um gasto montado da resposta do servidor: resposta
    /// sem a chave mantém a do aparelho; `null` ou valor desconhecido tira;
    /// valor conhecido troca. Quem chama já conferiu que não há alteração
    /// local.
    func receberPagoPorDoServidor(de resposta: GastosDia) {
        guard !resposta.pagoPorAusenteNaResposta else { return }
        pagoPor = resposta.quemPagou?.rawValue
    }

    /// Id da conta que lançou o gasto (`lancado_por` do servidor), na viagem
    /// compartilhada. Campo do `SoftSpendSchemaV6`; `nil` nos gastos antigos,
    /// nos de conta apagada e nos lançados aqui que ainda não subiram — vale
    /// como do dono. Só leitura: o app nunca o envia (o servidor grava quem
    /// fez o `POST`).
    var lancadoPor: String? = nil

    /// Só no gasto montado de uma resposta do servidor (nunca gravado): a
    /// resposta veio sem a chave `lancado_por` (servidor antigo). Quem copia
    /// mantém o que o aparelho tem.
    @Transient
    var lancadoPorAusenteNaResposta: Bool = false

    /// Copia quem lançou de um gasto montado da resposta do servidor: sem a
    /// chave mantém; `null` (gasto antigo ou de conta apagada) tira.
    func receberLancadoPorDoServidor(de resposta: GastosDia) {
        guard !resposta.lancadoPorAusenteNaResposta, lancadoPor != resposta.lancadoPor else { return }
        lancadoPor = resposta.lancadoPor
    }

    /// Só no gasto montado de uma resposta do servidor (nunca gravado): o
    /// `criado_em` que veio, `nil` quando a chave faltou, veio nula ou
    /// ilegível. Separa "o servidor mandou a hora" do `criadoEm` padrão (a
    /// hora da leitura).
    @Transient
    var criadoEmDoServidor: Date? = nil

    /// Monta a hora de uma resposta: só troca o `criadoEm` quando o servidor
    /// a mandou.
    func aplicarCriadoEmDaResposta(_ criado: Date?) {
        criadoEmDoServidor = criado
        if let criado { criadoEm = criado }
    }

    /// Copia a hora de um gasto montado da resposta: fica a mais antiga
    /// (`HoraDoServidor.menor`). Vale mesmo com alteração local — a hora não
    /// é editável nem enviada no `PUT` — e não mexe em `syncStatus`.
    func receberCriadoEmDoServidor(de resposta: GastosDia) {
        let hora = HoraDoServidor.menor(criadoEm, resposta.criadoEmDoServidor)
        if hora != criadoEm { criadoEm = hora }
    }

    var titulo: String
    var categoria: Categoria
    var comprovanteUrl: String?
    var comprovanteDataCriptografado: Data?

    @Transient
    var comprovanteData: Data? {
        do {
            return try lerComprovante()
        } catch {
            GastosDia.logger.error("ComprovanteCrypto: nota fiscal indisponível: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Abre a nota guardada no aparelho.
    ///
    /// - `nil`: não há nota, ou os bytes não abrem com a chave atual (logado).
    /// - lança `ComprovanteCryptoError.keyNotAvailable`: a chave não está
    ///   acessível agora (ex.: iPhone trancado). A nota pode estar boa e deve
    ///   ser tentada de novo, sem falha nem "Descartar nota".
    /// - lança `ComprovanteCryptoError.invalidKeySize`: a chave guardada tem
    ///   tamanho errado; não volta sozinha (o sync marca falha).
    func lerComprovante(crypto: ComprovanteCrypto = .shared) throws -> Data? {
        try Self.lerComprovante(
            dadosCriptografados: comprovanteDataCriptografado,
            crypto: crypto
        )
    }

    /// Mesma leitura sem o `@Model`: quem vai sair da thread principal carrega
    /// só os bytes cifrados, em vez de atravessar actors com o objeto do SwiftData.
    static func lerComprovante(
        dadosCriptografados: Data?,
        crypto: ComprovanteCrypto = .shared
    ) throws -> Data? {
        guard let dadosCriptografados else { return nil }
        do {
            return try crypto.descriptografar(dadosCriptografados)
        } catch let erro as ComprovanteCryptoError where erro == .keyNotAvailable || erro == .invalidKeySize {
            throw erro
        } catch {
            GastosDia.logger.error("ComprovanteCrypto: falha ao descriptografar comprovante: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Grava a nota cifrada no aparelho.
    ///
    /// Lança `ComprovanteCryptoError` quando a chave não está acessível: quem
    /// chama avisa a tela em vez de a nota anexada sumir sem aviso (o setter
    /// antigo de `comprovanteData` apagava a nota guardada e só logava).
    func gravarComprovante(_ dados: Data, crypto: ComprovanteCrypto = .shared) throws {
        comprovanteDataCriptografado = try crypto.criptografar(dados)
    }

    /// Tira a nota guardada no aparelho (remover não passa pela cifra).
    func removerComprovante() {
        comprovanteDataCriptografado = nil
    }

    var comprovanteParaRemover: Bool = false

    /// MIME do comprovante pendente de upload.
    ///
    /// Precisa ser persistido porque o backend valida os magic bytes: enviar um
    /// PDF declarado como `image/jpeg` volta 400. Tem default para a migração
    /// leve do SwiftData nos registros que já existem.
    var comprovanteMime: String = "image/jpeg"

    @Transient
    var comprovanteEhPdf: Bool {
        comprovanteMime == "application/pdf" || (comprovanteUrl?.contains(".pdf") ?? false)
    }

    
    var syncStatusRaw: String = SyncStatus.pending.rawValue
    @Transient
    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }
    var syncError: String?
    var tentativas: Int = 0
    var proximaTentativaEm: Date?
    var criadoEm: Date = Date.now
    var atualizadoEm: Date = Date.now
    var deletadoEm: Date?

    var openFinanceStatusRaw: String = OpenFinanceMatchStatus.pendente.rawValue
    var openFinanceMatchBackendId: Int?
    var openFinanceTransactionBackendId: Int?
    var openFinanceProviderTransactionId: String?
    var openFinanceTransactionDescription: String?
    var openFinanceTransactionAmount: Decimal?
    var openFinanceTransactionDate: Date?
    var openFinanceMatchScore: Int?
    var openFinanceMatchConfirmed: Bool = false

    @Transient
    var openFinanceStatus: OpenFinanceMatchStatus {
        get { OpenFinanceMatchStatus(rawValue: openFinanceStatusRaw) ?? .pendente }
        set { openFinanceStatusRaw = newValue.rawValue }
    }
    
    init(
        id: UUID = UUID(),
        clientId: String = UUID().uuidString,
        valor: Decimal,
        titulo: String,
        categoria: Categoria,
        dia: DiaSoftex? = nil,
        backendId: Int? = nil,
        comprovanteUrl: String? = nil,
        comprovanteMime: String = "image/jpeg",
        comprovanteParaRemover: Bool = false
    ) {
        self.id = id
        self.clientId = clientId
        self.valor = valor
        self.titulo = titulo
        self.categoria = categoria
        self.dia = dia
        self.backendId = backendId
        self.comprovanteUrl = comprovanteUrl
        self.comprovanteDataCriptografado = nil
        self.comprovanteMime = comprovanteMime
        self.comprovanteParaRemover = comprovanteParaRemover

        self.tentativas = 0
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }

    convenience init(from dto: GastosDiaResponse) {
        self.init(
            clientId: dto.clientId ?? UUID().uuidString,
            valor: dto.valor,
            titulo: dto.titulo,
            categoria: dto.categoria,
            backendId: dto.id,
            comprovanteUrl: dto.comprovante_url
        )
        self.moedaOriginal = dto.moeda_original
        self.valorOriginal = dto.valor_original
        self.cotacao = dto.cotacao
        self.divisaoJSON = dto.divisao.conteudo?.textoJSON
        self.divisaoAusenteNaResposta = dto.divisao.ausente
        self.pagoPor = dto.quemPagou?.rawValue
        self.pagoPorAusenteNaResposta = dto.pago_por.ausente
        self.lancadoPor = dto.lancado_por.conteudo
        self.lancadoPorAusenteNaResposta = dto.lancado_por.ausente
        aplicarCriadoEmDaResposta(dto.criado_em)
        self.syncStatus = .synced
        aplicarOpenFinanceStatus(dto.openFinanceStatus, match: dto.openFinanceMatch)
    }

    func aplicarOpenFinanceStatus(_ status: String?, match: ExpenseTransactionMatchResponse?) {
        openFinanceStatusRaw = status ?? OpenFinanceMatchStatus.pendente.rawValue
        openFinanceMatchBackendId = match?.id
        openFinanceTransactionBackendId = match?.cartaoTransacaoId
        openFinanceProviderTransactionId = match?.providerTransactionId
        openFinanceTransactionDescription = match?.transactionDescription
        openFinanceTransactionAmount = match?.transactionAmount
        openFinanceTransactionDate = match?.transactionDate
        openFinanceMatchScore = match?.score
        openFinanceMatchConfirmed = match?.confirmedByUser ?? false
    }

    func limparOpenFinanceMatch() {
        aplicarOpenFinanceStatus(OpenFinanceMatchStatus.pendente.rawValue, match: nil)
    }

    func copiarOpenFinance(de outro: GastosDia) {
        openFinanceStatusRaw = outro.openFinanceStatusRaw
        openFinanceMatchBackendId = outro.openFinanceMatchBackendId
        openFinanceTransactionBackendId = outro.openFinanceTransactionBackendId
        openFinanceProviderTransactionId = outro.openFinanceProviderTransactionId
        openFinanceTransactionDescription = outro.openFinanceTransactionDescription
        openFinanceTransactionAmount = outro.openFinanceTransactionAmount
        openFinanceTransactionDate = outro.openFinanceTransactionDate
        openFinanceMatchScore = outro.openFinanceMatchScore
        openFinanceMatchConfirmed = outro.openFinanceMatchConfirmed
    }
    
    @Transient
    var temComprovante: Bool {
        comprovanteUrl != nil
    }
    
    func toDTO() -> GastosDiaResponse {
        GastosDiaResponse(
            id: backendId,
            clientId: clientId,
            dia_id: diaId,
            valor: valor,
            titulo: titulo,
            categoria: categoria,
            comprovante_url: comprovanteUrl,
            openFinanceStatus: openFinanceStatusRaw,
            openFinanceMatch: openFinanceMatchBackendId.map {
                ExpenseTransactionMatchResponse(
                    id: $0,
                    gastoId: backendId ?? 0,
                    cartaoTransacaoId: openFinanceTransactionBackendId ?? 0,
                    providerTransactionId: openFinanceProviderTransactionId,
                    transactionDescription: openFinanceTransactionDescription,
                    transactionAmount: openFinanceTransactionAmount,
                    transactionDate: openFinanceTransactionDate,
                    status: openFinanceStatusRaw,
                    score: openFinanceMatchScore ?? 0,
                    method: "RULES",
                    confirmedByUser: openFinanceMatchConfirmed,
                    matchedAt: Date.now
                )
            },
            moeda_original: moedaOriginal,
            valor_original: valorOriginal,
            cotacao: cotacao,
            divisao: CampoDaResposta(divisaoParaEnvio),
            pago_por: CampoDaResposta(pagoPor),
            lancado_por: CampoDaResposta(lancadoPor)
        )
    }
    
    static let examples = [
        GastosDia(valor: 20, titulo: "Almoco", categoria: .ALIMENTACAO),
        GastosDia(valor: 30, titulo: "Jantar", categoria: .ALIMENTACAO),
        GastosDia(valor: 10, titulo: "Uber", categoria: .TRANSPORTE)
    ]
    
    static let example = GastosDia(valor: 12, titulo: "Uber", categoria: .TRANSPORTE)
}

/// O que a edição de um gasto faz com a moeda dele (`CiclosViewModel.editGasto`).
nonisolated enum MoedaDoGasto: Equatable, Sendable {
    /// Não informado: fica a moeda, o valor original e a cotação que o gasto
    /// já tem (e o `PUT` os reenvia).
    case manter
    /// Gasto em reais: limpa os três (o `PUT` manda `null` nas três chaves).
    case reais
    /// Gasto em outra moeda (ISO 4217), com o valor nela e a cotação usada.
    case definir(moeda: String, valor: Decimal, cotacao: Decimal)

    func aplicar(em gasto: GastosDia) {
        switch self {
        case .manter:
            return
        case .reais:
            gasto.moedaOriginal = nil
            gasto.valorOriginal = nil
            gasto.cotacao = nil
        case let .definir(moeda, valor, cotacao):
            gasto.moedaOriginal = moeda
            gasto.valorOriginal = valor
            gasto.cotacao = cotacao
        }
    }
}

/// O que a criação ou a edição de um gasto faz com a divisão dele
/// (`CiclosViewModel.editGasto`), no molde do `MoedaDoGasto`.
nonisolated enum MudancaNaDivisao: Equatable, Sendable {
    /// Não informado: fica a divisão que o gasto já tem (e o `PUT` a reenvia
    /// como está). É o padrão — a tela de hoje não conhece divisão e não pode
    /// apagar a feita em outro aparelho. Se o valor mudar num gasto dividido
    /// por valores, ele vira "divisão a refazer" (`divisaoARefazer`).
    case manter
    /// Gasto só do dono: tira a divisão (o `PUT` manda `divisao: null`).
    case remover
    /// Divide o gasto assim.
    case definir(DivisaoDoGasto)

    func aplicar(em gasto: GastosDia) {
        switch self {
        case .manter:
            return
        case .remover:
            gasto.divisaoJSON = nil
        case .definir(let divisao):
            gasto.divisaoJSON = JSONLivre.texto(de: divisao)
        }
    }
}

nonisolated extension DivisaoDoGasto {
    /// Se a divisão vale para um gasto deste `valor` em reais. No modo
    /// `valores` as partes precisam somar o valor exato (o servidor recusa
    /// com 422 a chave `divisao` que não fecha); no modo `igual` a conta é
    /// refeita a cada leitura e vale para qualquer valor.
    func fecha(com valor: Decimal) -> Bool {
        switch modo {
        case .igual:
            return true
        case .valores:
            guard let partes else { return false }
            return partes.values.reduce(0, +) == valor
        }
    }
}

nonisolated struct GastoApagado: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        "Este gasto foi apagado. A edição não foi salva."
    }
}

nonisolated struct DiaApagado: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        "Este dia não faz mais parte da viagem. O gasto não foi salvo."
    }
}

/// A divisão por valores pedida tem partes que não somam o valor do gasto
/// (regra 4 do plano: "só salva quando a soma bate"). Lançado pelo
/// `CiclosViewModel` antes de mexer no banco; a tela mostra o
/// `localizedDescription` sem fechar o formulário.
nonisolated struct ErroDivisaoNaoFecha: LocalizedError, Equatable {
    var errorDescription: String? {
        "As partes da divisão precisam somar o valor do gasto."
    }
}

nonisolated struct GastoExtraidoResponse: Codable, Sendable {
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
}
