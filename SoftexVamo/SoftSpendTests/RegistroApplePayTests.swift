import Testing
import Foundation
import SwiftData
@testable import SoftSpend

/// Regra do registro de gasto pelo atalho do Apple Pay (§1.4 e §1.9 de
/// docs/cartao-sem-open-finance.md): banco em memória, `agora`, `calendario`
/// e fila injetados.
@MainActor
struct RegistroApplePayTests {
    let container: ModelContainer
    let ctx: ModelContext
    let fila: ComprasAguardandoViagem
    let cartoes: CartoesApplePay
    let cal: Calendar
    let agora: Date
    let hoje: Date
    let userId = "u1"

    init() throws {
        container = try ModelContainer(
            for: CicloSoftex.self, DiaSoftex.self, GastosDia.self,
            configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)
        )
        ctx = ModelContext(container)
        let arquivo = FileManager.default.temporaryDirectory
            .appendingPathComponent("fila-\(UUID().uuidString).json")
        fila = ComprasAguardandoViagem(arquivo: arquivo)
        cartoes = CartoesApplePay(arquivo: FileManager.default.temporaryDirectory
            .appendingPathComponent("cartoes-\(UUID().uuidString).json"))
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Cuiaba")!
        cal = c
        agora = cal.date(from: DateComponents(year: 2026, month: 11, day: 13, hour: 15))!
        hoje = cal.startOfDay(for: agora)
    }

    // MARK: Apoio

    /// Viagem do usuário com dias nas datas dadas (o intervalo sai dos dias).
    @discardableResult
    func viagem(userId: String? = nil, titulo: String = "Cuiabá, MT",
                dias datas: [Date], periodo: String = "13/11 - 15/11") -> CicloSoftex {
        let ciclo = CicloSoftex(userId: userId ?? self.userId, valor_total: 700,
                                gasto_total: 0, periodo: periodo, diaria: 100,
                                titulo: titulo, dias: [])
        ciclo.criadoEm = agora  // O ano do `periodo` é escolhido a partir da criação.
        ctx.insert(ciclo)
        for d in datas {
            let dia = DiaSoftex(data: d, fuso: cal.timeZone, saldo: 100)
            dia.ciclo = ciclo
            ctx.insert(dia)
        }
        try? ctx.save()
        return ciclo
    }

    @discardableResult
    func diaNaViagem(_ ciclo: CicloSoftex, data: Date, backendId: Int? = nil) -> DiaSoftex {
        let dia = DiaSoftex(data: data, fuso: cal.timeZone, saldo: 100)
        dia.backendId = backendId
        dia.syncStatus = backendId == nil ? .pending : .synced
        dia.ciclo = ciclo
        ctx.insert(dia)
        try? ctx.save()
        return dia
    }

    func diaDeHoje(_ ciclo: CicloSoftex) -> DiaSoftex? {
        (ciclo.dias ?? []).first { $0.diaCivil == DiaCivil(instante: hoje, fuso: cal.timeZone) }
    }

    @discardableResult
    func gasto(valor: Decimal, titulo: String, em dia: DiaSoftex,
               criadoEm: Date, lancadoPor: String? = nil) -> GastosDia {
        let g = GastosDia(valor: valor, titulo: titulo, categoria: .OUTROS, dia: dia)
        g.criadoEm = criadoEm
        g.lancadoPor = lancadoPor
        ctx.insert(g)
        try? ctx.save()
        return g
    }

    func registrar(_ valor: String = "12,34", _ estabelecimento: String = "Padaria",
                   cartao: String? = nil, userId: String? = "u1",
                   avisar: @escaping @MainActor (CicloSoftex, Date) -> Void = { _, _ in }) throws -> ResultadoRegistro {
        try RegistroApplePay.registrar(valor: valor, estabelecimento: estabelecimento,
                                       cartao: cartao, userId: userId, em: ctx,
                                       fila: fila, cartoes: cartoes,
                                       agora: agora, calendario: cal,
                                       avisar: avisar)
    }

    func gastosNoBanco() throws -> [GastosDia] {
        try ctx.fetch(FetchDescriptor<GastosDia>())
    }

    func dia(_ n: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: n))!
    }

    func compraParaFila(valor: Decimal = 30,
                        recebidaEm: Date? = nil) -> CompraAguardandoViagem {
        CompraAguardandoViagem(id: UUID(), userId: userId, valor: valor,
                               estabelecimento: "Padaria", cartao: nil,
                               categoria: .OUTROS, recebidaEm: recebidaEm ?? agora)
    }

    // MARK: Gravação

    @Test func gravaNoDiaDeHojeESomaNoTotal() throws {
        let ciclo = viagem(dias: [hoje, dia(14)])
        let diaHoje = try #require(diaDeHoje(ciclo))

        let r = try registrar("R$ 12,34", "PADARIA PÃO QUENTE")

        #expect(r == .gravado(titulo: "Padaria Pão Quente", valor: Decimal(string: "12.34")!,
                              viagem: "Cuiabá, MT", dia: diaHoje.diaCivil))
        let gastos = try gastosNoBanco()
        try #require(gastos.count == 1)
        let g = gastos[0]
        #expect(g.dia === diaHoje)
        #expect(g.titulo == "Padaria Pão Quente")
        #expect(g.valor == Decimal(string: "12.34"))
        #expect(g.syncStatus == .pending)
        #expect(ciclo.gasto_total == Decimal(string: "12.34"))
    }

    @Test func gravadoChamaAvisarUmaVezComAViagemCerta() throws {
        let ciclo = viagem(dias: [hoje])
        var viagensAvisadas: [CicloSoftex] = []
        var datasAvisadas: [Date] = []

        let r = try registrar("90,00", "Restaurante", avisar: { cicloAvisado, dataAvisada in
            viagensAvisadas.append(cicloAvisado)
            datasAvisadas.append(dataAvisada)
        })

        guard case .gravado = r else {
            Issue.record("esperava .gravado, veio \(r)")
            return
        }
        #expect(viagensAvisadas.count == 1)
        #expect(viagensAvisadas.first === ciclo)
        #expect(datasAvisadas == [agora])
    }

    @Test func guardadoSemViagemNaoChamaAvisar() throws {
        var chamadas = 0

        let r = try registrar(avisar: { _, _ in chamadas += 1 })

        #expect(r == .guardadoSemViagem(titulo: "Padaria", valor: Decimal(string: "12.34")!))
        #expect(chamadas == 0)
    }

    @Test func duplicadoNaoChamaAvisar() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaHoje,
              criadoEm: agora)
        var chamadas = 0

        let r = try registrar(avisar: { _, _ in chamadas += 1 })

        #expect(r == .duplicado)
        #expect(chamadas == 0)
    }

    @Test func cartaoDesligadoNaoChamaAvisar() throws {
        _ = viagem(dias: [hoje])
        _ = try registrar(cartao: "Nubank")  // só cadastra o cartão; o aviso do helper é vazio
        cartoes.definirLigado(nome: "Nubank", userId: userId, ligado: false)
        var chamadas = 0

        let r = try registrar("20,00", "Farmácia", cartao: "Nubank",
                              avisar: { _, _ in chamadas += 1 })

        #expect(r == .ignoradoCartaoDesligado(cartao: "Nubank"))
        #expect(chamadas == 0)
    }

    @Test func valorInvalidoNaoChamaAvisar() throws {
        _ = viagem(dias: [hoje])
        var chamadas = 0

        let r = try registrar("abc", avisar: { _, _ in chamadas += 1 })

        #expect(r == .recusado(.valorInvalido))
        #expect(chamadas == 0)
    }

    @Test func naoDuplicaARelacaoDiaGastos() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))

        _ = try registrar()
        try #require(diaHoje.gastos.count == 1)

        _ = try registrar("50,00", "Outro lugar")
        // Pegadinha 3 do AGENTS.md: sem append manual na relação inversa.
        #expect(diaHoje.gastos.count == 2)
        #expect(try gastosNoBanco().count == 2)
    }

    @Test func categoriaSugerida() throws {
        _ = viagem(dias: [hoje])
        _ = try registrar("30,00", "Uber")
        _ = try registrar("40,00", "Cinemark")
        _ = try registrar("10,00", "Estabelecimento Sem Nome Conhecido")

        let gastos = try gastosNoBanco()
        #expect(gastos.first { $0.titulo == "Uber" }?.categoria == .TRANSPORTE)
        #expect(gastos.first { $0.titulo == "Cinemark" }?.categoria == .LAZER)
        #expect(gastos.first { $0.categoria == .OUTROS } != nil)
    }

    @Test func estabelecimentoVazioViraCompraNoCartao() throws {
        _ = viagem(dias: [hoje])
        _ = try registrar("10,00", "   ")
        let gastos = try gastosNoBanco()
        #expect(gastos.first?.titulo == "Compra no cartão")
    }

    @Test func tituloCortadoEm60Caracteres() throws {
        _ = viagem(dias: [hoje])
        _ = try registrar("10,00", String(repeating: "A", count: 80))
        let gastos = try gastosNoBanco()
        #expect(gastos.first?.titulo.count == 60)
    }

    // MARK: Qual viagem conta

    @Test func viagemEncerradaNaoConta() throws {
        _ = viagem(dias: [dia(1), dia(5)])
        let r = try registrar()
        #expect(r == .guardadoSemViagem(titulo: "Padaria", valor: Decimal(string: "12.34")!))
        #expect(fila.ler(userId: userId).count == 1)
        #expect(try gastosNoBanco().isEmpty)
    }

    @Test func viagemFuturaNaoConta() throws {
        _ = viagem(dias: [dia(20), dia(25)])
        #expect(try registrar() == .guardadoSemViagem(titulo: "Padaria", valor: Decimal(string: "12.34")!))
        #expect(fila.ler(userId: userId).count == 1)
    }

    @Test func viagemApagadaNaoConta() throws {
        let ciclo = viagem(dias: [hoje])
        ciclo.deletadoEm = agora
        try ctx.save()
        #expect(try registrar() == .guardadoSemViagem(titulo: "Padaria", valor: Decimal(string: "12.34")!))
        #expect(try gastosNoBanco().isEmpty)
    }

    @Test func viagemDeOutroUsuarioNaoConta() throws {
        _ = viagem(userId: "u2", dias: [hoje])
        #expect(try registrar() == .guardadoSemViagem(titulo: "Padaria", valor: Decimal(string: "12.34")!))
        #expect(fila.ler(userId: userId).count == 1)
        #expect(try gastosNoBanco().isEmpty)
    }

    @Test func sobreposicaoUsaAQueComecouPrimeiro() throws {
        let antiga = viagem(titulo: "Antiga", dias: [dia(10), hoje])
        let recente = viagem(titulo: "Recente", dias: [dia(12), hoje])

        let r = try registrar()
        guard case .gravado(_, _, let viagem, _) = r else {
            Issue.record("esperava .gravado, veio \(r)")
            return
        }
        #expect(viagem == "Antiga")
        let diaHoje = try #require(diaDeHoje(antiga))
        #expect(diaHoje.gastos.count == 1)
        #expect(antiga.gasto_total == Decimal(string: "12.34"))
        #expect(recente.gasto_total == 0)
    }

    @Test func semViagemVaiParaFila() throws {
        let r = try RegistroApplePay.registrar(valor: "12,34", estabelecimento: "Padaria",
                                               cartao: "Nubank", userId: userId,
                                               em: ctx, fila: fila, cartoes: cartoes,
                                               agora: agora, calendario: cal)
        #expect(r == .guardadoSemViagem(titulo: "Padaria", valor: Decimal(string: "12.34")!))
        let itens = fila.ler(userId: userId)
        try #require(itens.count == 1)
        let item = itens[0]
        #expect(item.userId == userId)
        #expect(item.valor == Decimal(string: "12.34"))
        #expect(item.estabelecimento == "Padaria")
        #expect(item.cartao == "Nubank")
        #expect(item.categoria == .ALIMENTACAO)  // "padaria" está nas palavras de alimentação do InterpretadorComprovante
        #expect(item.recebidaEm == agora)
        #expect(try gastosNoBanco().isEmpty)
    }

    @Test func viagemSemDiaLocalDeHojeVaiParaFila() throws {
        // Intervalo pelo `periodo` (sem nenhum dia local — instalação nova que
        // ainda não baixou os dias): contém hoje, mas não há DiaSoftex de hoje.
        _ = viagem(dias: [], periodo: "10/11 - 15/11")
        #expect(try registrar() == .guardadoSemViagem(titulo: "Padaria", valor: Decimal(string: "12.34")!))
        #expect(fila.ler(userId: userId).count == 1)
    }

    /// Falha ao gravar a fila (arquivo em pasta que não existe): o erro sobe e
    /// a ação responde "Não consegui gravar a compra. Lance no app." — não
    /// "guardado" com a compra perdida.
    @Test func falhaNaGravacaoDaFilaPropagaErro() throws {
        let quebrada = ComprasAguardandoViagem(
            arquivo: FileManager.default.temporaryDirectory
                .appendingPathComponent("pasta-\(UUID().uuidString)")
                .appendingPathComponent("fila.json"))
        #expect(throws: (any Error).self) {
            try RegistroApplePay.registrar(valor: "12,34", estabelecimento: "Padaria",
                                           userId: userId, em: ctx, fila: quebrada,
                                           cartoes: cartoes, agora: agora, calendario: cal)
        }
        #expect(try gastosNoBanco().isEmpty)
    }

    /// Fila que existe mas não lê (uma pasta no caminho do arquivo): `lancar`
    /// recusa com `.filaIlegivel` antes de gravar. Sem a recusa, o `contem`
    /// viraria `false`, o toque sairia calado e a releitura da folha tiraria a
    /// compra da tela como se ela tivesse sido lançada.
    @Test func lancarComFilaIlegivelNaoGravaGasto() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        let item = CompraAguardandoViagem(
            id: UUID(), userId: userId, valor: 30, estabelecimento: "Padaria",
            cartao: nil, categoria: .OUTROS, recebidaEm: agora)
        try fila.adicionar(item)
        let dadosDaFila = try Data(contentsOf: fila.arquivo)

        try FileManager.default.removeItem(at: fila.arquivo)
        try FileManager.default.createDirectory(at: fila.arquivo, withIntermediateDirectories: false)

        #expect(throws: ErroRegistro.filaIlegivel) {
            try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: fila)
        }
        #expect(try gastosNoBanco().isEmpty)
        #expect(diaHoje.gastos.isEmpty)
        #expect(ciclo.gasto_total == 0)

        // A fila não foi mexida: voltando o arquivo, a compra continua lá.
        try FileManager.default.removeItem(at: fila.arquivo)
        try dadosDaFila.write(to: fila.arquivo)
        #expect(fila.ler(userId: userId) == [item])
    }

    /// A leitura da conferência funciona, mas a remoção não consegue regravar
    /// o JSON (pasta sem permissão de escrita): como a compra continuaria
    /// visível na folha, nenhum gasto pode nascer — o segundo toque a
    /// lançaria de novo.
    @Test func lancarComFilaQueNaoRegravaNaoGravaGasto() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        let item = compraParaFila()
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("fila-travada-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: pasta.path)
            try? FileManager.default.removeItem(at: pasta)
        }
        let filaTravada = ComprasAguardandoViagem(
            arquivo: pasta.appendingPathComponent("compras.json"))
        try filaTravada.adicionar(item)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: pasta.path)

        #expect(throws: ErroRegistro.filaIlegivel) {
            try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: filaTravada)
        }
        #expect(try gastosNoBanco().isEmpty)
        #expect(diaHoje.gastos.isEmpty)
        #expect(ciclo.gasto_total == 0)

        // A remoção não aconteceu: com a pasta gravável de novo, a compra segue na fila.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: pasta.path)
        #expect(filaTravada.ler(userId: userId) == [item])
    }

    /// O `save` falhou depois da remoção: a compra volta à fila e o erro que
    /// sobe é o do `save`. O gasto não pode ficar pendente no contexto — o
    /// próximo `save` bom o gravaria junto, duplicando o lançamento quando a
    /// pessoa tentasse de novo pela fila.
    @Test func saveQueFalhaRecolocaACompraNaFila() throws {
        struct ErroSaveFalso: Error {}
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        let item = compraParaFila()
        try fila.adicionar(item)

        #expect(throws: ErroSaveFalso.self) {
            try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: fila,
                                        semEspaco: false,
                                        salvar: { _ in throw ErroSaveFalso() })
        }
        #expect(fila.ler(userId: userId) == [item])
        #expect(try gastosNoBanco().isEmpty)
        #expect(diaHoje.gastos.isEmpty)
        #expect(ciclo.gasto_total == 0)

        // A tentativa seguinte cria um gasto só: nada ficou pendente do save que falhou.
        try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: fila)
        #expect(try gastosNoBanco().count == 1)
        #expect(ciclo.gasto_total == 30)
        #expect(fila.ler(userId: userId).isEmpty)
    }

    /// Se nem a recolocação grava, o erro que a pessoa recebe continua sendo
    /// o do `save` (a falha da fila só vai para o log, sem detalhes da
    /// compra). A pasta vira um arquivo dentro da costura: a recolocação não
    /// consegue gravar em qualquer sistema, sem depender de permissão.
    @Test func falhaAoRecolocarMantemOErroDoSave() throws {
        struct ErroSaveFalso: Error {}
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        let item = compraParaFila()
        let pasta = FileManager.default.temporaryDirectory
            .appendingPathComponent("fila-recolocacao-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pasta) }
        let filaTravada = ComprasAguardandoViagem(
            arquivo: pasta.appendingPathComponent("compras.json"))
        try filaTravada.adicionar(item)

        #expect(throws: ErroSaveFalso.self) {
            try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: filaTravada,
                                        semEspaco: false,
                                        salvar: { _ in
                                            try FileManager.default.removeItem(at: pasta)
                                            try Data("não é pasta".utf8).write(to: pasta)
                                            throw ErroSaveFalso()
                                        })
        }
        #expect(filaTravada.ler(userId: userId).isEmpty)
        #expect(try gastosNoBanco().isEmpty)
        #expect(diaHoje.gastos.isEmpty)
        #expect(ciclo.gasto_total == 0)
    }

    /// Caminho normal: um gasto no dia escolhido, com a data da compra, e a
    /// fila vazia.
    @Test func lancarCaminhoNormalGravaUmGastoEEsvaziaFila() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        let recebida = agora.addingTimeInterval(-3_600)
        let item = compraParaFila(valor: 30, recebidaEm: recebida)
        try fila.adicionar(item)

        try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: fila)

        #expect(fila.ler(userId: userId).isEmpty)
        let gastos = try gastosNoBanco()
        try #require(gastos.count == 1)
        #expect(gastos[0].dia === diaHoje)
        #expect(gastos[0].valor == 30)
        #expect(gastos[0].titulo == "Padaria")
        #expect(gastos[0].criadoEm == recebida)
        #expect(ciclo.gasto_total == 30)
    }

    /// A `compras` da folha é uma cópia: o segundo toque encontra o `id` fora
    /// da fila e vira no-op, sem outro gasto nem outra soma no total.
    @Test func toqueDuploNoLancarViraNoOp() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        let item = compraParaFila()
        try fila.adicionar(item)

        try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: fila)
        try RegistroApplePay.lancar(item, em: diaHoje, contexto: ctx, fila: fila)

        #expect(try gastosNoBanco().count == 1)
        #expect(ciclo.gasto_total == 30)
        #expect(fila.ler(userId: userId).isEmpty)
    }

    // MARK: Duplicata (janela deslizante de 60 s)

    @Test func duplicataEm30sEhBarrada() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaHoje,
              criadoEm: agora.addingTimeInterval(-30))

        #expect(try registrar() == .duplicado)
        #expect(try gastosNoBanco().count == 1)
        #expect(ciclo.gasto_total == 0)
    }

    @Test func gastoIgualLancadoPorOutraContaGrava() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaHoje,
              criadoEm: agora.addingTimeInterval(-10), lancadoPor: "u2")

        let r = try registrar()

        guard case .gravado = r else {
            Issue.record("esperava .gravado, veio \(r)")
            return
        }
        #expect(try gastosNoBanco().count == 2)
    }

    @Test func gastoIgualLancadoPelaPropriaContaEhDuplicata() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaHoje,
              criadoEm: agora.addingTimeInterval(-10), lancadoPor: userId)

        #expect(try registrar() == .duplicado)
        #expect(try gastosNoBanco().count == 1)
        #expect(ciclo.gasto_total == 0)
    }

    @Test func gastoIgualSemLancadoPorEhDuplicata() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaHoje,
              criadoEm: agora.addingTimeInterval(-10), lancadoPor: nil)

        #expect(try registrar() == .duplicado)
        #expect(try gastosNoBanco().count == 1)
        #expect(ciclo.gasto_total == 0)
    }

    @Test func compraEm61sGrava() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaHoje,
              criadoEm: agora.addingTimeInterval(-61))

        #expect(try registrar() != .duplicado)
        #expect(try gastosNoBanco().count == 2)
    }

    @Test func duplicataComTituloEmOutraCaixaEAcento() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Café São Braz", em: diaHoje, criadoEm: agora)

        // Caixa diferente, sem acento e com espaço repetido: é a mesma compra.
        #expect(try registrar("12,34", "CAFE SAO  BRAZ") == .duplicado)
    }

    @Test func valorDiferenteNaoEhDuplicata() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        gasto(valor: Decimal(string: "12.35")!, titulo: "Padaria", em: diaHoje, criadoEm: agora)

        #expect(try registrar("12,34") != .duplicado)
        #expect(try gastosNoBanco().count == 2)
    }

    @Test func duplicataContraItemDaFila() throws {
        try fila.adicionar(CompraAguardandoViagem(
            id: UUID(), userId: userId, valor: Decimal(string: "12.34")!, estabelecimento: "Padaria",
            cartao: nil, categoria: .OUTROS, recebidaEm: agora.addingTimeInterval(-30)))

        #expect(try registrar() == .duplicado)
        #expect(fila.ler(userId: userId).count == 1)
        #expect(try gastosNoBanco().isEmpty)
    }

    @Test func gastoApagadoNaoContaParaDuplicata() throws {
        let ciclo = viagem(dias: [hoje])
        let diaHoje = try #require(diaDeHoje(ciclo))
        let morto = gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaHoje, criadoEm: agora)
        morto.deletadoEm = agora
        try ctx.save()

        #expect(try registrar() != .duplicado)
        #expect(try gastosNoBanco().count == 2)
    }

    @Test func duplicataDeOutroUsuarioNaoConta() throws {
        _ = viagem(dias: [hoje])
        let cicloDeOutro = viagem(userId: "u2", titulo: "Outro", dias: [hoje])
        let diaDeOutro = try #require(diaDeHoje(cicloDeOutro))
        gasto(valor: Decimal(string: "12.34")!, titulo: "Padaria", em: diaDeOutro, criadoEm: agora)

        #expect(try registrar() != .duplicado)
    }

    // MARK: Destino do "Lançar em …" da folha da fila (§1.5)

    @Test func destinoEhODiaDaCompraNaViagemQueAContem() throws {
        let ciclo = viagem(dias: [dia(10), dia(11), dia(12)])
        let quando = cal.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 15))!
        let d = try #require(RegistroApplePay.viagemEDia(para: quando, userId: userId,
                                                       ciclos: [ciclo], calendario: cal))
        #expect(d.ciclo === ciclo)
        #expect(d.dia.diaCivil == DiaCivil.de("2026-11-11"))
    }

    @Test func destinoComDiaDuplicadoUsaOQueEstaNoServidor() throws {
        let ciclo = viagem(dias: [])
        _ = diaNaViagem(ciclo, data: hoje)
        let noServidor = diaNaViagem(ciclo, data: hoje, backendId: 42)

        let d = try #require(RegistroApplePay.viagemEDia(para: hoje, userId: userId,
                                                       ciclos: [ciclo], calendario: cal))
        #expect(d.dia === noServidor)
    }

    @Test func destinoComDiaDuplicadoSemServidorUsaOQueTemMaisGastos() throws {
        let ciclo = viagem(dias: [])
        let comUmGasto = diaNaViagem(ciclo, data: hoje)
        let comDoisGastos = diaNaViagem(ciclo, data: hoje)
        gasto(valor: 10, titulo: "Um", em: comUmGasto, criadoEm: agora)
        gasto(valor: 20, titulo: "Dois", em: comDoisGastos, criadoEm: agora)
        gasto(valor: 30, titulo: "Três", em: comDoisGastos, criadoEm: agora)

        let d = try #require(RegistroApplePay.viagemEDia(para: hoje, userId: userId,
                                                       ciclos: [ciclo], calendario: cal))
        #expect(d.dia === comDoisGastos)
    }

    @Test func registroComDiaDuplicadoGravaNoDiaQueEstaNoServidor() throws {
        let ciclo = viagem(dias: [])
        let copiaLocal = diaNaViagem(ciclo, data: hoje)
        let noServidor = diaNaViagem(ciclo, data: hoje, backendId: 42)

        let r = try registrar()
        guard case .gravado = r else {
            Issue.record("esperava .gravado, veio \(r)")
            return
        }

        let gastos = try gastosNoBanco()
        try #require(gastos.count == 1)
        #expect(gastos[0].dia === noServidor)
        #expect(noServidor.gastos.count == 1)
        #expect(copiaLocal.gastos.isEmpty)
    }

    @Test func destinoNilSemViagemNaData() {
        let ciclo = viagem(dias: [dia(10), dia(11)])
        #expect(RegistroApplePay.viagemEDia(para: dia(20), userId: userId,
                                          ciclos: [ciclo], calendario: cal) == nil)
    }

    @Test func destinoNilQuandoODiaDaCompraEstaApagado() throws {
        let ciclo = viagem(dias: [dia(10), dia(11), dia(12)])
        let dia11 = try #require((ciclo.dias ?? []).first {
            $0.diaCivil == DiaCivil.de("2026-11-11")
        })
        dia11.deletadoEm = agora
        try ctx.save()
        // O intervalo ainda cobre 11/11 (dias 10 e 12 vivos), mas não há
        // DiaSoftex vivo da data para receber o gasto.
        #expect(RegistroApplePay.viagemEDia(para: dia(11), userId: userId,
                                          ciclos: [ciclo], calendario: cal) == nil)
    }

    @Test func destinoIgnoraViagemApagadaEDeOutroUsuario() throws {
        let apagada = viagem(dias: [dia(11)])
        apagada.deletadoEm = agora
        let deOutro = viagem(userId: "u2", dias: [dia(11)])
        try ctx.save()
        #expect(RegistroApplePay.viagemEDia(para: dia(11), userId: userId,
                                          ciclos: [apagada, deOutro], calendario: cal) == nil)
    }

    @Test func destinoEmSobreposicaoUsaAQueComecouPrimeiro() throws {
        let antiga = viagem(titulo: "Antiga", dias: [dia(10), dia(11), dia(12)])
        let recente = viagem(titulo: "Recente", dias: [dia(11), dia(12)])
        let d = try #require(RegistroApplePay.viagemEDia(para: dia(11), userId: userId,
                                                       ciclos: [antiga, recente], calendario: cal))
        #expect(d.ciclo === antiga)
    }

    @Test func destinoEmSobreposicaoPrefereViagemPropriaAConvidada() throws {
        let convidada = viagem(titulo: "Convidada", dias: [dia(10), dia(11), dia(12)])
        convidada.papel = PapelNaViagem.convidado.rawValue
        let propria = viagem(titulo: "Própria", dias: [dia(11), dia(12)])

        let d = try #require(RegistroApplePay.viagemEDia(para: dia(11), userId: userId,
                                                       ciclos: [convidada, propria], calendario: cal))

        #expect(d.ciclo === propria)
    }

    @Test func destinoEntreDuasConvidadasUsaAQueComecouPrimeiro() throws {
        let antiga = viagem(titulo: "Convidada antiga", dias: [dia(10), dia(11), dia(12)])
        antiga.papel = PapelNaViagem.convidado.rawValue
        let recente = viagem(titulo: "Convidada recente", dias: [dia(11), dia(12)])
        recente.papel = PapelNaViagem.convidado.rawValue

        let d = try #require(RegistroApplePay.viagemEDia(para: dia(11), userId: userId,
                                                       ciclos: [recente, antiga], calendario: cal))

        #expect(d.ciclo === antiga)
    }

    @Test func destinoUsaConvidadaQuandoSohElaCobreAData() throws {
        let convidada = viagem(titulo: "Convidada", dias: [dia(10), dia(11), dia(12)])
        convidada.papel = PapelNaViagem.convidado.rawValue
        let propriaFora = viagem(titulo: "Própria", dias: [dia(13), dia(14)])

        let d = try #require(RegistroApplePay.viagemEDia(para: dia(11), userId: userId,
                                                       ciclos: [convidada, propriaFora], calendario: cal))

        #expect(d.ciclo === convidada)
    }

    // MARK: Filtro por cartão (§1.10)

    @Test func cartaoNovoEntraNaListaLigado() throws {
        _ = viagem(dias: [hoje])

        let r = try registrar(cartao: "  Nubank  ")
        guard case .gravado = r else {
            Issue.record("esperava .gravado, veio \(r)")
            return
        }

        // O nome entra aparado e o cartão nasce ligado.
        let lista = cartoes.ler(userId: userId)
        try #require(lista.count == 1)
        #expect(lista[0].nome == "Nubank")
        #expect(lista[0].ligado)
        #expect(lista[0].vistoEm == agora)
    }

    @Test func cartaoDesligadoNaoGravaNemVaiParaFila() throws {
        _ = viagem(dias: [hoje])
        _ = try registrar(cartao: "Nubank")
        cartoes.definirLigado(nome: "Nubank", userId: userId, ligado: false)

        let r = try registrar("20,00", "Farmácia", cartao: "Nubank")
        #expect(r == .ignoradoCartaoDesligado(cartao: "Nubank"))
        #expect(try gastosNoBanco().count == 1)  // só a primeira compra ficou
        #expect(fila.ler(userId: userId).isEmpty)
    }

    @Test func cartaoDesligadoTambemIgnoraCompraQueIriaParaFila() throws {
        // Sem viagem aberta a compra iria para a fila; com o cartão desligado some.
        _ = try registrar(cartao: "Nubank")
        cartoes.definirLigado(nome: "Nubank", userId: userId, ligado: false)
        try #require(fila.ler(userId: userId).count == 1)

        #expect(try registrar("20,00", "Farmácia", cartao: "Nubank")
            == .ignoradoCartaoDesligado(cartao: "Nubank"))
        #expect(fila.ler(userId: userId).count == 1)  // nada novo entrou
        #expect(try gastosNoBanco().isEmpty)
    }

    @Test func religarVoltaAGravar() throws {
        _ = viagem(dias: [hoje])
        _ = try registrar(cartao: "Nubank")
        cartoes.definirLigado(nome: "Nubank", userId: userId, ligado: false)
        #expect(try registrar("20,00", "Farmácia", cartao: "Nubank")
            == .ignoradoCartaoDesligado(cartao: "Nubank"))

        cartoes.definirLigado(nome: "Nubank", userId: userId, ligado: true)
        let r = try registrar("20,00", "Farmácia", cartao: "Nubank")
        guard case .gravado = r else {
            Issue.record("esperava .gravado, veio \(r)")
            return
        }
        #expect(try gastosNoBanco().count == 2)
    }

    @Test func chaveDoCartaoEhPorUsuario() throws {
        _ = viagem(dias: [hoje])
        _ = viagem(userId: "u2", titulo: "Dois", dias: [hoje])
        _ = try registrar(cartao: "Nubank")
        cartoes.definirLigado(nome: "Nubank", userId: userId, ligado: false)

        // O mesmo nome de cartão de outro usuário continua ligado.
        let r = try registrar(cartao: "Nubank", userId: "u2")
        guard case .gravado(_, _, let viagem, _) = r else {
            Issue.record("esperava .gravado, veio \(r)")
            return
        }
        #expect(viagem == "Dois")
        #expect(cartoes.ler(userId: "u2").first?.ligado == true)
        #expect(cartoes.ler(userId: "u1").first?.ligado == false)
    }

    @Test func compraSemNomeDeCartaoEntraComoSemNome() throws {
        _ = viagem(dias: [hoje])
        _ = try registrar()  // automação sem a variável "Cartão"

        let lista = cartoes.ler(userId: userId)
        try #require(lista.count == 1)
        #expect(lista[0].nome == CartoesApplePay.nomePadrao)

        // Desligando o "Cartão sem nome", compras sem cartão passam a ser ignoradas.
        cartoes.definirLigado(nome: CartoesApplePay.nomePadrao, userId: userId, ligado: false)
        #expect(try registrar("20,00", "Farmácia")
            == .ignoradoCartaoDesligado(cartao: CartoesApplePay.nomePadrao))
        #expect(try gastosNoBanco().count == 1)
    }

    @Test func desligarNaoApagaGastosJaLancados() throws {
        let ciclo = viagem(dias: [hoje])
        _ = try registrar("12,34", "Padaria", cartao: "Nubank")
        cartoes.definirLigado(nome: "Nubank", userId: userId, ligado: false)

        let gastos = try gastosNoBanco()
        try #require(gastos.count == 1)
        #expect(gastos[0].deletadoEm == nil)
        #expect(ciclo.gasto_total == Decimal(string: "12.34"))
    }

    /// Falha ao ler/gravar a lista de cartões: o erro sobe e a ação responde
    /// "lance no app" — sem a lista não dá para saber se o cartão está ligado.
    @Test func falhaNaListaDeCartoesPropagaErro() throws {
        _ = viagem(dias: [hoje])
        let quebrada = CartoesApplePay(
            arquivo: FileManager.default.temporaryDirectory
                .appendingPathComponent("pasta-\(UUID().uuidString)")
                .appendingPathComponent("cartoes.json"))
        #expect(throws: (any Error).self) {
            try RegistroApplePay.registrar(valor: "12,34", estabelecimento: "Padaria",
                                           userId: userId, em: ctx, fila: fila,
                                           cartoes: quebrada, agora: agora, calendario: cal)
        }
        #expect(try gastosNoBanco().isEmpty)
        #expect(fila.ler(userId: userId).isEmpty)
    }

    // MARK: Recusas

    @Test func valorInvalido() throws {
        _ = viagem(dias: [hoje])
        #expect(try registrar("abc") == .recusado(.valorInvalido))
        #expect(try gastosNoBanco().isEmpty)
    }

    @Test func moedaEstrangeira() throws {
        _ = viagem(dias: [hoje])
        #expect(try registrar("US$ 10,00") == .recusado(.moedaEstrangeira))
        #expect(try gastosNoBanco().isEmpty)
        #expect(fila.ler(userId: userId).isEmpty)
    }

    @Test func semUsuarioRecusaENaoGrava() throws {
        _ = viagem(dias: [hoje])
        #expect(try registrar(userId: nil) == .recusado(.semUsuario))
        #expect(try gastosNoBanco().isEmpty)
        #expect(fila.ler(userId: userId).isEmpty)
    }
}
