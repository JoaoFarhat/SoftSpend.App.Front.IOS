//
//  CicloSoftexModel.swift
//  SoftexVamo
//
//  Created by Gabriel fontes on 25/03/26.
//

import Foundation
import SwiftData

@Model
nonisolated final class CicloSoftex {
    @Attribute(.unique) var id: UUID

    var clientId: String
    var backendId: Int?
    var userId: String
    var valor_total: Decimal
    var gasto_total: Decimal
    var periodo: String
    var diaria: Decimal
    var titulo: String

    /// Moeda da viagem (código ISO 4217). Campo do `SoftSpendSchemaV2`; as
    /// viagens gravadas no V1 viram `"BRL"` na migração leve.
    var moeda: String = "BRL"

    /// Pessoas da viagem além do dono, o JSON de `ciclos.participantes` do
    /// servidor guardado como texto (`[{"id": "ana", "nome": "Ana"}]`). Campo
    /// do `SoftSpendSchemaV4`; `nil` nas viagens antigas e nas sem grupo.
    /// Guardado como veio (`JSONLivre`), mesmo numa forma que esta versão não
    /// entende: o envio o devolve igual. Leia pelo `participantes`.
    var participantesJSON: String? = nil

    /// Papel de quem está logado nesta viagem: `"dono"` ou `"convidado"`
    /// (viagem compartilhada). Campo do `SoftSpendSchemaV6`; as viagens
    /// antigas são todas `"dono"`. Leia pelo `papelNaViagem`.
    var papel: String = "dono"

    /// Contas da viagem compartilhada (`membros` do servidor, dono primeiro),
    /// o JSON guardado como veio. Só leitura: o app nunca o envia. Campo do
    /// `SoftSpendSchemaV6`; `nil` nas viagens antigas ou ainda não lidas com
    /// a lista. **Não é** o `participantesJSON` (o grupo "Dividir com amigos"
    /// do aparelho): um nunca mexe no outro. Leia pelo `membros`.
    var membrosJSON: String? = nil

    @Relationship(deleteRule: .cascade, inverse: \DiaSoftex.ciclo) var dias: [DiaSoftex]?

    var syncStatusRaw: String = SyncStatus.pending.rawValue
    var syncError: String?
    var tentativas: Int = 0
    var proximaTentativaEm: Date?

    @Transient
    var syncStatus: SyncStatus {
            get { SyncStatus(rawValue: syncStatusRaw) ?? .pending }
            set { syncStatusRaw = newValue.rawValue }
        }

    /// Os participantes lidos do `participantesJSON`. `nil` sem grupo ou numa
    /// forma que esta versão não entende (o texto guardado fica intacto).
    @Transient
    var participantes: [Participante]? {
        JSONLivre.ler([Participante].self, de: participantesJSON)
    }

    /// Grava a lista de participantes (`nil` tira o grupo).
    func definirParticipantes(_ participantes: [Participante]?) {
        participantesJSON = JSONLivre.texto(de: participantes)
    }

    /// O `participantes` do pedido ao servidor. `nil` não manda a chave: o
    /// servidor mantém a lista que tem (o app nunca apaga o grupo sem querer).
    @Transient
    var participantesParaEnvio: JSONLivre? {
        JSONLivre(textoJSON: participantesJSON)
    }

    /// Só na viagem montada de uma resposta do servidor (nunca gravado): a
    /// resposta veio **sem** a chave `participantes` (servidor que não conhece
    /// o campo). Quem copia a resposta para a viagem do aparelho mantém o
    /// grupo que ela tem, em vez de apagá-lo (`CampoDaResposta`).
    @Transient
    var participantesAusentesNaResposta: Bool = false

    /// O papel lido do `papel` (texto desconhecido vira `dono`).
    @Transient
    var papelNaViagem: PapelNaViagem {
        PapelNaViagem(texto: papel)
    }

    /// Quem está logado entrou nesta viagem por convite: o app não edita nem
    /// apaga a viagem e não cria nem apaga dia (a tela esconde e o sync
    /// também confere).
    @Transient
    var ehConvidado: Bool {
        papelNaViagem == .convidado
    }

    /// Os membros lidos do `membrosJSON`. `nil` sem a lista ou numa forma que
    /// esta versão não entende.
    @Transient
    var membros: [MembroDaViagem]? {
        JSONLivre.ler([MembroDaViagem].self, de: membrosJSON)
    }

    /// Só na viagem montada de uma resposta do servidor (nunca gravado): a
    /// resposta veio sem `papel` (servidor antigo). Quem copia para a viagem
    /// do aparelho mantém o papel que ela tem.
    @Transient
    var papelAusenteNaResposta: Bool = false

    /// Só na viagem montada de uma resposta do servidor (nunca gravado): a
    /// resposta veio sem `membros` ou com `null` — "não carregado aqui", não
    /// "sem membros". Quem copia mantém a lista que o aparelho tem.
    @Transient
    var membrosAusentesNaResposta: Bool = false

    /// Só na viagem montada de uma resposta do servidor (nunca gravado): o
    /// `criado_em` que veio, `nil` quando a chave faltou, veio nula ou
    /// ilegível.
    @Transient
    var criadoEmDoServidor: Date? = nil

    var criadoEm: Date = Date.now
    var atualizadoEm: Date = Date.now
    var deletadoEm: Date?
    
    init(
        id: UUID = UUID(),
        clientId: String = UUID().uuidString,
        userId: String = "",
        valor_total: Decimal,
        gasto_total: Decimal,
        periodo: String,
        diaria: Decimal,
        titulo: String,
        dias: [DiaSoftex]? = nil
    ) {
        self.id = id
        self.clientId = clientId
        self.userId = userId
        self.valor_total = valor_total
        self.gasto_total = gasto_total
        self.periodo = periodo
        self.diaria = diaria
        self.titulo = titulo
        self.dias = dias

        self.tentativas = 0
        self.syncStatusRaw = SyncStatus.pending.rawValue
    }
    
    convenience init(from dto: CicloResponse) {
        self.init(
            clientId: dto.clientId ?? UUID().uuidString,
            valor_total: dto.valor_total,
            gasto_total: dto.gasto_total,
            periodo: dto.periodo,
            diaria: dto.diaria,
            titulo: dto.titulo,
            dias: dto.dias?.map { DiaSoftex(from: $0) }
        )
        self.backendId = dto.id
        self.moeda = dto.moeda ?? "BRL"
        self.participantesJSON = dto.participantes.conteudo?.textoJSON
        self.participantesAusentesNaResposta = dto.participantes.ausente
        // Sem `papel` (servidor antigo): a viagem é do dono, como sempre foi.
        self.papel = PapelNaViagem(texto: dto.papel).rawValue
        self.papelAusenteNaResposta = dto.papel == nil
        // `membros` nulo ou ausente é "não carregado aqui".
        self.membrosJSON = dto.membros.conteudo?.textoJSON
        self.membrosAusentesNaResposta = dto.membros.conteudo == nil
        // Só troca a hora quando o servidor a mandou (senão fica a da leitura).
        self.criadoEmDoServidor = dto.criado_em
        if let criado = dto.criado_em { self.criadoEm = criado }
        self.syncStatus = .synced
    }

    func toDTO() -> CicloResponse {
        CicloResponse(
            id: backendId,
            clientId: clientId,
            valor_total: valor_total,
            gasto_total: gasto_total,
            periodo: periodo,
            diaria: diaria,
            titulo: titulo,
            dias: dias?.map { $0.toDTO() },
            moeda: moeda,
            participantes: CampoDaResposta(participantesParaEnvio),
            papel: papel,
            membros: CampoDaResposta(JSONLivre(textoJSON: membrosJSON))
        )
    }
    
    static let examples = [
        CicloSoftex(valor_total: 2145, gasto_total: 214, periodo: "10/03 - 17/03", diaria: 180, titulo: "Fortaleza", dias: DiaSoftex.examples),
        CicloSoftex(valor_total: 2446, gasto_total: 214, periodo: "18/03 - 25/03", diaria: 167, titulo: "Cuiába", dias: DiaSoftex.examples),
        CicloSoftex(valor_total: 2162, gasto_total: 214, periodo: "26/03 - 01/04", diaria: 172, titulo: "Belém", dias: DiaSoftex.examples),
    ]
    
    static let example = CicloSoftex(valor_total: 2145, gasto_total: 214, periodo: "10/03 - 17/03", diaria: 180, titulo: "Fortaleza", dias: DiaSoftex.examples)
    static let vazio = CicloSoftex(valor_total: 0, gasto_total: 0, periodo: "", diaria: 0, titulo: "", dias: [])
}

// `nonisolated` (não `@MainActor`): usado pelo `CiclosViewModel` e pelo `SyncActor`.
nonisolated extension CicloSoftex {
    /// Registro com edição ou exclusão ainda não enviada ao servidor: o refresh não pode
    /// sobrescrever os campos nem marcar `.synced` (o `SyncActor` sobe a versão local depois).
    static func temAlteracaoLocal(_ status: SyncStatus, deletadoEm: Date?) -> Bool {
        status != .synced || deletadoEm != nil
    }

    /// Quantos dias e gastos da viagem (inclusive os apagados cujo `DELETE` ainda
    /// não subiu — eles ainda entrariam no relatório montado pelo servidor) têm
    /// alteração local que o servidor ainda não conhece. A edição da própria
    /// viagem não conta.
    var alteracoesNaoEnviadas: Int {
        (dias ?? []).reduce(0) { total, dia in
            total
                + (Self.temAlteracaoLocal(dia.syncStatus, deletadoEm: dia.deletadoEm) ? 1 : 0)
                + dia.gastos.filter {
                    Self.temAlteracaoLocal($0.syncStatus, deletadoEm: $0.deletadoEm)
                }.count
        }
    }

    /// Algum dia ou gasto da viagem com alteração local que o servidor ainda
    /// não conhece.
    var temAlteracaoNaViagem: Bool {
        alteracoesNaoEnviadas > 0
    }

    /// Copia o `gasto_total` que veio do servidor só quando nenhum dia ou gasto da
    /// viagem tem alteração local pendente. Senão o servidor ainda não conta essa
    /// mudança (gasto feito sem internet, `DELETE` que não subiu) e o total local,
    /// que já conta, fica.
    func receberGastoTotalDoServidor(_ total: Decimal) {
        guard !temAlteracaoNaViagem else { return }
        gasto_total = total
    }

    /// Copia o grupo de uma viagem montada da resposta do servidor: resposta
    /// sem a chave `participantes` mantém o grupo do aparelho; `null` tira e
    /// valor troca. Quem chama já conferiu que não há alteração local.
    func receberParticipantesDoServidor(de resposta: CicloSoftex) {
        guard !resposta.participantesAusentesNaResposta else { return }
        participantesJSON = resposta.participantesJSON
    }

    /// Copia o papel e os membros de uma viagem montada da resposta do
    /// servidor. São do servidor (o app nunca os envia), então entram mesmo
    /// com alteração local. Resposta sem `papel` mantém o papel do aparelho;
    /// sem `membros` (ou `null`, "não carregado") mantém a lista. Nunca mexe
    /// no grupo "Dividir com amigos" (`participantesJSON`).
    func receberCompartilhamentoDoServidor(de resposta: CicloSoftex) {
        if !resposta.papelAusenteNaResposta, papel != resposta.papel {
            papel = resposta.papel
        }
        if !resposta.membrosAusentesNaResposta, membrosJSON != resposta.membrosJSON {
            membrosJSON = resposta.membrosJSON
        }
    }

    /// Copia a hora de criação de uma viagem montada da resposta: fica a mais
    /// antiga (`HoraDoServidor.menor`). Vale mesmo com alteração local (a hora
    /// não é editável nem vai no `PUT`) e não mexe em `syncStatus`.
    func receberCriadoEmDoServidor(de resposta: CicloSoftex) {
        let hora = HoraDoServidor.menor(criadoEm, resposta.criadoEmDoServidor)
        if hora != criadoEm { criadoEm = hora }
    }

    /// Tira uma conta da lista de membros guardada, depois que o servidor
    /// aceitou o `DELETE /ciclos/{id}/participantes/{user_id}` ("Remover").
    /// Mexe só no item daquele `id`: o resto do JSON fica como veio. Não
    /// muda o `syncStatus` (membros são só do servidor e nunca sobem); a
    /// próxima leitura da viagem traz a lista do servidor por cima.
    func tirarMembro(id: String) {
        guard case .lista(let itens)? = JSONLivre(textoJSON: membrosJSON) else { return }
        let ficam = itens.filter { item in
            guard case .objeto(let campos) = item, case .texto(let idDoItem)? = campos["id"] else { return true }
            return idDoItem != id
        }
        guard ficam.count != itens.count else { return }
        membrosJSON = JSONLivre.lista(ficam).textoJSON
    }
}
