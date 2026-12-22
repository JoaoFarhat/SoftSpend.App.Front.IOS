//
//  AvisoNotificacoesDesligadas.swift
//  SoftSpend
//

/// Regra do aviso do Perfil: só aparece com a permissão negada e pelo menos
/// uma notificação ligada no app. Com `.naoPerguntada` não aparece, porque o
/// app ainda vai abrir o pedido do sistema nos fluxos permitidos.
nonisolated enum AvisoNotificacoesDesligadas {
    static func mostrar(permissao: PermissaoDeLembrete, avisosAtivos: Bool, lembreteAtivo: Bool) -> Bool {
        permissao == .negada && (avisosAtivos || lembreteAtivo)
    }
}
