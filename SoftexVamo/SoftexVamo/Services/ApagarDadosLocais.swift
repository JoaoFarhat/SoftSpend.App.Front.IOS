//
//  ApagarDadosLocais.swift
//  SoftexVamo
//
//  Limpeza local ao excluir a conta (docs/publicacao.md §2, "Exclusão de
//  conta pelo app", e docs/exclusao-de-conta.md): depois que a conta deixa
//  de existir no servidor, o aparelho não pode continuar guardando os dados
//  dela.
//

import Foundation
import SwiftData

/// Por que a limpeza não terminou. Qualquer erro deixa o marcador de
/// `LimpezasDeContaPendentes` no lugar e a próxima abertura tenta de novo.
nonisolated enum ErroApagarDadosLocais: Error, Equatable {
    /// O banco abriu só em memória (sem espaço no iPhone): apagar ali não
    /// tira nada do arquivo de verdade.
    case bancoSoEmMemoria
    /// Depois do `save`, ainda há registro do usuário nesta entidade.
    case sobrouDado(String)
}

/// Apaga **todos** os dados locais de um `userId`. Chamado pelo
/// `AuthService` só com a conta confirmada como excluída
/// (`LimpezasDeContaPendentes.Estado.confirmada`) — e de novo a cada
/// abertura, até terminar.
///
/// **Idempotente**: rodar de novo depois de uma falha no meio só apaga o
/// que sobrou; rodar sem nada para apagar não faz nada e não falha.
///
/// Os dados dos outros usuários do aparelho ficam intocados: cada usuário só
/// vê os próprios dados (filtro por `userId`), então a limpeza é por usuário,
/// nunca um `delete(model:)` geral. A exceção são os relatórios exportados na
/// pasta temporária, que não levam o `userId` no nome: saem todos (são cópias
/// que o servidor gera de novo).
///
/// Como a conta já não existe no servidor, não há o que sincronizar: os itens
/// são apagados localmente mesmo marcados `.pending`/`deletadoEm` — o sync
/// nunca mais vai rodar para esse usuário.
///
/// Fica no isolamento padrão (`MainActor`), como `RegistroApplePay` e os
/// stores da fila/cartões: a exclusão de conta é uma ação de tela e o
/// `UserModel` não é `nonisolated`.
enum ApagarDadosLocais {
    /// Tira do aparelho tudo que é do `userId`:
    ///
    /// - os `CicloSoftex` — a cascata leva dias, gastos e os comprovantes
    ///   criptografados (o blob mora na linha do gasto);
    /// - os modelos do Open Finance — o módulo está desligado, mas qualquer
    ///   dado dele já gravado também é da conta;
    /// - o `UserModel` dela;
    /// - o resumo do widget no App Group (`PainelHoje`);
    /// - os itens dela na fila de compras e na lista de cartões do Apple Pay
    ///   (arquivos JSON fora do SwiftData);
    /// - os relatórios exportados (`relatorio_*`) na pasta temporária.
    ///
    /// Depois do `save`, confere que nada do usuário ficou no banco.
    ///
    /// **Lança** em qualquer falha — `fetch`/`save` do SwiftData (banco
    /// ocupado pelo envio), sobra no banco, arquivo da fila ou dos cartões
    /// que não lê ou não grava, relatório que não sai. O chamador mantém o
    /// marcador e tenta de novo na próxima abertura.
    static func apagar(userId: String, contexto: ModelContext,
                       fila: ComprasAguardandoViagem = .shared,
                       cartoes: CartoesApplePay = .shared,
                       defaults: UserDefaults = PainelHojeApp.userDefaults,
                       pastaTemporaria: URL = FileManager.default.temporaryDirectory) throws {
        let ciclos = try contexto.fetch(FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.userId == userId }
        ))
        for ciclo in ciclos {
            contexto.delete(ciclo)
        }

        // Transações e faturas também são filtradas por `userId` (e não só
        // apagadas pela cascata do cartão) porque um registro órfão sem o
        // cartão pai continuaria guardando dado da conta.
        for transacao in try contexto.fetch(FetchDescriptor<TransacaoCartao>(
            predicate: #Predicate { $0.userId == userId }
        )) {
            contexto.delete(transacao)
        }
        for fatura in try contexto.fetch(FetchDescriptor<FaturaCartao>(
            predicate: #Predicate { $0.userId == userId }
        )) {
            contexto.delete(fatura)
        }
        for cartao in try contexto.fetch(FetchDescriptor<CartaoOpenFinance>(
            predicate: #Predicate { $0.userId == userId }
        )) {
            contexto.delete(cartao)
        }

        for usuario in try contexto.fetch(FetchDescriptor<UserModel>(
            predicate: #Predicate { $0.id == userId }
        )) {
            contexto.delete(usuario)
        }

        try contexto.save()
        try conferirQueNadaSobrou(userId: userId, contexto: contexto)

        PainelHojeApp.apagar(defaults: defaults)
        try fila.removerTodos(userId: userId)
        try cartoes.removerTodos(userId: userId)
        try apagarRelatoriosExportados(em: pastaTemporaria)
    }

    /// Conta, depois do `save`, o que ainda é do `userId` em cada entidade
    /// filtrável por ele. Dias e gastos saem pela cascata do ciclo.
    static func conferirQueNadaSobrou(userId: String, contexto: ModelContext) throws {
        if try contexto.fetchCount(FetchDescriptor<CicloSoftex>(
            predicate: #Predicate { $0.userId == userId })) > 0 {
            throw ErroApagarDadosLocais.sobrouDado("CicloSoftex")
        }
        if try contexto.fetchCount(FetchDescriptor<TransacaoCartao>(
            predicate: #Predicate { $0.userId == userId })) > 0 {
            throw ErroApagarDadosLocais.sobrouDado("TransacaoCartao")
        }
        if try contexto.fetchCount(FetchDescriptor<FaturaCartao>(
            predicate: #Predicate { $0.userId == userId })) > 0 {
            throw ErroApagarDadosLocais.sobrouDado("FaturaCartao")
        }
        if try contexto.fetchCount(FetchDescriptor<CartaoOpenFinance>(
            predicate: #Predicate { $0.userId == userId })) > 0 {
            throw ErroApagarDadosLocais.sobrouDado("CartaoOpenFinance")
        }
        if try contexto.fetchCount(FetchDescriptor<UserModel>(
            predicate: #Predicate { $0.id == userId })) > 0 {
            throw ErroApagarDadosLocais.sobrouDado("UserModel")
        }
    }

    /// Apaga os relatórios exportados (`CiclosViewModel.prefixoArquivoExportacao`)
    /// da pasta. Pasta ausente não é erro; arquivo que não sai, lança.
    static func apagarRelatoriosExportados(em pasta: URL) throws {
        let fm = FileManager.default
        let itens: [URL]
        do {
            itens = try fm.contentsOfDirectory(at: pasta, includingPropertiesForKeys: nil)
        } catch {
            guard fm.fileExists(atPath: pasta.path) else { return }
            throw error
        }
        for item in itens
        where item.lastPathComponent.hasPrefix(CiclosViewModel.prefixoArquivoExportacao) {
            try fm.removeItem(at: item)
        }
    }
}
