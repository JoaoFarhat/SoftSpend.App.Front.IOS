//
//  NetworkMonitor.swift
//  SoftSpend
//
//  Monitora conectividade de rede usando NWPathMonitor.
//  Permite que o app pule chamadas de rede quando offline,
//  evitando congelamento da UI por timeouts longos.
//

import Foundation
import Network
import Combine

/// Por onde o iPhone está saindo para a internet.
nonisolated enum InterfaceDeRede: Equatable, Sendable {
    case wifi, celular, cabo, outra
}

/// O que o `NetworkMonitor` publica a cada mudança do caminho de rede.
nonisolated struct EstadoRede: Equatable, Sendable {
    var conectado: Bool
    var interface: InterfaceDeRede?

    /// Vale disparar um sync: a internet voltou **ou** trocou de caminho
    /// (4G → Wi-Fi, Wi-Fi → 4G). Na troca o iPhone segue "conectado" o tempo
    /// todo, e um endereço que não respondia pelo caminho anterior (a API
    /// local só existe no Wi-Fi; um Wi-Fi sem internet) pode responder agora.
    static func deveSincronizar(de anterior: EstadoRede, para atual: EstadoRede) -> Bool {
        guard atual.conectado else { return false }
        return !anterior.conectado || anterior.interface != atual.interface
    }
}

@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isConnected: Bool
    @Published private(set) var estado: EstadoRede

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "br.com.softspend.networkmonitor")

    private init() {
        // currentPath antes de start() não reflete o estado real da rede
        // (costuma ser .requiresConnection). Iniciar como true preserva o
        // comportamento anterior de tentar sync na primeira carga; o handler
        // corrige assim que o monitor publica o path real.
        isConnected = true
        estado = EstadoRede(conectado: true, interface: nil)

        monitor.pathUpdateHandler = { [weak self] path in
            let novo = EstadoRede(
                conectado: path.status == .satisfied,
                interface: Self.interface(de: path)
            )
            Task { @MainActor in
                guard let self else { return }
                self.isConnected = novo.conectado
                if self.estado != novo { self.estado = novo }
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }

    nonisolated private static func interface(de path: NWPath) -> InterfaceDeRede? {
        guard path.status == .satisfied else { return nil }
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.cellular) { return .celular }
        if path.usesInterfaceType(.wiredEthernet) { return .cabo }
        return .outra
    }
}
