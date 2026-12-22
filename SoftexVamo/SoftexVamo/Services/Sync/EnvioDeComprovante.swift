//
//  EnvioDeComprovante.swift
//  SoftexVamo
//
//  O que fazer com a nota (comprovante) de um gasto já enviado, sem rede nem
//  banco: a ordem dos ramos e como a resposta é gravada no gasto relido. A
//  mesma fronteira do Android (`EnvioDeComprovante.kt`); o motor (`SyncActor`)
//  só faz o upload/DELETE e chama estas funções.
//

import Foundation

nonisolated enum EnvioDeComprovante {
    /// O passo da nota, na ordem dos ramos (não reordenar):
    /// 1. nota que abre: upload;
    /// 2. remoção pendente: DELETE — não precisa dos bytes nem da chave, então
    ///    vem antes de qualquer ramo de "não abre";
    /// 3. chave indisponível (`keyNotAvailable`, iPhone trancado): espera o
    ///    desbloqueio, bytes intactos;
    /// 4. chave inválida (`invalidKeySize`, ou outro erro de chave): lança —
    ///    o motor marca a falha com a frase genérica e espera crescente;
    /// 5. bytes que a chave atual não abre: falha com `erroNotaNaoAbre`.
    nonisolated enum Passo: Equatable {
        case enviar(Data)
        case remover
        case esperarDesbloqueio
        case erroDaChave(ComprovanteCryptoError)
        case naoAbre
    }

    /// `leitura` é o resultado de `GastosDia.lerComprovante(crypto:)`: bytes
    /// que abrem, `nil` (sem nota ou bytes que não abrem) ou o erro de chave.
    static func passo(leitura: Result<Data?, Error>, paraRemover: Bool) -> Passo {
        let dados: Data?
        let erroDaChave: Error?
        switch leitura {
        case .success(let lidos):
            dados = lidos
            erroDaChave = nil
        case .failure(let erro):
            dados = nil
            erroDaChave = erro
        }
        if let dados { return .enviar(dados) }
        if paraRemover { return .remover }
        guard let erroDaChave else { return .naoAbre }
        let erroCripto = (erroDaChave as? ComprovanteCryptoError) ?? .decryptionFailed
        if erroCripto == .keyNotAvailable { return .esperarDesbloqueio }
        return .erroDaChave(erroCripto)
    }

    static func passo(para gasto: GastosDia, crypto: ComprovanteCrypto) -> Passo {
        let leitura = Result<Data?, Error> { try gasto.lerComprovante(crypto: crypto) }
        return passo(leitura: leitura, paraRemover: gasto.comprovanteParaRemover)
    }

    /// Nota a enviar ou a apagar: qualquer nota guardada segura o gasto, abra
    /// ela ou não. Olha só o campo cifrado (decifrar a nota inteira para isso
    /// era custoso).
    static func temPendente(_ gasto: GastosDia) -> Bool {
        gasto.comprovanteParaRemover || gasto.comprovanteDataCriptografado != nil
    }

    /// Depois de um envio do gasto (ou da nota) que deu certo: `.synced` só se
    /// nada mudou desde a foto e não há nota pendente; com nota pendente o
    /// gasto fica como está até a nota subir. `nil` = não mexer no estado.
    static func desfechoDoGasto(_ atual: GastosDia, mudou: Bool) -> Desfecho? {
        if mudou { return .mudouDuranteEnvio }
        if temPendente(atual) { return nil }
        return .sucesso
    }

    /// Upload aceito: grava a URL e só limpa a nota local se ela ainda é a que
    /// foi enviada — uma foto nova anexada durante o upload sobe depois.
    /// Devolve o desfecho do gasto (`desfechoDoGasto`).
    static func aplicarEnvio(em atual: GastosDia, foto: FotoGasto, comprovanteUrl: String?) -> Desfecho? {
        let mudou = FotoGasto(atual) != foto
        atual.comprovanteUrl = comprovanteUrl
        if atual.comprovanteDataCriptografado == foto.comprovanteDataCriptografado {
            // O arquivo enviado substituiu o anterior no servidor.
            atual.comprovanteDataCriptografado = nil
            atual.comprovanteParaRemover = false
        }
        return desfechoDoGasto(atual, mudou: mudou)
    }

    /// DELETE aceito (ou 404 da API): o servidor ficou sem nota. Um anexo novo
    /// feito durante o DELETE continua guardado e sobe depois.
    static func aplicarRemocao(em atual: GastosDia, foto: FotoGasto) -> Desfecho? {
        let mudou = FotoGasto(atual) != foto
        atual.comprovanteUrl = nil
        atual.comprovanteParaRemover = false
        return desfechoDoGasto(atual, mudou: mudou)
    }

    /// Passos sem chamada à API (nota trancada ou que não abre). Mudou no meio:
    /// passada seguinte, sem contar como falha.
    static func desfechoSemEnvio(_ passo: Passo, atual: GastosDia, foto: FotoGasto) -> Desfecho? {
        if FotoGasto(atual) != foto { return .mudouDuranteEnvio }
        switch passo {
        case .esperarDesbloqueio: return .aguardandoDesbloqueio
        case .naoAbre: return .falha(PoliticaDeReenvio.erroNotaNaoAbre)
        case .enviar, .remover, .erroDaChave: return nil
        }
    }
}
