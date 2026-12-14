import Foundation

struct ChannelAccount: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var thumbnail: String?
    var handle: String?
    var subscribers: String?
}

enum JobState: String, Codable {
    case queued, downloading, uploading, finishing, done, failed

    var label: String {
        switch self {
        case .queued: return "در صف"
        case .downloading: return "دریافت فایل"
        case .uploading: return "آپلود"
        case .finishing: return "تامبنیل و پلی‌لیست"
        case .done: return "منتشر شد"
        case .failed: return "ناموفق"
        }
    }
}

struct UploadJob: Codable, Identifiable {
    var id: String
    var createdAt: Date
    var title: String
    var channelId: String
    var channelTitle: String
    var state: JobState
    var progress: Double
    var videoId: String?
    var error: String?
    var warnings: [String]
    var source: String  // "hark", "api", "manual"
    var privacy: String
    var publishAt: String?
    var requestJSON: String

    var url: String? { videoId.map { "https://youtu.be/\($0)" } }

    func summary() -> [String: Any] {
        var d: [String: Any] = [
            "job_id": id, "state": state.rawValue, "progress": Int(progress * 100),
            "title": title, "privacy": privacy, "created_at": ISO8601DateFormatter().string(from: createdAt),
        ]
        if let videoId { d["video_id"] = videoId; d["url"] = "https://youtu.be/\(videoId)" }
        if let error { d["error"] = error }
        if !warnings.isEmpty { d["warnings"] = warnings }
        if let publishAt { d["publish_at"] = publishAt }
        return d
    }
}

struct Settings: Codable {
    var clientId: String = ""
    var port: UInt16 = 8765
    var defaultChannelId: String? = nil
    var tunnelMode: String = "quick"  // quick | named | off
    var publicHostname: String = ""
    var autoStart: Bool = true
    var defaultPrivacy: String = "private"
    var defaultCategory: String = "22"
    var defaultLanguage: String = "fa"
    var signature: String = ""
    var defaultTags: String = ""
    var notifySubscribers: Bool = true
    var requireApproval: Bool = false
    var maxConcurrent: Int = 1
}

struct CaptionSpec {
    var url: String?
    var path: String?
    var language: String
    var name: String
}

/// A fully parsed publish request, from Hark (MCP), the REST API or the manual form.
struct VideoRequest {
    var videoURL: String?
    var filePath: String?
    var title: String
    var description: String = ""
    var tags: [String] = []
    var categoryId: String?
    var privacy: String?
    var publishAt: String?
    var madeForKids: Bool = false
    var language: String?
    var audioLanguage: String?
    var thumbnailURL: String?
    var thumbnailPath: String?
    var playlistId: String?
    var playlistTitle: String?
    var captions: [CaptionSpec] = []
    var chapters: [(String, String)] = []
    var license: String = "youtube"
    var embeddable: Bool = true
    var publicStatsViewable: Bool = true
    var notifySubscribers: Bool?
    var syntheticMedia: Bool?
    var recordingDate: String?
    var location: [String: Any]?
    var localizations: [String: Any]?

    static func parse(_ a: [String: Any]) throws -> VideoRequest {
        func s(_ k: String) -> String? {
            if let v = a[k] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty { return v }
            if let v = a[k] as? NSNumber { return v.stringValue }
            return nil
        }
        func b(_ k: String) -> Bool? {
            if let v = a[k] as? Bool { return v }
            if let v = a[k] as? String { return ["true", "1", "yes", "بله"].contains(v.lowercased()) }
            return nil
        }
        guard let title = s("title") else { throw AppError("title الزامی است.") }
        var r = VideoRequest(title: title)
        r.videoURL = s("video_url")
        r.filePath = s("file_path")
        guard r.videoURL != nil || r.filePath != nil else { throw AppError("video_url (لینک مستقیم/presigned فایل ویدئو) الزامی است.") }
        r.description = s("description") ?? ""
        if let t = a["tags"] as? [Any] { r.tags = t.compactMap { "\($0)" } }
        else if let t = s("tags") { r.tags = t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        r.categoryId = s("category_id")
        r.privacy = s("privacy")?.lowercased()
        r.publishAt = s("publish_at")
        r.madeForKids = b("made_for_kids") ?? false
        r.language = s("language")
        r.audioLanguage = s("audio_language")
        r.thumbnailURL = s("thumbnail_url")
        r.thumbnailPath = s("thumbnail_path")
        r.playlistId = s("playlist_id")
        r.playlistTitle = s("playlist_title")
        if let caps = a["captions"] as? [[String: Any]] {
            r.captions = caps.compactMap { c in
                let u = c["url"] as? String
                let p = c["path"] as? String
                guard u != nil || p != nil else { return nil }
                let lang = (c["language"] as? String) ?? "fa"
                return CaptionSpec(url: u, path: p, language: lang, name: (c["name"] as? String) ?? "")
            }
        }
        if let ch = a["chapters"] as? [[String: Any]] {
            r.chapters = ch.compactMap { c in
                guard let t = c["time"] as? String ?? (c["time"] as? NSNumber).map({ VideoRequest.fmt($0.doubleValue) }),
                      let ti = c["title"] as? String else { return nil }
                return (t, ti)
            }
        }
        if let l = s("license") { r.license = l == "creativeCommon" ? "creativeCommon" : "youtube" }
        r.embeddable = b("embeddable") ?? true
        r.publicStatsViewable = b("public_stats_viewable") ?? true
        r.notifySubscribers = b("notify_subscribers")
        r.syntheticMedia = b("contains_synthetic_media")
        r.recordingDate = s("recording_date")
        r.location = a["location"] as? [String: Any]
        r.localizations = a["localizations"] as? [String: Any]
        return r
    }

    static func fmt(_ secs: Double) -> String {
        let t = Int(secs)
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func seconds(_ ts: String) -> Int? {
        let p = ts.split(separator: ":").compactMap { Int($0) }
        guard !p.isEmpty else { return nil }
        return p.reduce(0) { $0 * 60 + $1 }
    }
}
