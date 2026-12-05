import Foundation

/// 中継の iPhone 用の口（Bearer の合言葉）。送受信は差し替えられる（テスト・擬似データ）
public protocol PhoneTransport: AnyObject {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public final class URLSessionPhoneTransport: PhoneTransport {
    let session: URLSession
    public init(session: URLSession? = nil) {
        if let session { self.session = session } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 10
            c.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: c)
        }
    }
    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (d, r) = try await session.data(for: request)
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

public enum PhoneAPIError: Error, Equatable, CustomStringConvertible {
    case status(Int)
    case badResponse
    case notConfigured
    public var description: String {
        switch self {
        case .status(401): return "合言葉が合いません（401）"
        case .status(let s): return "中継が \(s) を返しました"
        case .badResponse: return "中継の返事が読めません"
        case .notConfigured: return "中継の設定が入っていません"
        }
    }
}

public final class PhoneAPI {
    public let base: URL
    let token: String
    let transport: PhoneTransport

    /// url・token が空なら nil（archive のときに Secrets.xcconfig から入る）
    public init?(url: String, token: String, transport: PhoneTransport = URLSessionPhoneTransport()) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let u = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "https" || u.host == "127.0.0.1" else { return nil }
        base = u; self.token = t; self.transport = transport
    }

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) -> URLRequest {
        var u = base
        for p in path.split(separator: "/") { u.appendPathComponent(String(p)) }
        if !query.isEmpty, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) {
            c.queryItems = query
            u = c.url ?? u
        }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    private func call<T: Decodable>(_ r: URLRequest, ok: Set<Int> = [200]) async throws -> T {
        let (d, st) = try await transport.send(r)
        guard ok.contains(st) else { throw PhoneAPIError.status(st) }
        do { return try JSONDecoder().decode(T.self, from: d) } catch { throw PhoneAPIError.badResponse }
    }

    public func state() async throws -> PhoneState { try await call(request("GET", "/phone/state")) }

    public func conv(_ id: String, rev: Int?) async throws -> PhoneConv {
        try await call(request("GET", "/phone/conv/\(id)", query: rev.map { [URLQueryItem(name: "rev", value: String($0))] } ?? []))
    }

    public func requests(_ tanto: String) async throws -> [PhoneRequest] {
        struct L: Decodable { var requests: [PhoneRequest] }
        let l: L = try await call(request("GET", "/phone/requests", query: [URLQueryItem(name: "tanto", value: tanto)]))
        return l.requests
    }

    /// 送る。client_id が同じなら中継が1件にまとめるので、失敗したら同じ client_id でやり直してよい。
    /// attachments は JPEG（PhotoPrep で縮めたもの）。依頼と同じ1回の POST に base64 で載せる
    @discardableResult
    public func send(tanto: String, text: String, clientID: String, attachments: [Data] = []) async throws -> String {
        struct A: Encodable { var mime: String; var data: String }
        struct B: Encodable { var tanto_id: String; var text: String; var client_id: String; var attachments: [A]? }
        struct R: Decodable { var id: String }
        let atts = attachments.isEmpty ? nil : attachments.map { A(mime: "image/jpeg", data: $0.base64EncodedString()) }
        let body = try JSONEncoder().encode(B(tanto_id: tanto, text: text, client_id: clientID, attachments: atts))
        let r: R = try await call(request("POST", "/phone/requests", body: body), ok: [200, 201])
        return r.id
    }
}
