import SwiftUI

/// Filtro com que "Todos os gastos" abre.
enum FiltroGastos: Hashable {
    case todos
    case semComprovante
    case categoria(Categoria)
}

/// Destinos empilhados em cada aba (`.navigationDestination(for: Rota.self)` no `MainView`).
enum Rota: Hashable {
    case novaViagem
    case viagens
    case viagem(UUID)
    case compararViagens
    /// `cicloId` nil = a viagem do início; com id, os gastos daquela viagem
    /// (ex.: "Resolver" em Fechar viagem, aberta a partir de Viagens).
    case todosGastos(filtro: FiltroGastos, cicloId: UUID? = nil)
    case detalheGasto(UUID)
    case fecharViagem(UUID)
    /// "Dividir a viagem" (saldos e acerto), só em viagem com grupo.
    case dividirViagem(UUID)
    /// "Convidar": o dono gera o código da viagem compartilhada.
    case convidar(UUID)
    /// "Entrar com código", aberta em Viagens.
    case entrarComCodigo
    /// "Quem está na viagem" (viagem compartilhada): a lista dos membros e,
    /// para o dono, o "Remover" de cada convidado.
    case quemEstaNaViagem(UUID)
    case perfil
}

nonisolated private struct ChaveAbrirRota: EnvironmentKey {
    static var defaultValue: (Rota) -> Void { { _ in } }
}

extension EnvironmentValues {
    /// Empilha uma rota na `NavigationStack` da aba atual do `MainView` (`.viagens` troca para a aba Viagens).
    var abrirRota: (Rota) -> Void {
        get { self[ChaveAbrirRota.self] }
        set { self[ChaveAbrirRota.self] = newValue }
    }
}
