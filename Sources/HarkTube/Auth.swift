import Foundation
import Security
import CryptoKit
import AppKit

enum Keychain {
    static let service = "com.hark.harktube"

    static func set(_ value: String, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(q as CFDictionary)
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

struct TokenSet {
    var access: String
    var refresh: String?
    var expires: Date
}

private final class CodeBox {
    private var cont: CheckedContinuation<[String: String], Never>?
    private var value: [String: String]?
    private let lock = NSLock()

    func deliver(_ v: [String: String]) {
        lock.lock()
        if let c = cont {
            cont = nil
            lock.unlock()
            c.resume(returning: v)
        } else {
            if value == nil { value = v }
            lock.unlock()
        }
    }

    func wait() async -> [String: String] {
        await withCheckedContinuation { c in
            lock.lock()
            if let v = value {
                value = nil
                lock.unlock()
                c.resume(returning: v)
            } else {
                cont = c
                lock.unlock()
            }
        }
    }
}

enum OAuth {
    static let scopes = [
        "https://www.googleapis.com/auth/youtube.upload",
        "https://www.googleapis.com/auth/youtube.force-ssl",
    ]

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func randomString(_ bytes: Int = 32) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return base64url(Data(b))
    }

    static func formEncode(_ p: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let s = p.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }.joined(separator: "&")
        return Data(s.utf8)
    }

    /// Browser-based sign-in with loopback redirect + PKCE.
    static func signIn(clientId: String, clientSecret: String) async throws -> TokenSet {
        let box = CodeBox()
        let server = HTTPServer { req in
            if req.path == "/callback" {
                box.deliver(req.query)
                let ok = req.query["code"] != nil
                let msg = ok ? "اتصال انجام شد. می‌توانید به HarkTube برگردید." : "اتصال انجام نشد. دوباره تلاش کنید."
                let html = "<html dir=rtl><meta charset=utf-8><body style='font-family:-apple-system;background:#0f0f12;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh'><h2>\(msg)</h2></body></html>"
                return .text(html, type: "text/html; charset=utf-8")
            }
            return .text("", status: 404)
        }
        let port = try await server.start(port: 0)
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(port)/callback"
        let verifier = randomString(48)
        let challenge = base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = randomString(16)
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientId),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent select_account"),
        ]
        let authURL = c.url!
        await MainActor.run { _ = NSWorkspace.shared.open(authURL) }
        Task {
            try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
            box.deliver(["error": "timeout"])
        }
        let result = await box.wait()
        if let e = result["error"] { throw AppError(e == "timeout" ? "زمان ورود تمام شد." : "گوگل اجازه نداد: \(e)") }
        guard result["state"] == state, let code = result["code"] else { throw AppError("پاسخ نامعتبر از گوگل.") }
        return try await tokenRequest([
            "code": code,
            "client_id": clientId,
            "client_secret": clientSecret,
            "redirect_uri": redirect,
            "grant_type": "authorization_code",
            "code_verifier": verifier,
        ])
    }

    static func refresh(clientId: String, clientSecret: String, refreshToken: String) async throws -> TokenSet {
        var t = try await tokenRequest([
            "client_id": clientId,
            "client_secret": clientSecret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])
        if t.refresh == nil { t.refresh = refreshToken }
        return t
    }

    static func revoke(_ token: String) async {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = formEncode(["token": token])
        _ = try? await URLSession.shared.data(for: r)
    }

    private static func tokenRequest(_ p: [String: String]) async throws -> TokenSet {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = formEncode(p)
        let (d, resp) = try await URLSession.shared.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let access = j["access_token"] as? String else {
            let e = (j["error_description"] as? String) ?? (j["error"] as? String) ?? "خطای ناشناخته"
            throw AppError("خطای توکن گوگل: \(e)")
        }
        let exp = (j["expires_in"] as? Double) ?? 3600
        return TokenSet(access: access, refresh: j["refresh_token"] as? String, expires: Date().addingTimeInterval(exp - 60))
    }
}
