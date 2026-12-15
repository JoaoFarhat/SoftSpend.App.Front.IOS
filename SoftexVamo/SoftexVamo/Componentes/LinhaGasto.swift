import SwiftUI

/// "13:42": hora do gasto (`criadoEm`) em 24h, independente do idioma do aparelho.
nonisolated func horaCurta(_ data: Date, fuso: TimeZone) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = fuso
    let c = cal.dateComponents([.hour, .minute], from: data)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

/// Uma linha da lista de gastos: ícone, título, selo de apoio e valor.
///
/// O apoio segue a tela aprovada: selo neutro com a categoria, ou selo de
/// alerta "Falta a foto"; ao lado, a hora em texto fraco quando couber.
struct LinhaGasto: View {
    let titulo: String
    let valor: Decimal
    let categoria: Categoria
    let criadoEm: Date
    let faltaFoto: Bool
    let estadoEnvio: EstadoEnvio
    /// "€ 12,50 a 6,21" do gasto em outra moeda, menor, sob o valor em reais.
    let textoConversao: String?

    init(gasto: GastosDia) {
        self.init(
            titulo: gasto.titulo,
            valor: gasto.valor,
            categoria: gasto.categoria,
            criadoEm: gasto.criadoEm,
            faltaFoto: gasto.comprovanteUrl == nil && gasto.comprovanteDataCriptografado == nil,
            estadoEnvio: EstadoEnvio.de(gasto),
            textoConversao: MoedaNaTela.textoConversao(gasto)
        )
    }

    init(observado: GastoObservado) {
        self.init(
            titulo: observado.titulo,
            valor: observado.valor,
            categoria: observado.categoria,
            criadoEm: observado.criadoEm,
            faltaFoto: !observado.comprovantePresente,
            estadoEnvio: observado.estadoEnvio,
            textoConversao: observado.textoConversao
        )
    }

    private init(titulo: String, valor: Decimal, categoria: Categoria, criadoEm: Date,
                 faltaFoto: Bool, estadoEnvio: EstadoEnvio, textoConversao: String?) {
        self.titulo = titulo
        self.valor = valor
        self.categoria = categoria
        self.criadoEm = criadoEm
        self.faltaFoto = faltaFoto
        self.estadoEnvio = estadoEnvio
        self.textoConversao = textoConversao
    }

    @ScaledMetric(relativeTo: .body) private var tamanhoIcone: CGFloat = 36

    private var hora: String { horaCurta(criadoEm, fuso: DiaDoCalendario.fusoDoAparelho()) }

    private var selo: Selo {
        faltaFoto
            ? Selo(texto: "Falta a foto", estilo: .alerta)
            : Selo(texto: categoria.localizedName, estilo: .neutro)
    }

    private var rotuloAcessivel: String {
        let apoio = faltaFoto
            ? "\(categoria.localizedName), \(hora), falta a foto"
            : "\(categoria.localizedName), \(hora)"
        let envio = estadoEnvio.rotuloAcessivel.map { ", \($0)" } ?? ""
        let conversao = textoConversao.map { ", \($0)" } ?? ""
        return "\(titulo), \(apoio), \(formatarBRL(valor))\(conversao)\(envio)"
    }

    var body: some View {
        HStack(spacing: Espaco.m) {
            IconeCategoria(categoria, tamanho: tamanhoIcone)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(titulo)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Tema.texto)
                        .lineLimit(1)
                    IconeEstadoEnvio(estado: estadoEnvio)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        selo
                        Text(hora)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Tema.textoFraco)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    selo
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let textoConversao {
                // Gasto em outra moeda: "R$ 77,63" e, menor, "€ 12,50 a 6,21".
                VStack(alignment: .trailing, spacing: 2) {
                    ValorMonetario(valor)
                        .font(.body)
                        .foregroundStyle(Tema.texto)
                    Text(textoConversao)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Tema.textoFraco)
                        .lineLimit(1)
                }
                .layoutPriority(1)
            } else {
                ValorMonetario(valor, simbolo: false)
                    .font(.body)
                    .foregroundStyle(Tema.texto)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, Espaco.g)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rotuloAcessivel)
    }
}

#if DEBUG
private struct LinhasExemplo: View {
    let gastos = DadosExemplo.compartilhado.gastosDeHoje

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(gastos.enumerated()), id: \.element.id) { indice, gasto in
                if indice > 0 {
                    Rectangle().fill(Tema.borda).frame(height: 0.5).padding(.leading, 64)
                }
                LinhaGasto(gasto: gasto)
            }
        }
        .background(Tema.superficie, in: RoundedRectangle(cornerRadius: Raio.lista, style: .continuous))
        .padding()
        .frame(maxHeight: .infinity)
        .background(Tema.fundo)
    }
}

#Preview("Claro") { LinhasExemplo().preferredColorScheme(.light) }
#Preview("Escuro") { LinhasExemplo().preferredColorScheme(.dark) }
#endif
