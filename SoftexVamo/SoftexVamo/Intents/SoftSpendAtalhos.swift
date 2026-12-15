//
//  SoftSpendAtalhos.swift
//  SoftexVamo
//
//  App Shortcuts do SoftSpend (§1.3 de docs/cartao-sem-open-finance.md).
//

import AppIntents

/// Faz as ações aparecerem no app Atalhos e na Siri sem o usuário montar
/// nada. A Apple exige o nome do app (`\(.applicationName)`) em toda frase.
nonisolated struct SoftSpendAtalhos: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RegistrarGastoIntent(),
            phrases: [
                "Registrar gasto no \(.applicationName)",
                "Lançar gasto no \(.applicationName)",
                "Anotar compra no \(.applicationName)",
            ],
            shortTitle: "Registrar gasto",
            systemImageName: "creditcard"
        )
        AppShortcut(
            intent: QuantoPossoGastarIntent(),
            phrases: [
                "Quanto posso gastar hoje no \(.applicationName)",
                "Quanto sobra da diária no \(.applicationName)",
                "Saldo de hoje no \(.applicationName)",
            ],
            shortTitle: "Quanto posso gastar",
            systemImageName: "banknote"
        )
    }
}
