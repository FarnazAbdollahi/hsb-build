import Foundation
import SwiftUI
import UserNotifications
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var settings = Settings() { didSet { save() } }
    @Published var channels: [ChannelAccount] = [] { didSet { save() } }
    @Published var jobs: [UploadJob] = []
    @Published var serverRunning = false
    @Published var serverError: String?
    @Published var boundPort: UInt16 = 0
    @Published var tunnelURL: String?
    @Published var tunnelStatus = "خاموش"
    @Published var signingIn = false
    @Published var lastError: String?
    @Published var apiKey: String = ""
    @Published var clientSecret: String = ""
    @Published var pendingApproval: Set<String> = []

    private var tokens: [String: TokenSet] = [:]
    private var server: HTTPServer?
    private var running: Set<String> = []
    let tunnel = Tunnel()
    lazy var mcp = MCPHandler(state: self)

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HarkTube", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    var tmpDir: URL {
        let d = dir.appendingPathComponent("tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private var loading = false

    init() {
        loading = true
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: dir.appendingPathComponent("settings.json")),
           let s = try? dec.decode(Settings.self, from: d) { settings = s }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("channels.json")),
           let c = try? dec.decode([ChannelAccount].self, from: d) { channels = c }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("jobs.json")),
           let j = try? dec.decode([UploadJob].self, from: d) {
            jobs = j.map { var x = $0; if ![.done, .failed].contains(x.state) { x.state = .failed; x.error = "اپ بسته شد؛ دوباره تلاش کنید." }; return x }
        }
        loading = false
        apiKey = Keychain.get("mcp_api_key") ?? {
            let k = "hk_" + OAuth.randomString(24)
            Keychain.set(k, for: "mcp_api_key")
            return k
        }()
        clientSecret = Keychain.get("google_client_secret") ?? ""
        tunnel.onURL = { [weak self] u in Task { @MainActor in self?.tunnelURL = u } }
        tunnel.onStatus = { [weak self] s in Task { @MainActor in self?.tunnelStatus = s } }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func save() {
        guard !loading else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        try? enc.encode(settings).write(to: dir.appendingPathComponent("settings.json"))
        try? enc.encode(channels).write(to: dir.appendingPathComponent("channels.json"))
    }

    func saveJobs() {
        let keep = Array(jobs.prefix(300))
        try? JSONEncoder().encode(keep).write(to: dir.appendingPathComponent("jobs.json"))
    }

    // MARK: Lifecycle

    func boot() async {
        await startServer()
        if settings.autoStart && settings.tunnelMode != "off" { startTunnel() }
    }

    func serve(_ r: HTTPRequest) async -> HTTPResponse {
        await mcp.handle(r)
    }

    func startServer() async {
        server?.stop()
        let s = HTTPServer { [weak self] req in
            guard let self else { return .text("gone", status: 500) }
            return await self.serve(req)
        }
        do {
            boundPort = try await s.start(port: settings.port)
            server = s
            serverRunning = true
            serverError = nil
        } catch {
            serverRunning = false
            serverError = "پورت \(settings.port) آزاد نیست: \(error.localizedDescription)"
        }
    }

    func startTunnel() {
        guard serverRunning else { return }
        tunnelURL = settings.tunnelMode == "named" && !settings.publicHostname.isEmpty
            ? "https://\(settings.publicHostname.replacingOccurrences(of: "https://", with: ""))" : nil
        tunnel.start(mode: settings.tunnelMode, port: boundPort, token: Keychain.get("cf_tunnel_token") ?? "")
    }

    func stopTunnel() {
        tunnel.stop()
        tunnelURL = nil
    }

    var mcpURL: String? { tunnelURL.map { $0 + "/mcp" } }

    func regenerateKey() {
        let k = "hk_" + OAuth.randomString(24)
        Keychain.set(k, for: "mcp_api_key")
        apiKey = k
    }

    func setClientSecret(_ s: String) {
        clientSecret = s
        Keychain.set(s, for: "google_client_secret")
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { lastError = error.localizedDescription }
    }

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    // MARK: Channels

    func addChannel() async {
        guard !settings.clientId.isEmpty, !clientSecret.isEmpty else {
            lastError = "اول Client ID و Client Secret گوگل را در تنظیمات وارد کنید."
            return
        }
        signingIn = true
        defer { signingIn = false }
        do {
            let t = try await OAuth.signIn(clientId: settings.clientId, clientSecret: clientSecret)
            guard let refresh = t.refresh else { throw AppError("گوگل refresh token نداد؛ دسترسی قبلی را از حساب گوگل حذف و دوباره تلاش کنید.") }
            let api = YouTubeAPI { _ in t.access }
            let ch = try await api.myChannel()
            Keychain.set(refresh, for: "refresh_\(ch.id)")
            tokens[ch.id] = t
            channels.removeAll { $0.id == ch.id }
            channels.append(ch)
            if settings.defaultChannelId == nil || !channels.contains(where: { $0.id == settings.defaultChannelId }) {
                settings.defaultChannelId = ch.id
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeChannel(_ id: String) async {
        if let r = Keychain.get("refresh_\(id)") { await OAuth.revoke(r) }
        Keychain.delete("refresh_\(id)")
        tokens[id] = nil
        channels.removeAll { $0.id == id }
        if settings.defaultChannelId == id { settings.defaultChannelId = channels.first?.id }
    }

    var defaultChannel: ChannelAccount? {
        channels.first { $0.id == settings.defaultChannelId } ?? channels.first
    }

    func accessToken(_ channelId: String, force: Bool) async throws -> String {
        if !force, let t = tokens[channelId], t.expires > Date() { return t.access }
        guard let refresh = Keychain.get("refresh_\(channelId)") else {
            throw AppError("دسترسی کانال منقضی شده؛ در اپ HarkTube کانال را دوباره متصل کنید.")
        }
        let t = try await OAuth.refresh(clientId: settings.clientId, clientSecret: clientSecret, refreshToken: refresh)
        tokens[channelId] = t
        return t.access
    }

    func api(_ channelId: String) -> YouTubeAPI {
        YouTubeAPI { [weak self] force in
            guard let self else { throw AppError("app closed") }
            return try await self.accessToken(channelId, force: force)
        }
    }

    func refreshChannelInfo() async {
        for c in channels {
            if let fresh = try? await api(c.id).myChannel(), let i = channels.firstIndex(where: { $0.id == c.id }) {
                channels[i] = fresh
            }
        }
    }

    // MARK: Jobs

    var uploadsToday: Int {
        let cal = Calendar(identifier: .gregorian)
        // YouTube quota resets at midnight Pacific time
        var pt = cal
        pt.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return jobs.filter { $0.videoId != nil && pt.isDateInToday($0.createdAt) }.count
    }

    func enqueue(_ args: [String: Any], source: String) throws -> UploadJob {
        var req = try VideoRequest.parse(args)
        guard let ch = defaultChannel else {
            throw AppError("هیچ کانال یوتیوبی در اپ HarkTube متصل نیست. صاحب اپ باید یک کانال اضافه کند.")
        }
        req.title = req.title.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "")
        if req.title.count > 100 { req.title = String(req.title.prefix(100)) }
        let json = String(data: (try? JSONSerialization.data(withJSONObject: args)) ?? Data(), encoding: .utf8) ?? "{}"
        var privacy = req.privacy ?? settings.defaultPrivacy
        if req.publishAt != nil { privacy = "private" }
        let job = UploadJob(id: String(UUID().uuidString.prefix(8)).lowercased(), createdAt: Date(), title: req.title,
                            channelId: ch.id, channelTitle: ch.title, state: .queued, progress: 0, videoId: nil,
                            error: nil, warnings: [], source: source, privacy: privacy, publishAt: req.publishAt,
                            requestJSON: json)
        jobs.insert(job, at: 0)
        if settings.requireApproval && source != "manual" { pendingApproval.insert(job.id) }
        saveJobs()
        pump()
        return job
    }

    func approve(_ id: String) { pendingApproval.remove(id); pump() }

    func cancelPending(_ id: String) {
        pendingApproval.remove(id)
        update(id) { $0.state = .failed; $0.error = "توسط صاحب اپ رد شد." }
    }

    func retry(_ job: UploadJob) {
        guard let d = job.requestJSON.data(using: .utf8),
              let a = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        _ = try? enqueue(a, source: job.source)
    }

    func removeJob(_ id: String) { jobs.removeAll { $0.id == id }; saveJobs() }

    func job(_ id: String) -> UploadJob? { jobs.first { $0.id == id } }

    private func update(_ id: String, _ f: (inout UploadJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        f(&jobs[i])
        if jobs[i].state != .uploading { saveJobs() }
    }

    private func pump() {
        let limit = max(1, settings.maxConcurrent)
        for j in jobs.reversed() where j.state == .queued && !running.contains(j.id) && !pendingApproval.contains(j.id) {
            if running.count >= limit { break }
            running.insert(j.id)
            Task { await self.run(j.id) }
        }
    }

    private func run(_ id: String) async {
        defer { running.remove(id); saveJobs(); pump() }
        guard let job = self.job(id), let d = job.requestJSON.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let req = try? VideoRequest.parse(args) else { return }
        var temps: [URL] = []
        defer { temps.forEach { try? FileManager.default.removeItem(at: $0) } }
        let yt = api(job.channelId)
        do {
            // 1. Get the file
            var file: URL
            if let p = req.filePath, FileManager.default.fileExists(atPath: (p as NSString).expandingTildeInPath) {
                file = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            } else if let u = req.videoURL, let url = URL(string: u) {
                update(id) { $0.state = .downloading }
                file = try await download(url, ext: url.pathExtension.isEmpty ? "mp4" : url.pathExtension)
                temps.append(file)
            } else { throw AppError("فایل ویدئو پیدا نشد.") }

            // 2. Build metadata
            var desc = req.description
            if !req.chapters.isEmpty {
                var ch = req.chapters.sorted { (VideoRequest.seconds($0.0) ?? 0) < (VideoRequest.seconds($1.0) ?? 0) }
                if VideoRequest.seconds(ch[0].0) != 0 { ch.insert(("0:00", "شروع"), at: 0) }
                desc += "\n\n" + ch.map { "\($0.0) \($0.1)" }.joined(separator: "\n")
                if ch.count < 3 { update(id) { $0.warnings.append("یوتیوب برای نمایش فصل‌ها حداقل ۳ فصل ۱۰ ثانیه‌ای می‌خواهد.") } }
            }
            if !settings.signature.isEmpty { desc += "\n\n" + settings.signature }
            desc = desc.replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
            while desc.utf8.count > 5000 { desc.removeLast() }

            var tags = req.tags + settings.defaultTags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            tags = tags.filter { !$0.isEmpty }.map { $0.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "") }
            var kept: [String] = []
            var total = 0
            for t in tags where !kept.contains(t) {
                let cost = t.count + (t.contains(" ") ? 2 : 0) + (kept.isEmpty ? 0 : 1)
                if total + cost > 500 { break }
                kept.append(t); total += cost
            }

            var snippet: [String: Any] = [
                "title": req.title, "description": desc, "tags": kept,
                "categoryId": req.categoryId ?? settings.defaultCategory,
            ]
            let lang = req.language ?? settings.defaultLanguage
            if !lang.isEmpty { snippet["defaultLanguage"] = lang }
            snippet["defaultAudioLanguage"] = req.audioLanguage ?? lang
            var status: [String: Any] = [
                "privacyStatus": job.privacy,
                "selfDeclaredMadeForKids": req.madeForKids,
                "license": req.license,
                "embeddable": req.embeddable,
                "publicStatsViewable": req.publicStatsViewable,
            ]
            if let p = req.publishAt { status["publishAt"] = p }
            if let s = req.syntheticMedia { status["containsSyntheticMedia"] = s }
            var meta: [String: Any] = ["snippet": snippet, "status": status]
            var parts = ["snippet", "status"]
            if req.recordingDate != nil || req.location != nil {
                var rd: [String: Any] = [:]
                if let r = req.recordingDate { rd["recordingDate"] = r.contains("T") ? r : r + "T00:00:00Z" }
                if let l = req.location { rd["location"] = l }
                meta["recordingDetails"] = rd
                parts.append("recordingDetails")
            }
            if let l = req.localizations, !l.isEmpty { meta["localizations"] = l; parts.append("localizations") }

            // 3. Upload
            update(id) { $0.state = .uploading; $0.progress = 0 }
            let res = try await yt.uploadVideo(file: file, metadata: meta, parts: parts.joined(separator: ","),
                                               notify: req.notifySubscribers ?? settings.notifySubscribers) { p in
                Task { @MainActor in self.update(id) { $0.progress = p } }
            }
            guard let vid = res["id"] as? String else { throw AppError("یوتیوب شناسهٔ ویدئو را برنگرداند.") }
            update(id) { $0.videoId = vid; $0.state = .finishing; $0.progress = 1 }

            // 4. Thumbnail
            if req.thumbnailURL != nil || req.thumbnailPath != nil {
                do {
                    var data: Data
                    var mime = "image/jpeg"
                    if let p = req.thumbnailPath {
                        data = try Data(contentsOf: URL(fileURLWithPath: (p as NSString).expandingTildeInPath))
                        if p.lowercased().hasSuffix(".png") { mime = "image/png" }
                    } else {
                        let (d, r) = try await URLSession.shared.data(from: URL(string: req.thumbnailURL!)!)
                        data = d
                        if let t = (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), t.hasPrefix("image/") { mime = t }
                    }
                    if data.count > 2_000_000 { throw AppError("حجم تامبنیل بیش از ۲ مگابایت است.") }
                    try await yt.setThumbnail(videoId: vid, data: data, mime: mime)
                } catch {
                    let msg = error.localizedDescription
                    update(id) { $0.warnings.append("تامبنیل: \(msg) (کانال باید تأیید شماره تلفن داشته باشد)") }
                }
            }

            // 5. Playlist
            if req.playlistId != nil || req.playlistTitle != nil {
                do {
                    var pid = req.playlistId
                    if pid == nil, let t = req.playlistTitle {
                        let lists = try await yt.listPlaylists()
                        pid = lists.first { ($0["title"] as? String)?.lowercased() == t.lowercased() }?["id"] as? String
                        if pid == nil { pid = try await yt.createPlaylist(title: t, description: "", privacy: job.privacy == "private" ? "private" : "public") }
                    }
                    if let pid { try await yt.addToPlaylist(playlistId: pid, videoId: vid) }
                } catch {
                    let msg = error.localizedDescription
                    update(id) { $0.warnings.append("پلی‌لیست: \(msg)") }
                }
            }

            // 6. Captions
            for c in req.captions {
                do {
                    let data: Data
                    if let p = c.path { data = try Data(contentsOf: URL(fileURLWithPath: (p as NSString).expandingTildeInPath)) }
                    else { data = try await URLSession.shared.data(from: URL(string: c.url!)!).0 }
                    try await yt.addCaption(videoId: vid, language: c.language, name: c.name, data: data)
                } catch {
                    let msg = error.localizedDescription
                    update(id) { $0.warnings.append("زیرنویس \(c.language): \(msg)") }
                }
            }

            update(id) { $0.state = .done }
            notify("منتشر شد ✅", req.title)
        } catch {
            let msg = error.localizedDescription
            update(id) { $0.state = .failed; $0.error = msg }
            notify("آپلود ناموفق", "\(req.title): \(msg)")
        }
    }

    private func download(_ url: URL, ext: String) async throws -> URL {
        let (tmp, resp) = try await URLSession.shared.download(from: url)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 {
            throw AppError("دانلود ویدئو ناموفق (HTTP \(h.statusCode)). لینک باید مستقیم و معتبر باشد.")
        }
        let dest = tmpDir.appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    private func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: Hark setup text

    var harkSetupMessage: String {
        let url = mcpURL ?? "(اول تونل را روشن کنید)"
        return """
        یک سرور MCP به اسم HarkTube اضافه کن:
        آدرس: \(url)
        هدر: Authorization: Bearer \(apiKey)
        از این به بعد هر وقت گفتم ویدئویی را در یوتیوب منتشر کن، فایل را با get_presigned_url لینک کن و ابزار upload_video این سرور را با عنوان، توضیحات، تگ‌ها، دسته، وضعیت انتشار، زمان‌بندی، تامبنیل، پلی‌لیست، زیرنویس و فصل‌ها صدا بزن، بعد با get_upload_status تا انتشار پیگیری کن.
        """
    }
}
