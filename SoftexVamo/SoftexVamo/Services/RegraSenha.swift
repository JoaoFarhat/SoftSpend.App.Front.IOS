//
//  RegraSenha.swift
//  SoftSpend
//

import Foundation

/// Requisitos de senha do cadastro e da senha nova do "Esqueci minha senha" —
/// os mesmos do servidor (`_validar_senha_forte` em `Python/dtos/auth.py`).
nonisolated struct RegraSenha: Equatable, Sendable {
    let senha: String

    static let especiais = "!@#$%^&*()_+-=[]{}|;:',.<>?/~`"

    var temMinimo: Bool { senha.unicodeScalars.count >= 8 }
    var cabeNoMaximo: Bool { senha.unicodeScalars.count <= 128 }
    var temMaiuscula: Bool { senha.contains(where: { $0.isUppercase }) }
    var temMinuscula: Bool { senha.contains(where: { $0.isLowercase }) }
    var temNumero: Bool {
        senha.unicodeScalars.contains { $0.properties.generalCategory == .decimalNumber }
    }
    var temEspecial: Bool { senha.contains(where: { Self.especiais.contains($0) }) }

    var valida: Bool {
        temMinimo && cabeNoMaximo && temMaiuscula && temMinuscula && temNumero && temEspecial
    }
}
