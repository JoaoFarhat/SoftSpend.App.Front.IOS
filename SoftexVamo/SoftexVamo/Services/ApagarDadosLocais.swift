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
/// pasta temporária, que não levam o `userId` no nome (saem todos: o servidor
/// gera de novo), e as cópias de quarentena (`.corrompido-*` e
/// `softspend-backup-*`), que não dão para separar.
///
/// Como a conta já não existe no servidor, não há o que sincronizar: os itens
/// são apagados localmente mesmo marcados `.pending`/`deletadoEm` — o sync
/// nunca mais vai rodar para esse usuário.
///
/// Fica no isolamento padrão (`MainActor`), como `RegistroApplePay` e os
/// stores da fila/cartões: a exclusão de conta é uma ação de tela e o
/// `UserModel` não é `nonisolated`.
enum ApagarDadosLocais {
    /// Uma parte da limpeza que não saiu. Sobrar qualquer uma delas é dado da
    /// conta excluída ficando no aparelho — por isso é erro, não só log.
    nonisolated enum Etapa: String, Sendable, CaseIterable {
        /// Viagens, dias, gastos, notas, Open Finance e `UserModel` (SwiftData),
        /// mais a conferência de que nada do usuário sobrou.
        case bancoLocal
        /// Compras do Apple Pay que aguardavam viagem (`compras-apple-pay.json`).
        case filaDeCompras
        /// Cartões do Apple Pay (`cartoes-apple-pay.json`).
        case cartoesApplePay
        /// Relatórios exportados (`relatorio_*`) na pasta temporária.
        case relatoriosExportados
        /// Cópias `.corrompido-*` da fila de compras.
        case copiasCorrompidasDaFila
        /// Cópias `.corrompido-*` da lista de cartões.
        case copiasCorrompidasDosCartoes
        /// Pastas `softspend-backup-*` da quarentena do banco.
        case backupsDoBanco
    }

    /// A limpeza rodou inteira, mas alguma etapa falhou. `falhas` traz cada
    /// etapa com o erro dela (na ordem em que rodaram).
    nonisolated struct FalhaNaLimpeza: Error, LocalizedError {
        let falhas: [(etapa: Etapa, erro: Error)]

        var etapas: [Etapa] { falhas.map(\.etapa) }

        var errorDescription: String? {
            "Limpeza local incompleta: " + falhas
                .map { "\($0.etapa.rawValue) (\(($0.erro as NSError).domain) \(($0.erro as NSError).code))" }
                .joined(separator: ", ")
        }
    }

    /// Frase que a tela de entrada mostra quando a conta saiu do servidor
    /// mas a limpeza local não terminou (`AuthService.deleteAccount`).
    static let mensagemLimpezaIncompleta =
        "Sua conta foi excluída, mas alguns dados não puderam ser apagados deste iPhone. Para apagar tudo, remova o app do iPhone."

    /// Tira do aparelho tudo que é do `userId`:
    ///
    /// - do `contexto`: os `CicloSoftex` (a cascata leva dias, gastos e os
    ///   comprovantes criptografados — o blob mora na linha do gasto), os
    ///   modelos do Open Finance (o módulo está desligado, mas qualquer dado
    ///   dele já gravado também é da conta) e o `UserModel` dela;
    /// - o resumo do widget no App Group (`PainelHoje`);
    /// - os avisos da viagem compartilhada ainda não mostrados
    ///   (`AvisosDaViagem`);
    /// - os itens dela na fila de compras e na lista de cartões do Apple Pay;
    /// - os relatórios exportados (`relatorio_*`) na pasta temporária;
    /// - **todas** as cópias `.corrompido-*` desses dois arquivos — depois
    ///   de tirar os itens, porque ler um arquivo corrompido o põe em
    ///   quarentena e cria mais uma cópia;
    /// - **todas** as pastas `softspend-backup-*` da quarentena do banco em
    ///   `pastaDoBanco`;
    /// - os relatórios exportados (`relatorio_*`) em `pastaTemporaria`.
    ///
    /// Depois do `save`, confere que nada do usuário ficou no banco
    /// (`sobrouDado`, na etapa `bancoLocal`).
    ///
    /// As cópias corrompidas e os backups do banco não dão para separar por
    /// usuário (não abrem, por definição) e guardam também os dados da conta
    /// excluída: saem inteiros. Só servem para recuperação manual, e o que
    /// já estava sincronizado das outras contas volta do servidor.
    ///
    /// Depois do `save`, confere que nada do usuário ficou no banco (sobra é
    /// falha da etapa do banco).
    ///
    /// Cada etapa roda mesmo que uma anterior falhe (tirar o máximo
    /// possível); dentro das etapas de quarentena, uma cópia ou backup que
    /// não sai também não impede os próximos — `QuarentenaArquivo` lança o
    /// primeiro erro depois de tentar todos. No fim, se alguma etapa falhou,
    /// lança `FalhaNaLimpeza` com todas; o chamador mantém o marcador e tenta
    /// de novo na próxima abertura. `removerItem` é a costura de teste da
    /// remoção de arquivo (relatórios, cópias e backups).
    static func apagar(userId: String, contexto: ModelContext,
                       fila: ComprasAguardandoViagem = .shared,
                       cartoes: CartoesApplePay = .shared,
                       defaults: UserDefaults = PainelHojeApp.userDefaults,
                       avisos: any CaixaDeAvisosDaViagem = AvisosDaViagem.shared,
                       pastaTemporaria: URL = FileManager.default.temporaryDirectory,
                       pastaDoBanco: URL = BancoLocal.pastaDoBanco,
                       removerItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
        var falhas: [(etapa: Etapa, erro: Error)] = []
        func etapa(_ nome: Etapa, _ passo: () throws -> Void) {
            do {
                try passo()
            } catch {
                falhas.append((etapa: nome, erro: error))
            }
        }

        etapa(.bancoLocal) { try apagarDoBanco(userId: userId, contexto: contexto) }
        PainelHojeApp.apagar(defaults: defaults)
        // Avisos da viagem compartilhada ainda não mostrados (títulos de viagem).
        _ = avisos.tirar(userId: userId)
        etapa(.filaDeCompras) { try fila.removerTodos(userId: userId) }
        etapa(.cartoesApplePay) { try cartoes.removerTodos(userId: userId) }
        etapa(.relatoriosExportados) {
            try QuarentenaArquivo.apagarItens(em: pastaTemporaria,
                                              comPrefixo: CiclosViewModel.prefixoArquivoExportacao,
                                              removerItem: removerItem)
        }
        etapa(.copiasCorrompidasDaFila) {
            try QuarentenaArquivo.apagarTodas(de: fila.arquivo, removerItem: removerItem)
        }
        etapa(.copiasCorrompidasDosCartoes) {
            try QuarentenaArquivo.apagarTodas(de: cartoes.arquivo, removerItem: removerItem)
        }
        etapa(.backupsDoBanco) {
            try BancoLocal.apagarBackups(em: pastaDoBanco, removerItem: removerItem)
        }

        if !falhas.isEmpty {
            throw FalhaNaLimpeza(falhas: falhas)
        }
    }

    private static func apagarDoBanco(userId: String, contexto: ModelContext) throws {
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
}
