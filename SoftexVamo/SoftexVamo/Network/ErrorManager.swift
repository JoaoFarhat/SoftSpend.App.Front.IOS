import Foundation
import Combine
import SwiftUI
import CoreData
import SwiftData
import os

@MainActor
class ErrorManager: ObservableObject {
    @Published var isPresented = false
    @Published var title = "Erro"
    @Published var message = ""
    @Published var requestId: String?

    private nonisolated static let logger = Logger(subsystem: "br.com.softspend", category: "ErrorManager")

    nonisolated static func requestIdVisivel(_ requestId: String?) -> String? {
        guard let requestId, !requestId.isEmpty, requestId != "-" else { return nil }
        return requestId
    }

    nonisolated static func texto(de erro: Error) -> String {
        if let apiError = erro as? APIError {
            return apiError.localizedDescription
        }
        if ErroDeConexao.eh(erro) {
            return ErroDeConexao.mensagem
        }
        if ehErroDoSistema(erro) {
            return "Erro inesperado"
        }
        if let erroComFrase = erro as? LocalizedError,
           let frase = erroComFrase.errorDescription,
           !frase.isEmpty {
            return frase
        }
        return "Erro inesperado"
    }

    func show(title: String = "Erro", message: String, requestId: String? = nil) {
        self.title = title
        self.message = message
        self.requestId = Self.requestIdVisivel(requestId)
        self.isPresented = true
    }

    func show(error: Error, requestId: String? = nil) {
        // Ação do usuário que precisa do servidor (exportar, apagar uma
        // viagem...): em português, e dizendo que nada se perde.
        if ErroDeConexao.eh(error) {
            show(title: "Sem internet", message: ErroDeConexao.mensagem)
            return
        }
        Self.registrarErroDoSistema(error)
        show(message: Self.texto(de: error), requestId: requestId ?? (error as? APIError)?.requestId)
    }

    nonisolated static func ehErroDoSistema(_ erro: Error) -> Bool {
        if erro is SwiftDataError { return true }
        let nsError = erro as NSError
        return nsError.domain == NSCocoaErrorDomain
            || nsError.domain == NSSQLiteErrorDomain
            || nsError.domain == NSPOSIXErrorDomain
            || nsError.domain == NSOSStatusErrorDomain
    }

    nonisolated static func identificacaoParaLog(de erro: Error) -> String {
        let nsError = erro as NSError
        return "\(type(of: erro)) \(nsError.domain) \(nsError.code)"
    }

    private nonisolated static func registrarErroDoSistema(_ erro: Error) {
        guard ehErroDoSistema(erro) else { return }
        logger.error("Erro do sistema no alerta: \(identificacaoParaLog(de: erro), privacy: .public)")
    }
}
