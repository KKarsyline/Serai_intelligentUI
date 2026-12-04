import Foundation

// 网关连接配置：地址 + 穿过 Cloudflare Access 的钥匙注入。
// 网关是「前后端一体」的服务，chat.example.org 根路径给网页、/api/v1 给数据。
enum APIConfig {
    static let scheme = "https"
    static let host = "chat.example.org"
    static let apiPrefix = "/api/v1"

    // 拼一个 /api/v1 下的完整 URL。path 以 "/" 开头，例如 "/conversations"。
    static func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.path = apiPrefix + path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else {
            preconditionFailure("APIConfig 拼 URL 失败：\(path)")
        }
        return url
    }

    static func rawURL(_ absolutePath: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.path = absolutePath
        return comps.url
    }

    static func authorize(_ request: inout URLRequest) {
        request.setValue(APISecrets.cfAccessClientID, forHTTPHeaderField: "CF-Access-Client-Id")
        request.setValue(APISecrets.cfAccessClientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
    }

    // snake_case → camelCase 的解码器（网关字段是 created_at 这种）。
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }
}
