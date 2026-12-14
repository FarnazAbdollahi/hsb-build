import Foundation
import Network

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var body: Data
}

struct HTTPResponse {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()

    static func json(_ obj: [String: Any], status: Int = 200, extra: [String: String] = [:]) -> HTTPResponse {
        raw(obj, status: status, extra: extra)
    }

    static func jsonArray(_ obj: [[String: Any]], status: Int = 200) -> HTTPResponse {
        raw(obj, status: status, extra: [:])
    }

    static func raw(_ obj: Any, status: Int, extra: [String: String]) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        var h = extra
        h["Content-Type"] = "application/json; charset=utf-8"
        return HTTPResponse(status: status, headers: h, body: data)
    }

    static func text(_ s: String, status: Int = 200, type: String = "text/plain; charset=utf-8") -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": type], body: Data(s.utf8))
    }

    func serialize() -> Data {
        var s = "HTTP/1.1 \(status) \(HTTPResponse.reason(status))\r\n"
        var h = headers
        h["Content-Length"] = "\(body.count)"
        h["Connection"] = "close"
        h["Access-Control-Allow-Origin"] = "*"
        h["Access-Control-Allow-Headers"] = "Authorization, Content-Type, X-API-Key, Mcp-Session-Id, MCP-Protocol-Version"
        h["Access-Control-Allow-Methods"] = "GET, POST, DELETE, OPTIONS"
        for (k, v) in h { s += "\(k): \(v)\r\n" }
        s += "\r\n"
        var d = Data(s.utf8)
        d.append(body)
        return d
    }

    static func reason(_ c: Int) -> String {
        switch c {
        case 200: return "OK"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        default: return "Status"
        }
    }
}

/// Minimal HTTP/1.1 server on Network.framework. One request per connection.
final class HTTPServer {
    private let handler: (HTTPRequest) async -> HTTPResponse
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "harktube.http")

    init(handler: @escaping (HTTPRequest) async -> HTTPResponse) {
        self.handler = handler
    }

    /// Binds to 127.0.0.1 only. Returns the bound port.
    func start(port: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let p: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: p)
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        return try await withCheckedThrowingContinuation { cont in
            var done = false
            l.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    if !done { done = true; cont.resume(returning: l.port?.rawValue ?? port) }
                case .failed(let e):
                    if !done { done = true; cont.resume(throwing: e) }
                default: break
                }
            }
            l.start(queue: self.queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 50_000_000 { conn.cancel(); return }
            if let req = HTTPServer.parse(buf) {
                let h = self.handler
                Task {
                    let resp: HTTPResponse
                    if req.method == "OPTIONS" { resp = HTTPResponse(status: 204) } else { resp = await h(req) }
                    conn.send(content: resp.serialize(), completion: .contentProcessed { _ in conn.cancel() })
                }
            } else if isComplete || error != nil {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    static func parse(_ data: Data) -> HTTPRequest? {
        guard let range = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerData = data.subdata(in: data.startIndex..<range.lowerBound)
        guard let headerStr = String(data: headerData, encoding: .utf8) else { return nil }
        var lines = headerStr.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            if let i = l.firstIndex(of: ":") {
                let k = String(l[..<i]).lowercased()
                let v = String(l[l.index(after: i)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        let len = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = range.upperBound
        guard data.endIndex - bodyStart >= len else { return nil }
        let body = data.subdata(in: bodyStart..<(bodyStart + len))
        let target = String(first[1])
        let comps = URLComponents(string: "http://localhost" + target)
        var q: [String: String] = [:]
        comps?.queryItems?.forEach { q[$0.name] = $0.value ?? "" }
        return HTTPRequest(method: String(first[0]).uppercased(), path: comps?.path ?? target, query: q, headers: headers, body: body)
    }
}
