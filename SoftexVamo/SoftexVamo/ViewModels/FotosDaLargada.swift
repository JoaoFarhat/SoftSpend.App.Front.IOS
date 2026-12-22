//
//  FotosDaLargada.swift
//  SoftexVamo
//
//  Resposta atrasada da leitura do servidor (mesma regra do Android): a
//  leitura (`GET /ciclos/{id}/dias`, `GET /ciclos/resumo`) tira, na largada,
//  uma foto em memória de cada viagem, dia e gasto local. Ao aplicar a
//  resposta, item que existia na largada só é sobrescrito se a foto de agora é
//  igual à da largada. Se mudou no meio (o usuário editou e o `SyncActor` até
//  já subiu a edição, deixando o item `.synced`), a resposta é velha para ele:
//  fica como está, e a próxima leitura traz a versão nova.
//
//  Item sem foto (não existia na largada, ou é de outra viagem) segue a regra
//  de antes. Nada daqui vai para o banco nem para o log.
//

import Foundation

@MainActor
final class FotosDaLargada {

    /// Viagem: os campos do envio (`FotoCiclo`) e o total, que muda a cada
    /// gasto lançado, editado ou apagado.
    struct Viagem: Equatable {
        let envio: FotoCiclo
        let gastoTotal: Decimal

        init(_ ciclo: CicloSoftex) {
            envio = FotoCiclo(ciclo)
            gastoTotal = ciclo.gasto_total
        }
    }

    /// Dia: os campos do envio (`FotoDia`) e o saldo, que muda a cada gasto.
    struct Dia: Equatable {
        let envio: FotoDia
        let saldo: Decimal

        init(_ dia: DiaSoftex) {
            envio = FotoDia(dia)
            saldo = dia.saldo
        }
    }

    private var viagens: [UUID: Viagem] = [:]
    private var dias: [UUID: Dia] = [:]
    private var gastos: [UUID: FotoGasto] = [:]

    init() {}

    /// Fotografa as viagens (sem os dias).
    func fotografar(viagens ciclos: [CicloSoftex]) {
        for ciclo in ciclos { viagens[ciclo.id] = Viagem(ciclo) }
    }

    /// Fotografa os dias da viagem e os gastos deles, pela relação (sem fetch).
    func fotografar(diasDe ciclo: CicloSoftex) {
        for dia in ciclo.dias ?? [] {
            dias[dia.id] = Dia(dia)
            for gasto in dia.gastos { gastos[gasto.id] = FotoGasto(gasto) }
        }
    }

    // MARK: Mudou desde a largada?

    /// `true` só se o item tinha foto e ela não bate mais.
    func mudou(_ ciclo: CicloSoftex) -> Bool {
        guard let foto = viagens[ciclo.id] else { return false }
        return foto != Viagem(ciclo)
    }

    func mudou(_ dia: DiaSoftex) -> Bool {
        guard let foto = dias[dia.id] else { return false }
        return foto != Dia(dia)
    }

    func mudou(_ gasto: GastosDia) -> Bool {
        guard let foto = gastos[gasto.id] else { return false }
        return foto != FotoGasto(gasto)
    }

    // MARK: Gravação feita pela própria leitura

    /// Depois que a leitura grava no item, a foto passa a ser a do que ela
    /// gravou: a página seguinte não confunde a própria gravação com uma
    /// edição do usuário.
    func registrar(_ ciclo: CicloSoftex) { viagens[ciclo.id] = Viagem(ciclo) }
    func registrar(_ dia: DiaSoftex) { dias[dia.id] = Dia(dia) }
    func registrar(_ gasto: GastosDia) { gastos[gasto.id] = FotoGasto(gasto) }

    /// Para mexer num gasto que a leitura não sobrescreve (dedup): se ele não
    /// tinha mudado, a foto acompanha a mudança; se tinha, a edição continua
    /// sendo vista como edição.
    func acompanhar(_ gasto: GastosDia, _ mudanca: () -> Void) {
        let estavaIgual = !mudou(gasto)
        mudanca()
        if estavaIgual, gastos[gasto.id] != nil { registrar(gasto) }
    }
}
