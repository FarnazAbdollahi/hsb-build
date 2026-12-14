import Foundation

/// Runs the bundled `cloudflared` to expose the local MCP server over HTTPS.
final class Tunnel {
    var onURL: ((String?) -> Void)?
    var onStatus: ((String) -> Void)?
    private var process: Process?
    private var wantRunning = false
    private var mode = "quick"
    private var port: UInt16 = 0
    private var token = ""

    var binary: URL? {
        if let u = Bundle.main.url(forAuxiliaryExecutable: "cloudflared"), FileManager.default.isExecutableFile(atPath: u.path) { return u }
        for p in ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"] where FileManager.default.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        return nil
    }

    func start(mode: String, port: UInt16, token: String) {
        stop()
        self.mode = mode; self.port = port; self.token = token
        wantRunning = true
        launch()
    }

    func stop() {
        wantRunning = false
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
        onStatus?("خاموش")
    }

    private func launch() {
        guard wantRunning else { return }
        guard let bin = binary else { onStatus?("cloudflared پیدا نشد"); return }
        let p = Process()
        p.executableURL = bin
        if mode == "named" {
            guard !token.isEmpty else { onStatus?("توکن تونل ثابت وارد نشده"); return }
            p.arguments = ["tunnel", "--no-autoupdate", "run", "--token", token]
        } else {
            onURL?(nil)
            p.arguments = ["tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:\(port)"]
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let isNamed = mode == "named"
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            if !isNamed, let r = s.range(of: #"https://[a-z0-9-]+\.trycloudflare\.com"#, options: .regularExpression) {
                self?.onURL?(String(s[r]))
                self?.onStatus?("روشن")
            }
            if isNamed, s.contains("Registered tunnel connection") { self?.onStatus?("روشن") }
        }
        p.terminationHandler = { [weak self] _ in
            guard let self, self.wantRunning else { return }
            self.onStatus?("قطع شد، اتصال دوباره…")
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { self.launch() }
        }
        do {
            try p.run()
            process = p
            onStatus?("در حال اتصال…")
        } catch {
            onStatus?("خطا: \(error.localizedDescription)")
        }
    }
}
