//
//  DiaSoftexModel.swift
//  SoftSpend
//
//  Created by Joao Victor on 14/08/26.
//
import SwiftData
import Foundation

@Model
nonisolated final class DiaSoftex {
    @Attribute(.unique) var id: UUID

    var clientId: String
    var backendId: Int?
    var ciclo: CicloSoftex?
    @Relationship(deleteRule: .cascade, inverse: \GastosDia.dia) var gastos: [GastosDia]

    /// Coluna antiga do dia, de quando ele era um instante (a meia-noite do
    /// fuso do aparelho). Desde o `SoftSpendSchemaV3` o dia é `dataLocal`;
    /// esta coluna fica só para a migração ler (`preencherDataLocal`) e guarda
    /// a meia-noite UTC do dia. Privada para ninguém ler o dia por ela.
    private var data: Date

    /// O dia como data de calendário `"yyyy-MM-dd"` (`docs/fuso-horario.md`),
    /// campo do `SoftSpendSchemaV3`. Vazio só num banco antigo antes da
    /// migração preencher (`preencherDataLocal`, ao abrir o banco). Leia e
    /// grave pelo `diaCivil`.
    private(set) var dataLocal: String = ""

    var saldo: Decimal

    var syncStatusRaw: String = SyncStatus.pending.rawValue

    @Transient
    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
        set { syncStatusRaw = newValue.rawValue }
    }

    /// O dia da viagem. Nunca um instante: "21/07" é 21/07 em qualquer fuso.
    @Transient
    var diaCivil: DiaCivil {
        get {
            // `dataLocal` vazio (banco ainda não migrado) cai na regra do
            // servidor sobre a coluna antiga — a mesma da migração quando o
            // fuso do aparelho não ajuda; nunca um fuso padrão.
            DiaCivil(texto: dataLocal) ?? DiaCivil.doInstanteDoServidor(data)
        }
        set {
            dataLocal = newValue.texto
            data = newValue.meiaNoiteUTC
        }
    }

    var syncError: String?
    var tentativas: Int = 0
    var proximaTentativaEm: Date?
    var criadoEm: Date = Date.now
    var atualizadoEm: Date = Date.now
    var deletadoEm: Date?

    init(
        id: UUID = UUID(),
        clientId: String = UUID().uuidString,
        dia: DiaCivil,
        saldo: Decimal,
        gastos: [GastosDia] = []
    ) {
        self.id = id
        self.clientId = clientId
        self.data = dia.meiaNoiteUTC
        self.dataLocal = dia.texto
        self.saldo = saldo
        self.gastos = gastos

        self.tentativas = 0
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }

    convenience init(from dto: DiaSoftexResponse) {
        // Com `data_local`, o dia é ele; sem (servidor antigo), a regra do
        // servidor sobre o instante (`DiaSoftexResponse.diaCivil`).
        self.init(
            clientId: dto.clientId ?? UUID().uuidString,
            dia: dto.diaCivil,
            saldo: dto.saldo,
            gastos: dto.gastos?.map { GastosDia(from: $0) } ?? []
        )
        self.backendId = dto.id
        self.syncStatus = .synced
    }

    func toDTO() -> DiaSoftexResponse {
        DiaSoftexResponse(
            id: backendId,
            clientId: clientId,
            data: diaCivil.meiaNoiteUTC,
            dataLocal: diaCivil.texto,
            saldo: saldo,
            gastos: gastos.map { $0.toDTO() }
        )
    }

    /// Migração dos dias gravados antes do V3 (`docs/fuso-horario.md` §5):
    /// preenche `dataLocal` de cada dia que ainda não tem, a partir da coluna
    /// antiga, sem mudar o dia que a pessoa vê (`DiaCivil.migrado`). Não mexe
    /// em `syncStatus` nem em mais nada: dia enviado não volta a pendente.
    /// Idempotente — roda a cada abertura do banco e só acha trabalho uma vez.
    /// Devolve quantos dias preencheu.
    @discardableResult
    static func preencherDataLocal(em contexto: ModelContext, fusoDoAparelho: TimeZone) throws -> Int {
        let semData = try contexto.fetch(FetchDescriptor<DiaSoftex>(
            predicate: #Predicate { $0.dataLocal == "" }
        ))
        guard !semData.isEmpty else { return 0 }
        for dia in semData {
            // Só a coluna nova: a antiga fica como estava (registro do que
            // havia antes da migração).
            dia.dataLocal = DiaCivil.migrado(instante: dia.data, fusoDoAparelho: fusoDoAparelho).texto
        }
        try contexto.save()
        return semData.count
    }

    static let examples = [
        DiaSoftex(id: UUID(), dia: DiaCivil(ano: 2026, mes: 3, dia: 10)!, saldo: 64, gastos: GastosDia.examples),
        DiaSoftex(id: UUID(), dia: DiaCivil(ano: 2026, mes: 3, dia: 11)!, saldo: 52),
        DiaSoftex(id: UUID(), dia: DiaCivil(ano: 2026, mes: 3, dia: 12)!, saldo: 42),
        DiaSoftex(id: UUID(), dia: DiaCivil(ano: 2026, mes: 3, dia: 13)!, saldo: 126),
        DiaSoftex(id: UUID(), dia: DiaCivil(ano: 2026, mes: 3, dia: 14)!, saldo: 126)
    ]
}
