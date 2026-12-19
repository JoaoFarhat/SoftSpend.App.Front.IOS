//
//  PainelHojeApp.swift
//  SoftSpend
//
//  Monta o `PainelHoje` (Compartilhado/PainelHoje.swift), grava no App
//  Group e manda o widget recarregar quando o conteúdo muda. Lado do app:
//  usa os modelos SwiftData (`ResumoViagem`, `cicloDoInicio`) e WidgetKit —
//  o struct em si fica no arquivo compartilhado, que o widget também compila.
//

import Foundation
import SwiftData
import WidgetKit
import os

/// Fica no isolamento padrão (`MainActor`), como os outros serviços do app:
/// quem chama (`CiclosViewModel`, `RegistroApplePay`, `MainView`) já está lá.
enum PainelHojeApp {
    private static let logger = Logger(subsystem: "br.com.softspend", category: "PainelHoje")

    /// `UserDefaults` do App Group; cai no `.standard` quando o entitlement
    /// não está no perfil — o resumo só não sai do app, sem quebrar nada.
    static var userDefaults: UserDefaults {
        UserDefaults(suiteName: PainelHoje.suite) ?? .standard
    }

    /// Recarrega as timelines do widget; injetável para os testes contarem
    /// as recargas (produção: `WidgetCenter`).
    static var recarregarWidget: () -> Void = {
        WidgetCenter.shared.reloadTimelines(ofKind: PainelHoje.kindWidget)
    }

    /// Resumo da viagem do início (a que contém hoje; senão a próxima, senão
    /// a última — `cicloDoInicio`), com os dias e gastos de `ResumoViagem`,
    /// que já ignora os marcados `deletadoEm`. `nil` sem usuário ou sem
    /// viagem — o chamador decide entre gravar e apagar (`atualizar`).
    /// O `calendario` (fuso de quem chama, sem padrão) só converte `hoje`; os
    /// dias vão como as datas de calendário que são.
    static func montar(ciclos: [CicloSoftex], userId: String, hoje: Date,
                       calendario: Calendar) -> PainelHoje? {
        guard !userId.isEmpty else { return nil }
        let vivos = ciclos.filter { $0.deletadoEm == nil && $0.userId == userId }
        guard let ciclo = cicloDoInicio(vivos, hoje: hoje, calendario: calendario) else { return nil }
        let resumo = ResumoViagem(ciclo: ciclo, hoje: hoje, calendario: calendario)
        return PainelHoje(
            userId: userId,
            cicloId: ciclo.id,
            cidade: ciclo.titulo,
            diaria: resumo.diaria,
            dias: resumo.dias.map { DiaPainel(data: $0.data.texto, gasto: $0.gasto) }
        )
    }

    /// Regrava o resumo lendo as viagens vivas do banco. É o caminho dos
    /// gatilhos que não passaram por uma lista carregada na tela — em
    /// particular o `scenePhase == .background`. Leitura que falha não apaga
    /// o resumo bom que já estava gravado: nada muda, o widget não recarrega
    /// e o log leva só o tipo do erro. Lista lida e vazia continua apagando.
    @discardableResult
    static func atualizar(contexto: ModelContext, userId: String, hoje: Date = .now,
                          defaults: UserDefaults? = nil, calendario: Calendar,
                          buscarCiclos: @MainActor (String, ModelContext) throws -> [CicloSoftex] = {
                              try CiclosLocais.vivosOuErro(userId: $0, em: $1)
                          }) -> Bool {
        let destino = defaults ?? userDefaults
        // Com o bloqueio ligado o resumo sai independentemente das viagens:
        // não precisa ler o banco para apagar (e uma falha não o manteria).
        if PainelHoje.bloqueioAtivo(em: destino) {
            return atualizar(ciclos: [], userId: userId, hoje: hoje,
                             defaults: destino, calendario: calendario)
        }
        let ciclos: [CicloSoftex]
        do {
            ciclos = try buscarCiclos(userId, contexto)
        } catch {
            logger.error("Painel de hoje mantido; falha ao ler as viagens (\(String(describing: type(of: error)), privacy: .public))")
            return false
        }
        return atualizar(ciclos: ciclos, userId: userId, hoje: hoje,
                         defaults: defaults, calendario: calendario)
    }

    /// A chave "Bloquear o app" mudou: regrava (ligado, apaga o resumo;
    /// desligado, monta de novo com as viagens do banco) e recarrega o widget
    /// sempre — o conteúdo dele depende da chave mesmo sem resumo gravado.
    static func bloqueioMudou(contexto: ModelContext, userId: String,
                              defaults: UserDefaults? = nil) {
        atualizar(contexto: contexto, userId: userId, defaults: defaults,
                  calendario: DiaDoCalendario.calendarioDoAparelho())
        recarregarWidget()
    }

    /// Apaga o resumo e avisa o widget quando havia algo gravado. Usado no
    /// logout e na exclusão de conta, para o painel não continuar mostrando
    /// os gastos da conta que saiu.
    @discardableResult
    static func apagar(defaults: UserDefaults? = nil) -> Bool {
        let apagou = PainelHoje.apagar(em: defaults ?? userDefaults)
        if apagou { recarregarWidget() }
        return apagou
    }

    /// Regrava o resumo no App Group e pede a recarga das timelines só
    /// quando o conteúdo mudou — incluindo virar `nil` (sem viagem, conta
    /// trocada), que apaga o resumo para o widget não mostrar dado velho.
    /// Devolve `true` quando o conteúdo mudou (e o widget foi recarregado)
    /// — é o que os testes conferem sem tocar no `recarregarWidget`,
    /// global compartilhado com as suítes que rodam em paralelo.
    @discardableResult
    static func atualizar(ciclos: [CicloSoftex], userId: String, hoje: Date = .now,
                          defaults: UserDefaults? = nil, calendario: Calendar) -> Bool {
        let destino = defaults ?? userDefaults
        let mudou: Bool
        // Com "Bloquear o app" ligado nenhum valor da viagem sai do app: o
        // resumo é apagado e o widget mostra só "Abra o app para ver"
        // (`PainelHoje.conteudoDoWidget`; docs/bloqueio-do-app.md).
        if PainelHoje.bloqueioAtivo(em: destino) {
            mudou = PainelHoje.apagar(em: destino)
        } else if let painel = montar(ciclos: ciclos, userId: userId, hoje: hoje, calendario: calendario) {
            mudou = PainelHoje.gravar(painel, em: destino)
        } else {
            mudou = PainelHoje.apagar(em: destino)
        }
        if mudou { recarregarWidget() }
        return mudou
    }
}
