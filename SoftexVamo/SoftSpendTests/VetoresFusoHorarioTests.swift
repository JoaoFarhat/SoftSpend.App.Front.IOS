import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Os vetores da §6 do `docs/fuso-horario.md` do Android, lidos de
/// `Fixtures/FusoHorario/vetores-fuso-horario.json` (cópia fiel da tabela de
/// lá). É o que prova a paridade: os dois apps põem cada caso no mesmo dia.
/// Os mesmos casos também estão escritos à mão no `DiaDoCalendarioTests`
/// e, com o banco de verdade, no `MigracaoV3Tests`.
///
/// Todo fuso vem do arquivo: nada aqui depende do fuso do CI.
@MainActor
struct VetoresFusoHorarioTests {

    // MARK: Formato do arquivo

    struct Vetores: Decodable {
        struct InstanteParaDia: Decodable {
            let caso: String
            let instante: String
            let fuso: String
            let dia: String
        }
        struct ViagemQueCruzaFuso: Decodable {
            let criadaEm: String
            let dias: [String]
            let gasto: String
            let fusoDoGasto: String
            let diaDoGasto: String
        }
        struct DiaNoFio: Decodable {
            let fusosDoCelular: [String]
            let dia: String
            let dataLocal: String
            let data: String
        }
        struct InstantesParaDia: Decodable {
            let instantes: [String]
            let dia: String
        }
        struct Migracao: Decodable {
            let fusosDoCelular: [String]
            let instantes: [String]
            let dia: String
        }

        let versao: Int
        let instanteParaDia: [InstanteParaDia]
        let viagemQueCruzaFuso: ViagemQueCruzaFuso
        let diaNoFio: DiaNoFio
        let respostaSemDataLocal: InstantesParaDia
        let migracao: Migracao
    }

    private final class Marcador {}

    static func carregar() throws -> Vetores {
        let nome = "vetores-fuso-horario"
        let url = Bundle(for: Marcador.self).url(forResource: nome, withExtension: "json")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/FusoHorario/\(nome).json")
        return try JSONDecoder().decode(Vetores.self, from: Data(contentsOf: url))
    }

    let vetores: Vetores

    init() throws {
        vetores = try Self.carregar()
    }

    // MARK: Apoio

    func instante(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso), "instante inválido no arquivo: \(iso)")
    }

    func fuso(_ id: String) throws -> TimeZone {
        try #require(TimeZone(identifier: id), "fuso inválido no arquivo: \(id)")
    }

    func calendario(_ id: String) throws -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try fuso(id)
        return cal
    }

    func dia(_ texto: String) throws -> DiaCivil {
        try #require(DiaCivil(texto: texto), "dia inválido no arquivo: \(texto)")
    }

    // MARK: Os casos

    /// O arquivo carregou e tem todos os casos da §6 (um arquivo vazio ou
    /// cortado não pode passar como "tudo certo").
    @Test func arquivoTemOsCasosDaTabela() {
        #expect(vetores.versao == 1)
        #expect(vetores.instanteParaDia.count == 6)
        #expect(vetores.viagemQueCruzaFuso.dias.count == 3)
        #expect(!vetores.diaNoFio.fusosDoCelular.isEmpty)
        #expect(vetores.respostaSemDataLocal.instantes.count == 3)
        #expect(vetores.migracao.instantes.count == 3)
        #expect(!vetores.migracao.fusosDoCelular.isEmpty)
    }

    /// Gasto às 23h30 em São Paulo, Lisboa e Tóquio, e o mesmo instante em
    /// fusos diferentes: a data em que o instante cai no fuso de quem lança.
    @Test func instanteCaiNoDiaDoFusoDeQuemLanca() throws {
        for v in vetores.instanteParaDia {
            let caiu = DiaCivil(instante: try instante(v.instante), fuso: try fuso(v.fuso))
            #expect(caiu.texto == v.dia, "\(v.caso)")
        }
    }

    /// Viagem criada num fuso; o celular vai para outro. O gasto cai no dia
    /// do fuso de agora, e os dias da viagem não se mexem em fuso nenhum.
    @Test func viagemQueCruzaFuso() async throws {
        let v = vetores.viagemQueCruzaFuso
        let container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        let vm = CiclosViewModel(estaConectado: { false })
        vm.pedirEnvio = {}
        vm.modelContext = ModelContext(container)

        // Como a tela de criar viagem faz: as datas escolhidas no `DatePicker`
        // (meia-noite do fuso onde a viagem foi criada) viram datas de
        // calendário com esse fuso.
        let criadaEm = try fuso(v.criadaEm)
        let primeiro = try dia(v.dias[0])
        let ultimo = try dia(v.dias[v.dias.count - 1])
        try await vm.createNewCiclo(
            inicio: DiaCivil(instante: primeiro.inicio(no: criadaEm), fuso: criadaEm),
            fim: DiaCivil(instante: ultimo.inicio(no: criadaEm), fuso: criadaEm),
            totalValue: 300, titulo: "Viagem")
        let ciclo = try #require(vm.allCiclos.first)
        #expect((ciclo.dias ?? []).map(\.diaCivil.texto).sorted() == v.dias)

        let gasto = try instante(v.gasto)
        let destino = try #require(RegistroApplePay.viagemEDia(
            para: gasto, userId: ciclo.userId, ciclos: [ciclo], calendario: try calendario(v.fusoDoGasto)))
        #expect(destino.dia.diaCivil.texto == v.diaDoGasto)

        for id in Set([v.criadaEm, v.fusoDoGasto] + vetores.diaNoFio.fusosDoCelular) {
            let cal = try calendario(id)
            #expect(ResumoViagem(ciclo: ciclo, hoje: gasto, calendario: cal).dias.map(\.data.texto) == v.dias,
                    "\(id)")
        }
    }

    /// O pedido leva `data_local` = a data e `data` = `…T00:00:00Z` da mesma
    /// data, com o celular em qualquer fuso (o dia escolhido na tela é o mesmo).
    @Test func diaNoFio() throws {
        let v = vetores.diaNoFio
        let esperado = try instante(v.data)
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601 // o mesmo do NetworkManager

        for id in v.fusosDoCelular {
            let celular = try fuso(id)
            let escolhido = DiaCivil(instante: try dia(v.dia).inicio(no: celular), fuso: celular)
            let pedido = DiaLoteRequest(clientId: "c1", dia: escolhido)
            #expect(pedido.dataLocal == v.dataLocal, "\(id)")
            #expect(pedido.data == esperado, "\(id)")

            let json = try #require(String(data: try codificador.encode(pedido), encoding: .utf8))
            #expect(json.contains("\"data_local\":\"\(v.dataLocal)\""), "\(id)")
            #expect(json.contains("\"data\":\"\(v.data)\""), "\(id)")
        }
    }

    /// Resposta do servidor antigo, sem `data_local`: a meia-noite de qualquer
    /// fuso cai no dia certo. Lida do JSON, como chega da rede.
    @Test func respostaSemDataLocal() throws {
        let v = vetores.respostaSemDataLocal
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .iso8601
        for iso in v.instantes {
            let json = #"{"id":1,"client_id":"c1","data":"\#(iso)","saldo":100}"#
            let dto = try decodificador.decode(DiaSoftexResponse.self, from: Data(json.utf8))
            #expect(dto.dataLocal == nil)
            #expect(DiaSoftex(from: dto).diaCivil.texto == v.dia, "\(iso)")
        }
    }

    /// Os instantes que o banco antigo guardava viram o mesmo dia com o
    /// celular em qualquer fuso (a regra da migração; o banco de verdade está
    /// no `MigracaoV3Tests`, com os mesmos instantes).
    @Test func migracaoPreservaODia() throws {
        let v = vetores.migracao
        for id in v.fusosDoCelular {
            for iso in v.instantes {
                let migrado = DiaCivil.migrado(instante: try instante(iso), fusoDoAparelho: try fuso(id))
                #expect(migrado.texto == v.dia, "\(iso) com o celular em \(id)")
            }
        }
    }
}
