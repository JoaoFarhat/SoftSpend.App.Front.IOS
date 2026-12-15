//
//  DatasDaAPI.swift
//  SoftSpend
//

import Foundation

/// Leitura das datas do JSON da API, fora do `NetworkManager` para ser testada
/// como função pura. O servidor manda ISO 8601 com fuso (com ou sem fração) ou
/// `yyyy-MM-dd'T'HH:mm:ss` sem fuso, que é UTC — nunca o fuso do aparelho.
///
/// Os formatadores ficam criados uma vez só. Compartilhar é seguro:
/// `ISO8601DateFormatter` é thread-safe e `DateFormatter` é thread-safe
/// (iOS 7+/macOS 10.9+, 64 bits) desde que a configuração não mude depois de
/// criado — e aqui nunca muda.
nonisolated enum DatasDaAPI {
    private static let isoComFracao: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoSemFracao: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let utcSemFuso: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    /// `DateFormatter` é leniente até com separador e largura do campo: sem a
    /// volta exata, "2026-11-25 10:30:00" ou "2026-7-5T10:30:00" virariam
    /// data válida. Reformatar e comparar garante o formato único do fio.
    private static func utcSemFusoEstrito(_ texto: String) -> Date? {
        guard let data = utcSemFuso.date(from: texto),
              utcSemFuso.string(from: data) == texto else {
            return nil
        }
        return data
    }

    /// Lê os três formatos aceitos da API; `nil` se nenhum serve.
    static func ler(_ texto: String) -> Date? {
        // O `ISO8601DateFormatter` aceita mais que "Z" e deslocamento como fuso
        // (ex.: o sufixo "UTC"); só esses dois vêm no fio.
        if texto.range(of: #"(Z|[+-]\d{2}:?\d{2})$"#, options: .regularExpression) != nil {
            if let data = isoComFracao.date(from: texto) { return data }
            if let data = isoSemFracao.date(from: texto) { return data }
        }
        return utcSemFusoEstrito(texto)
    }

    /// O decoder do JSON da API. Devolve uma instância nova (como o
    /// `NetworkManager` sempre fez ao montar a dele): o caller guarda e usa a
    /// sua, sem compartilhar estado mutável entre actors.
    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)

            if let date = ler(value) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Data inválida: \(value)"
            )
        }
        return d
    }

    /// O encoder do JSON da API: datas em ISO 8601 UTC, sem fração (o
    /// `.iso8601` do Foundation). Instância nova pelo mesmo motivo do decoder.
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
