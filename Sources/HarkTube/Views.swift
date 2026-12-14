import SwiftUI
import AppKit
import UniformTypeIdentifiers

let brand = Color(red: 0.94, green: 0.16, blue: 0.24)
let brand2 = Color(red: 0.55, green: 0.22, blue: 0.95)

enum Page: String, CaseIterable, Identifiable {
    case dashboard, hark, channels, upload, jobs, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dashboard: return "داشبورد"
        case .hark: return "اتصال به هارک"
        case .channels: return "کانال‌ها"
        case .upload: return "آپلود دستی"
        case .jobs: return "صف و تاریخچه"
        case .settings: return "تنظیمات"
        }
    }
    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2.fill"
        case .hark: return "link.circle.fill"
        case .channels: return "person.crop.rectangle.stack.fill"
        case .upload: return "square.and.arrow.up.fill"
        case .jobs: return "list.bullet.rectangle.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

func copy(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

struct RootView: View {
    @EnvironmentObject var state: AppState
    @State private var page: Page? = .dashboard

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9).fill(LinearGradient(colors: [brand, brand2], startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: "play.fill").foregroundColor(.white).font(.system(size: 14, weight: .bold))
                    }.frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("HarkTube").font(.headline)
                        Text("انتشار از هارک در یوتیوب").font(.caption2).foregroundColor(.secondary)
                    }
                }.padding(.horizontal, 14).padding(.top, 28).padding(.bottom, 12)
                List(Page.allCases, selection: $page) { p in
                    Label(p.title, systemImage: p.icon).tag(p).padding(.vertical, 3)
                }
                .listStyle(.sidebar)
                StatusFooter().padding(12)
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch page ?? .dashboard {
                    case .dashboard: DashboardView(page: $page)
                    case .hark: HarkView()
                    case .channels: ChannelsView()
                    case .upload: ManualUploadView()
                    case .jobs: JobsView()
                    case .settings: SettingsView()
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .alert("خطا", isPresented: Binding(get: { state.lastError != nil }, set: { if !$0 { state.lastError = nil } })) {
            Button("باشه", role: .cancel) {}
        } message: { Text(state.lastError ?? "") }
    }
}

struct StatusFooter: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Dot(on: state.serverRunning, text: state.serverRunning ? "سرور محلی روشن" : "سرور خاموش")
            Dot(on: state.tunnelURL != nil, text: "تونل: \(state.tunnelStatus)")
        }.font(.caption)
    }
}

struct Dot: View {
    var on: Bool
    var text: String
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(on ? Color.green : Color.orange).frame(width: 8, height: 8)
            Text(text).foregroundColor(.secondary).lineLimit(1)
        }
    }
}

struct Card<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 8) {
                    if let icon { Image(systemName: icon).foregroundStyle(LinearGradient(colors: [brand, brand2], startPoint: .leading, endPoint: .trailing)) }
                    Text(title).font(.headline)
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.06)))
    }
}

struct Header: View {
    var title: String
    var subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 26, weight: .bold))
            Text(subtitle).foregroundColor(.secondary)
        }
    }
}

struct Stat: View {
    var value: String
    var label: String
    var icon: String
    var color: Color
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundColor(color)
                .frame(width: 44, height: 44).background(color.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.title3.bold()).lineLimit(1)
                Text(label).font(.caption).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

// MARK: Dashboard

struct DashboardView: View {
    @EnvironmentObject var state: AppState
    @Binding var page: Page?

    var body: some View {
        Header(title: "سلام 👋", subtitle: "ویدئوهایی که در هارک ساخته می‌شوند، از اینجا مستقیم در کانال شما منتشر می‌شوند.")
        HStack(spacing: 14) {
            Stat(value: state.defaultChannel?.title ?? "—", label: "کانال فعال", icon: "play.rectangle.fill", color: brand)
            Stat(value: "\(state.uploadsToday) / ۱۰۰", label: "آپلود امروز (سهمیه)", icon: "gauge.with.dots.needle.67percent", color: .orange)
            Stat(value: state.tunnelURL != nil ? "آنلاین" : "آفلاین", label: "دسترسی هارک", icon: "antenna.radiowaves.left.and.right", color: state.tunnelURL != nil ? .green : .gray)
        }
        if state.defaultChannel == nil || state.tunnelURL == nil {
            Card(title: "راه‌اندازی", icon: "checklist") {
                Step(done: !state.settings.clientId.isEmpty && !state.clientSecret.isEmpty, text: "کلید گوگل (Client ID) را در تنظیمات وارد کنید") { page = .settings }
                Step(done: state.defaultChannel != nil, text: "کانال یوتیوب را متصل کنید") { page = .channels }
                Step(done: state.tunnelURL != nil, text: "تونل را روشن و پیام اتصال را در هارک بفرستید") { page = .hark }
            }
        }
        Card(title: "آخرین آپلودها", icon: "clock.fill") {
            if state.jobs.isEmpty {
                Text("هنوز ویدئویی منتشر نشده است.").foregroundColor(.secondary)
            } else {
                ForEach(state.jobs.prefix(5)) { j in JobRow(job: j) }
            }
        }
    }
}

struct Step: View {
    var done: Bool
    var text: String
    var action: () -> Void
    var body: some View {
        HStack {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundColor(done ? .green : .secondary)
            Text(text).strikethrough(done)
            Spacer()
            if !done { Button("برو", action: action) }
        }
    }
}

// MARK: Hark

struct HarkView: View {
    @EnvironmentObject var state: AppState
    @State private var showKey = false
    @State private var test: String?

    var body: some View {
        Header(title: "اتصال به هارک", subtitle: "هارک کانال شما را نمی‌بیند؛ فقط از طریق این اپ آپلود می‌کند.")
        Card(title: "۱. تونل امن", icon: "lock.shield.fill") {
            HStack {
                Dot(on: state.tunnelURL != nil, text: state.tunnelStatus)
                Spacer()
                if state.tunnelURL == nil {
                    Button("روشن کردن تونل") { state.startTunnel() }.buttonStyle(.borderedProminent).tint(brand)
                } else {
                    Button("خاموش") { state.stopTunnel() }
                }
            }
            if state.settings.tunnelMode == "quick" {
                Text("تونل سریع با هر بار اجرای اپ آدرس تازه می‌گیرد. برای آدرس ثابت در تنظیمات تونل Cloudflare ثابت بگذارید.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        Card(title: "۲. مشخصات سرور MCP", icon: "server.rack") {
            Field(label: "آدرس", value: state.mcpURL ?? "—")
            HStack {
                Text("کلید").foregroundColor(.secondary).frame(width: 60, alignment: .leading)
                Text(showKey ? state.apiKey : String(repeating: "•", count: 20)).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button(showKey ? "پنهان" : "نمایش") { showKey.toggle() }
                Button("کپی") { copy(state.apiKey) }
            }
            HStack {
                Button("کلید جدید") { state.regenerateKey() }
                Button("تست اتصال") { Task { await runTest() } }
                if let test { Text(test).font(.caption).foregroundColor(.secondary) }
            }
        }
        Card(title: "۳. این پیام را در هارک بفرستید", icon: "bubble.left.and.text.bubble.right.fill") {
            Text(state.harkSetupMessage).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            HStack {
                Button { copy(state.harkSetupMessage) } label: { Label("کپی پیام", systemImage: "doc.on.doc") }
                    .buttonStyle(.borderedProminent).tint(brand).disabled(state.mcpURL == nil)
                Button("باز کردن هارک") { NSWorkspace.shared.open(URL(string: "https://hark.com")!) }
            }
            Text("راه دوم (بدون MCP): هارک می‌تواند با connect_service کلید را برای همین آدرس ذخیره کند و به POST /api/upload درخواست بفرستد.")
                .font(.caption).foregroundColor(.secondary)
        }
    }

    func runTest() async {
        guard let u = state.mcpURL else { test = "تونل خاموش است"; return }
        var r = URLRequest(url: URL(string: u)!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(state.apiKey)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200 && String(data: d, encoding: .utf8)?.contains("upload_video") == true
            test = ok ? "✅ از اینترنت قابل دسترس است" : "❌ پاسخ نامعتبر"
        } catch { test = "❌ \(error.localizedDescription)" }
    }
}

struct Field: View {
    var label: String
    var value: String
    var body: some View {
        HStack {
            Text(label).foregroundColor(.secondary).frame(width: 60, alignment: .leading)
            Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("کپی") { copy(value) }.disabled(value == "—")
        }
    }
}

// MARK: Channels

struct ChannelsView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Header(title: "کانال‌ها", subtitle: "همهٔ ویدئوهای هارک در کانال پیش‌فرض منتشر می‌شوند.")
        Card {
            if state.channels.isEmpty {
                Text("هنوز کانالی متصل نشده.").foregroundColor(.secondary)
            }
            ForEach(state.channels) { c in
                HStack(spacing: 12) {
                    AsyncImage(url: URL(string: c.thumbnail ?? "")) { img in img.resizable() } placeholder: { Color.gray.opacity(0.2) }
                        .frame(width: 44, height: 44).clipShape(Circle())
                    VStack(alignment: .leading) {
                        Text(c.title).font(.headline)
                        Text([c.handle, c.subscribers.map { "\($0) مشترک" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    if state.settings.defaultChannelId == c.id {
                        Label("پیش‌فرض", systemImage: "star.fill").foregroundColor(.orange).font(.caption)
                    } else {
                        Button("پیش‌فرض کن") { state.settings.defaultChannelId = c.id }
                    }
                    Button(role: .destructive) { Task { await state.removeChannel(c.id) } } label: { Image(systemName: "trash") }
                }
                Divider()
            }
            HStack {
                Button {
                    Task { await state.addChannel() }
                } label: {
                    Label(state.signingIn ? "در انتظار ورود در مرورگر…" : "افزودن کانال یوتیوب", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent).tint(brand).disabled(state.signingIn)
                Button("به‌روزرسانی") { Task { await state.refreshChannelInfo() } }
            }
        }
    }
}

// MARK: Manual upload

struct ManualUploadView: View {
    @EnvironmentObject var state: AppState
    @State private var file: URL?
    @State private var thumb: URL?
    @State private var title = ""
    @State private var desc = ""
    @State private var tags = ""
    @State private var privacy = "private"
    @State private var category = "22"
    @State private var playlist = ""
    @State private var schedule = false
    @State private var date = Date().addingTimeInterval(3600)
    @State private var kids = false
    @State private var ai = false
    @State private var msg: String?

    static let categories: [(String, String)] = [
        ("1", "فیلم و انیمیشن"), ("2", "خودرو"), ("10", "موسیقی"), ("15", "حیوانات"), ("17", "ورزش"),
        ("19", "سفر"), ("20", "بازی"), ("22", "مردم و بلاگ"), ("23", "کمدی"), ("24", "سرگرمی"),
        ("25", "اخبار"), ("26", "آموزش مهارت و سبک"), ("27", "آموزش"), ("28", "علم و فناوری"), ("29", "غیرانتفاعی"),
    ]

    var body: some View {
        Header(title: "آپلود دستی", subtitle: "فایل را بکشید و رها کنید یا انتخاب کنید.")
        Card {
            ZStack {
                RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .foregroundColor(brand.opacity(0.5))
                VStack(spacing: 6) {
                    Image(systemName: file == nil ? "film.stack" : "checkmark.seal.fill").font(.largeTitle).foregroundColor(brand)
                    Text(file?.lastPathComponent ?? "ویدئو را اینجا رها کنید")
                    Button("انتخاب فایل…") { pick([.movie, .video, .mpeg4Movie, .quickTimeMovie]) { file = $0 } }
                }
            }
            .frame(height: 140)
            .onDrop(of: [.fileURL], isTargeted: nil) { items in
                _ = items.first?.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { file = u; if title.isEmpty { title = u.deletingPathExtension().lastPathComponent } } } }
                return true
            }
            TextField("عنوان (حداکثر ۱۰۰ کاراکتر)", text: $title).textFieldStyle(.roundedBorder)
            Text("\(title.count)/100").font(.caption2).foregroundColor(title.count > 100 ? .red : .secondary)
            Text("توضیحات").font(.caption).foregroundColor(.secondary)
            TextEditor(text: $desc).frame(height: 110).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            TextField("تگ‌ها (با کاما جدا کنید)", text: $tags).textFieldStyle(.roundedBorder)
            HStack {
                Picker("دسته", selection: $category) { ForEach(Self.categories, id: \.0) { Text($0.1).tag($0.0) } }
                Picker("وضعیت", selection: $privacy) {
                    Text("خصوصی").tag("private"); Text("فهرست‌نشده").tag("unlisted"); Text("عمومی").tag("public")
                }.disabled(schedule)
            }
            HStack {
                Toggle("زمان‌بندی انتشار", isOn: $schedule)
                if schedule { DatePicker("", selection: $date, in: Date()...).labelsHidden() }
            }
            TextField("پلی‌لیست (اسم؛ اگر نباشد ساخته می‌شود)", text: $playlist).textFieldStyle(.roundedBorder)
            HStack {
                Button("تامبنیل…") { pick([.jpeg, .png]) { thumb = $0 } }
                Text(thumb?.lastPathComponent ?? "انتخاب نشده").font(.caption).foregroundColor(.secondary)
            }
            Toggle("ساخته‌شده برای کودکان", isOn: $kids)
            Toggle("محتوای واقع‌نمای ساخته‌شده با هوش مصنوعی", isOn: $ai)
            HStack {
                Button { submit() } label: { Label("انتشار در یوتیوب", systemImage: "paperplane.fill") }
                    .buttonStyle(.borderedProminent).tint(brand).controlSize(.large)
                    .disabled(file == nil || title.isEmpty || state.defaultChannel == nil)
                if let msg { Text(msg).font(.caption).foregroundColor(.secondary) }
            }
        }
    }

    func pick(_ types: [UTType], _ done: @escaping (URL) -> Void) {
        let p = NSOpenPanel()
        p.allowedContentTypes = types
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { done(u) }
    }

    func submit() {
        guard let file else { return }
        var a: [String: Any] = [
            "file_path": file.path, "title": title, "description": desc,
            "tags": tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
            "category_id": category, "privacy": schedule ? "private" : privacy,
            "made_for_kids": kids, "contains_synthetic_media": ai,
        ]
        if schedule {
            let f = ISO8601DateFormatter()
            a["publish_at"] = f.string(from: date)
        }
        if !playlist.isEmpty { a["playlist_title"] = playlist }
        if let thumb { a["thumbnail_path"] = thumb.path }
        do {
            _ = try state.enqueue(a, source: "manual")
            msg = "به صف اضافه شد ✅"
            self.file = nil; title = ""; desc = ""; tags = ""; thumb = nil
        } catch { msg = error.localizedDescription }
    }
}

// MARK: Jobs

struct JobsView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Header(title: "صف و تاریخچه", subtitle: "همهٔ درخواست‌های هارک، API و آپلودهای دستی.")
        Card {
            if state.jobs.isEmpty { Text("خالی است.").foregroundColor(.secondary) }
            ForEach(state.jobs) { j in
                JobRow(job: j, full: true)
                Divider()
            }
        }
    }
}

struct JobRow: View {
    @EnvironmentObject var state: AppState
    var job: UploadJob
    var full = false

    var color: Color {
        switch job.state {
        case .done: return .green
        case .failed: return .red
        case .queued: return .gray
        default: return brand
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: job.source == "hark" ? "sparkles" : job.source == "manual" ? "hand.raised.fill" : "chevron.left.forwardslash.chevron.right")
                    .foregroundColor(.secondary)
                Text(job.title).font(.body.weight(.medium)).lineLimit(1)
                Spacer()
                Text(state.pendingApproval.contains(job.id) ? "منتظر تأیید" : job.state.label)
                    .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(color.opacity(0.15))).foregroundColor(color)
            }
            if [.uploading, .downloading, .finishing].contains(job.state) {
                ProgressView(value: job.progress).tint(brand)
            }
            if let e = job.error { Text(e).font(.caption).foregroundColor(.red) }
            ForEach(job.warnings, id: \.self) { w in Text("⚠️ " + w).font(.caption).foregroundColor(.orange) }
            if full || job.url != nil || state.pendingApproval.contains(job.id) {
                HStack(spacing: 10) {
                    Text(job.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundColor(.secondary)
                    if let p = job.publishAt { Text("زمان‌بندی: \(p)").font(.caption2).foregroundColor(.secondary) }
                    Spacer()
                    if state.pendingApproval.contains(job.id) {
                        Button("تأیید") { state.approve(job.id) }.tint(.green)
                        Button("رد") { state.cancelPending(job.id) }
                    }
                    if let u = job.url {
                        Button("باز کردن") { NSWorkspace.shared.open(URL(string: u)!) }
                        Button("کپی لینک") { copy(u) }
                        Button("استودیو") { NSWorkspace.shared.open(URL(string: "https://studio.youtube.com/video/\(job.videoId!)/edit")!) }
                    }
                    if job.state == .failed { Button("تلاش دوباره") { state.retry(job) } }
                    if full && [.done, .failed].contains(job.state) {
                        Button { state.removeJob(job.id) } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                    }
                }.controlSize(.small)
            }
        }.padding(.vertical, 4)
    }
}

// MARK: Settings

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @State private var secret = ""
    @State private var cfToken = ""
    @State private var port = ""
    @State private var launch = false

    var body: some View {
        Header(title: "تنظیمات", subtitle: "همهٔ کلیدها در Keychain مک ذخیره می‌شوند.")
        Card(title: "کلید API گوگل (یک بار)", icon: "key.fill") {
            Text("در Google Cloud Console یک پروژه بسازید، YouTube Data API v3 را فعال کنید، صفحهٔ OAuth consent را بسازید (ایمیل خودتان را Test user بگذارید یا Publish کنید) و یک OAuth client از نوع Desktop app بسازید.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Button("YouTube API") { NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/library/youtube.googleapis.com")!) }
                Button("ساخت OAuth Client") { NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/credentials/oauthclient")!) }
            }
            TextField("Client ID", text: $state.settings.clientId).textFieldStyle(.roundedBorder)
            HStack {
                SecureField(state.clientSecret.isEmpty ? "Client Secret" : "Client Secret (ذخیره شده)", text: $secret).textFieldStyle(.roundedBorder)
                Button("ذخیره") { state.setClientSecret(secret.trimmingCharacters(in: .whitespaces)); secret = "" }.disabled(secret.isEmpty)
            }
        }
        Card(title: "پیش‌فرض‌های انتشار", icon: "slider.horizontal.3") {
            Picker("وضعیت پیش‌فرض", selection: $state.settings.defaultPrivacy) {
                Text("خصوصی").tag("private"); Text("فهرست‌نشده").tag("unlisted"); Text("عمومی").tag("public")
            }
            Picker("دستهٔ پیش‌فرض", selection: $state.settings.defaultCategory) {
                ForEach(ManualUploadView.categories, id: \.0) { Text($0.1).tag($0.0) }
            }
            TextField("زبان پیش‌فرض (fa, en…)", text: $state.settings.defaultLanguage).textFieldStyle(.roundedBorder)
            TextField("تگ‌های ثابت (با کاما)", text: $state.settings.defaultTags).textFieldStyle(.roundedBorder)
            Text("امضای انتهای توضیحات").font(.caption).foregroundColor(.secondary)
            TextEditor(text: $state.settings.signature).frame(height: 60).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            Toggle("اطلاع‌رسانی به مشترکان", isOn: $state.settings.notifySubscribers)
            Toggle("هر آپلود هارک قبل از شروع تأیید من را بخواهد", isOn: $state.settings.requireApproval)
            Stepper("آپلود هم‌زمان: \(state.settings.maxConcurrent)", value: $state.settings.maxConcurrent, in: 1...4)
        }
        Card(title: "تونل و شبکه", icon: "network") {
            Picker("نوع تونل", selection: $state.settings.tunnelMode) {
                Text("سریع (رایگان، آدرس متغیر)").tag("quick")
                Text("ثابت (Cloudflare Tunnel)").tag("named")
                Text("خاموش").tag("off")
            }
            if state.settings.tunnelMode == "named" {
                TextField("دامنهٔ عمومی (مثلاً tube.example.com)", text: $state.settings.publicHostname).textFieldStyle(.roundedBorder)
                HStack {
                    SecureField("توکن تونل Cloudflare", text: $cfToken).textFieldStyle(.roundedBorder)
                    Button("ذخیره") { Keychain.set(cfToken.trimmingCharacters(in: .whitespaces), for: "cf_tunnel_token"); cfToken = "" }.disabled(cfToken.isEmpty)
                }
                Text("در داشبورد Cloudflare › Zero Trust › Tunnels یک تونل بسازید و Public hostname را به http://127.0.0.1:\(state.settings.port) وصل کنید.")
                    .font(.caption).foregroundColor(.secondary)
            }
            HStack {
                TextField("پورت محلی", text: $port).textFieldStyle(.roundedBorder).frame(width: 120)
                Button("اعمال و راه‌اندازی دوباره") {
                    if let p = UInt16(port) { state.settings.port = p }
                    Task { state.stopTunnel(); await state.startServer(); if state.settings.tunnelMode != "off" { state.startTunnel() } }
                }
            }
            if let e = state.serverError { Text(e).font(.caption).foregroundColor(.red) }
            Toggle("روشن شدن خودکار تونل", isOn: $state.settings.autoStart)
            Toggle("اجرا هنگام ورود به مک", isOn: $launch).onChange(of: launch) { v in state.setLaunchAtLogin(v) }
        }
        .onAppear { port = "\(state.settings.port)"; launch = state.launchAtLogin }
    }
}
