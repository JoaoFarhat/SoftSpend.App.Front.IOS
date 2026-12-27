//
//  GastosDiaDTO.swift
//  SoftSpend
//
//  Created by Joao Victor on 14/08/26.
//
import Foundation

nonisolated struct GastosDiaResponse: Codable, Sendable {
    let id: Int?
    let clientId: String?
    let dia_id: Int?
    let valor: Decimal
    let titulo: String
    let categoria: Categoria
    let comprovante_url: String?
    let openFinanceStatus: String?
    let openFinanceMatch: ExpenseTransactionMatchResponse?
    /// Gasto em outra moeda (ISO 4217), o valor nessa moeda e a cotação usada
    /// para chegar ao `valor` em reais. `nil` nos gastos em reais e na
    /// resposta de servidor que ainda não conhece os campos.
    var moeda_original: String? = nil
    var valor_original: Decimal? = nil
    var cotacao: Decimal? = nil
    /// `gastos.divisao` como veio (qualquer JSON), em três estados:
    /// `nulo` no gasto só do dono, `ausente` na resposta de servidor que não
    /// conhece o campo — aí o aparelho mantém a divisão que tem
    /// (`GastosDia.divisaoAusenteNaResposta`).
    var divisao: CampoDaResposta<JSONLivre> = .ausente
    /// `gastos.pago_por` (quem pagou) com o texto cru, em três estados:
    /// `ausente` (servidor que não conhece o campo) mantém a marca do
    /// aparelho, `nulo` é "não informado". Leia pelo `quemPagou`.
    var pago_por: CampoDaResposta<String> = .ausente
    /// Viagem compartilhada: id da conta que lançou o gasto. `nulo` = gasto
    /// antigo ou de conta apagada (vale como do dono); `ausente` = servidor
    /// que não conhece o campo (o aparelho mantém o que tem).
    var lancado_por: CampoDaResposta<String> = .ausente
    /// Hora em que o gasto foi criado (`docs/hora-do-gasto.md` do servidor).
    /// Ausente, nula ou ilegível vira `nil`: o aparelho fica com a hora que
    /// tem, e a lista nunca deixa de ser lida por causa dela.
    var criado_em: Date? = nil

    /// A marca da resposta; valor que esta versão não conhece vira `nil`
    /// ("não informado").
    var quemPagou: QuemPagou? {
        QuemPagou(texto: pago_por.conteudo)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case clientId = "client_id"
        case dia_id
        case valor
        case titulo
        case categoria
        case comprovante_url
        case openFinanceStatus = "open_finance_status"
        case openFinanceMatch = "open_finance_match"
        case moeda_original
        case valor_original
        case cotacao
        case divisao
        case pago_por
        case lancado_por
        case criado_em
    }

    // Cria um GastosDia a partir do DTO.
    // IMPORTANTE: O caller deve estabelecer a relação "dia" via "dia.gastos.append(gasto)" ou "gasto.dia = dia.
    nonisolated func toGastosDia() -> GastosDia {
        let gasto = GastosDia(
            clientId: clientId ?? UUID().uuidString,
            valor: valor,
            titulo: titulo,
            categoria: categoria,
            comprovanteUrl: comprovante_url
        )
        gasto.backendId = id
        gasto.moedaOriginal = moeda_original
        gasto.valorOriginal = valor_original
        gasto.cotacao = cotacao
        gasto.divisaoJSON = divisao.conteudo?.textoJSON
        gasto.divisaoAusenteNaResposta = divisao.ausente
        gasto.pagoPor = quemPagou?.rawValue
        gasto.pagoPorAusenteNaResposta = pago_por.ausente
        gasto.lancadoPor = lancado_por.conteudo
        gasto.lancadoPorAusenteNaResposta = lancado_por.ausente
        gasto.aplicarCriadoEmDaResposta(criado_em)
        gasto.syncStatus = .synced
        return gasto
    }
}

nonisolated extension GastosDiaResponse {
    /// Decodificação própria (numa extensão, para manter o init membro a
    /// membro): a `cotacao` vem como texto (o `Decimal` do servidor), e o
    /// `valor_original` é lido como número ou texto. Campo ausente, nulo ou
    /// ilegível vira `nil` em vez de derrubar a leitura da lista. A `divisao`
    /// separa chave ausente de `null` (`CampoDaResposta`).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId)
        dia_id = try c.decodeIfPresent(Int.self, forKey: .dia_id)
        valor = try c.decode(Decimal.self, forKey: .valor)
        titulo = try c.decode(String.self, forKey: .titulo)
        categoria = try c.decode(Categoria.self, forKey: .categoria)
        comprovante_url = try c.decodeIfPresent(String.self, forKey: .comprovante_url)
        openFinanceStatus = try c.decodeIfPresent(String.self, forKey: .openFinanceStatus)
        openFinanceMatch = try c.decodeIfPresent(ExpenseTransactionMatchResponse.self, forKey: .openFinanceMatch)
        moeda_original = (try? c.decodeIfPresent(String.self, forKey: .moeda_original)) ?? nil
        valor_original = c.decimalFlexivel(forKey: .valor_original)
        cotacao = c.decimalFlexivel(forKey: .cotacao)
        divisao = c.campoDaResposta(forKey: .divisao)
        pago_por = c.campoDeTexto(forKey: .pago_por)
        lancado_por = c.campoDeTexto(forKey: .lancado_por)
        criado_em = c.dataFlexivel(forKey: .criado_em)
    }

    /// Escreve como veio: `divisao` ausente fica sem a chave.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(clientId, forKey: .clientId)
        try c.encodeIfPresent(dia_id, forKey: .dia_id)
        try c.encode(valor, forKey: .valor)
        try c.encode(titulo, forKey: .titulo)
        try c.encode(categoria, forKey: .categoria)
        try c.encodeIfPresent(comprovante_url, forKey: .comprovante_url)
        try c.encodeIfPresent(openFinanceStatus, forKey: .openFinanceStatus)
        try c.encodeIfPresent(openFinanceMatch, forKey: .openFinanceMatch)
        try c.encodeIfPresent(moeda_original, forKey: .moeda_original)
        try c.encodeIfPresent(valor_original, forKey: .valor_original)
        try c.encodeIfPresent(cotacao, forKey: .cotacao)
        try c.codificarCampo(divisao, forKey: .divisao)
        try c.codificarCampo(pago_por, forKey: .pago_por)
        try c.codificarCampo(lancado_por, forKey: .lancado_por)
        try c.encodeIfPresent(criado_em, forKey: .criado_em)
    }
}

nonisolated extension KeyedDecodingContainer {
    /// `Decimal` que pode vir como número (`12.5`) ou como texto (`"12.5"`,
    /// como o Pydantic serializa `Decimal`). Ausente, nulo ou ilegível: `nil`.
    func decimalFlexivel(forKey chave: Key) -> Decimal? {
        if let numero = try? decodeIfPresent(Decimal.self, forKey: chave) {
            return numero
        }
        if let texto = try? decodeIfPresent(String.self, forKey: chave) {
            return Decimal(string: texto, locale: Locale(identifier: "en_US_POSIX"))
        }
        return nil
    }

    /// Instante lido de texto pelo `DatasDaAPI.ler` (os três formatos do
    /// fio). Ausente, nulo, de outro tipo ou ilegível: `nil`, sem lançar —
    /// uma hora estranha não derruba a leitura da lista.
    func dataFlexivel(forKey chave: Key) -> Date? {
        guard let texto = (try? decodeIfPresent(String.self, forKey: chave)) ?? nil else { return nil }
        return DatasDaAPI.ler(texto)
    }
}

/// Codifica um opcional sempre com a chave: `null` explícito quando `nil`.
nonisolated private func codificarComNulo<K: CodingKey, T: Encodable>(
    _ valor: T?, _ chave: K, em c: inout KeyedEncodingContainer<K>
) throws {
    if let valor {
        try c.encode(valor, forKey: chave)
    } else {
        try c.encodeNil(forKey: chave)
    }
}

nonisolated struct GastoCreateRequest: Codable, Sendable {
    let client_id: String?
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
    let dia_id: Int
    var moeda_original: String? = nil
    var valor_original: Decimal? = nil
    var cotacao: Decimal? = nil
    /// Divisão do gasto como o aparelho guardou; `nil` vai como `null`.
    var divisao: JSONLivre? = nil
    /// "Divisão a refazer" (`GastosDia.divisaoARefazer`): não manda a chave
    /// `divisao` (o gasto nasce sem divisão no servidor). Não vai no corpo.
    var omitirDivisao: Bool = false
    /// Quem pagou. Só vai no corpo quando há marca: gasto novo "não
    /// informado" sobe sem a chave.
    var pago_por: QuemPagou? = nil
    /// Hora em que o gasto foi lançado no aparelho (`GastosDia.criadoEm`; no
    /// Apple Pay, a hora da compra). Vai só no `POST`, nunca no `PUT`: o
    /// `encoder()` do `DatasDaAPI` a manda em ISO 8601 UTC sem fração.
    var criado_em: Date? = nil

    enum CodingKeys: String, CodingKey {
        case client_id, titulo, valor, categoria, dia_id
        case moeda_original, valor_original, cotacao
        case divisao
        case pago_por
        case criado_em
    }
}

nonisolated extension GastoCreateRequest {
    /// As três chaves de moeda e a `divisao` sempre vão, com `null` no gasto
    /// em reais e no gasto sem divisão (a `divisao` só fica de fora com
    /// `omitirDivisao`). O `pago_por` e o `criado_em` só vão com valor.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(client_id, forKey: .client_id)
        try c.encode(titulo, forKey: .titulo)
        try c.encode(valor, forKey: .valor)
        try c.encode(categoria, forKey: .categoria)
        try c.encode(dia_id, forKey: .dia_id)
        try codificarComNulo(moeda_original, .moeda_original, em: &c)
        try codificarComNulo(valor_original, .valor_original, em: &c)
        try codificarComNulo(cotacao, .cotacao, em: &c)
        if !omitirDivisao {
            try codificarComNulo(divisao, .divisao, em: &c)
        }
        try c.encodeIfPresent(pago_por, forKey: .pago_por)
        try c.encodeIfPresent(criado_em, forKey: .criado_em)
    }
}

nonisolated struct GastoUpdateRequest: Codable, Sendable {
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
    let dia_id: Int?
    var moeda_original: String? = nil
    var valor_original: Decimal? = nil
    var cotacao: Decimal? = nil
    /// Divisão do gasto como o aparelho guardou; `nil` vai como `null`.
    var divisao: JSONLivre? = nil
    /// "Divisão a refazer" (`GastosDia.divisaoARefazer`): não manda a chave
    /// `divisao`, e o servidor mantém a dele sem validar contra o valor
    /// novo. Não vai no corpo.
    var omitirDivisao: Bool = false
    /// Quem pagou; só vai com `enviarPagoPor` (`nil` vira `null` explícito).
    var pago_por: QuemPagou? = nil
    /// A pessoa mexeu na marca (`GastosDia.pagoPorMexido`): só então a chave
    /// `pago_por` vai. Sem ela, o servidor mantém a marca que tem (posta em
    /// outro aparelho, por exemplo). Não vai no corpo.
    var enviarPagoPor: Bool = false

    enum CodingKeys: String, CodingKey {
        case titulo, valor, categoria, dia_id
        case moeda_original, valor_original, cotacao
        case divisao
        case pago_por
    }
}

nonisolated extension GastoUpdateRequest {
    /// O `PUT` manda as três chaves de moeda sempre, com `null` explícito no
    /// gasto em reais: chave ausente faz o servidor manter o valor antigo
    /// (um gasto editado de euros para reais ficaria com a cotação velha).
    /// A `divisao` também vai sempre, com `null` no gasto sem divisão: quem
    /// decide manter é o aparelho (`MudancaNaDivisao.manter` reenvia a que
    /// está guardada). Só a "divisão a refazer" (`omitirDivisao`) fica de
    /// fora. O `pago_por` é o contrário: só vai quando a pessoa mexeu
    /// (`enviarPagoPor`), com `null` quando ela limpou a marca.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(titulo, forKey: .titulo)
        try c.encode(valor, forKey: .valor)
        try c.encode(categoria, forKey: .categoria)
        try c.encodeIfPresent(dia_id, forKey: .dia_id)
        try codificarComNulo(moeda_original, .moeda_original, em: &c)
        try codificarComNulo(valor_original, .valor_original, em: &c)
        try codificarComNulo(cotacao, .cotacao, em: &c)
        if !omitirDivisao {
            try codificarComNulo(divisao, .divisao, em: &c)
        }
        if enviarPagoPor {
            try codificarComNulo(pago_por, .pago_por, em: &c)
        }
    }
}
