import Foundation

/// MCP (Streamable HTTP, JSON responses) + a small REST API, both behind the API key.
@MainActor
final class MCPHandler {
    unowned let state: AppState
    init(state: AppState) { self.state = state }

    static let version = "1.0.0"

    func authorized(_ r: HTTPRequest) -> Bool {
        let key = state.apiKey
        if let a = r.headers["authorization"], a == "Bearer \(key)" { return true }
        if r.headers["x-api-key"] == key { return true }
        if r.query["key"] == key { return true }
        return false
    }

    nonisolated func handle(_ r: HTTPRequest) async -> HTTPResponse {
        await route(r)
    }

    private func route(_ r: HTTPRequest) async -> HTTPResponse {
        if r.path == "/" || r.path == "/health" {
            return .json(["ok": true, "app": "HarkTube", "version": MCPHandler.version,
                          "channel_connected": state.defaultChannel != nil])
        }
        guard authorized(r) else {
            return .json(["error": "unauthorized — Authorization: Bearer <key> لازم است"], status: 401,
                         extra: ["WWW-Authenticate": "Bearer"])
        }
        switch (r.method, r.path) {
        case ("POST", "/mcp"):
            return await mcp(r)
        case ("GET", "/mcp"), ("DELETE", "/mcp"):
            return .text("", status: 405)
        case ("POST", "/api/upload"):
            let args = (try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]) ?? [:]
            let res = await callTool("upload_video", args)
            return .json(res.0, status: res.1 ? 400 : 200)
        case ("GET", "/api/jobs"):
            return .json(["jobs": state.jobs.prefix(50).map { $0.summary() }])
        default:
            if r.method == "GET", r.path.hasPrefix("/api/jobs/") {
                let id = String(r.path.dropFirst("/api/jobs/".count))
                if let j = state.job(id) { return .json(j.summary()) }
                return .json(["error": "job not found"], status: 404)
            }
            return .json(["error": "not found"], status: 404)
        }
    }

    // MARK: JSON-RPC

    private func mcp(_ r: HTTPRequest) async -> HTTPResponse {
        guard let obj = try? JSONSerialization.jsonObject(with: r.body) else {
            return .json(rpcError(nil, -32700, "Parse error"), status: 400)
        }
        if let batch = obj as? [[String: Any]] {
            var out: [[String: Any]] = []
            for m in batch { if let res = await rpc(m) { out.append(res) } }
            return out.isEmpty ? HTTPResponse(status: 202) : .jsonArray(out)
        }
        guard let m = obj as? [String: Any] else { return .json(rpcError(nil, -32600, "Invalid Request"), status: 400) }
        let isInit = (m["method"] as? String) == "initialize"
        guard let res = await rpc(m) else { return HTTPResponse(status: 202) }
        return .json(res, extra: isInit ? ["Mcp-Session-Id": UUID().uuidString] : [:])
    }

    private func rpcError(_ id: Any?, _ code: Int, _ msg: String) -> [String: Any] {
        let e: [String: Any] = ["code": code, "message": msg]
        return ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": e]
    }

    private func rpc(_ m: [String: Any]) async -> [String: Any]? {
        let id = m["id"]
        let method = m["method"] as? String ?? ""
        let params = m["params"] as? [String: Any] ?? [:]
        if id == nil { return nil }  // notification
        func ok(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id!, "result": result] }
        switch method {
        case "initialize":
            return ok([
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "HarkTube", "version": MCPHandler.version],
                "instructions": MCPHandler.instructions,
            ])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": MCPHandler.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let (res, isErr) = await callTool(name, args)
            let text = String(data: (try? JSONSerialization.data(withJSONObject: res, options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data(), encoding: .utf8) ?? "{}"
            return ok(["content": [["type": "text", "text": text]], "structuredContent": res, "isError": isErr])
        case "resources/list": return ok(["resources": [Any]()])
        case "prompts/list": return ok(["prompts": [Any]()])
        default:
            return rpcError(id, -32601, "Method not found: \(method)")
        }
    }

    // MARK: Tools

    func callTool(_ name: String, _ a: [String: Any]) async -> ([String: Any], Bool) {
        do {
            switch name {
            case "upload_video":
                let job = try state.enqueue(a, source: "hark")
                var r = job.summary()
                r["message"] = state.pendingApproval.contains(job.id)
                    ? "در صف تأیید صاحب کانال قرار گرفت. وضعیت را با get_upload_status بپرس."
                    : "آپلود شروع شد. وضعیت را هر ۳۰ ثانیه با get_upload_status بپرس تا state=done شود."
                return (r, false)
            case "get_upload_status":
                guard let id = a["job_id"] as? String, let j = state.job(id) else { throw AppError("job_id نامعتبر است.") }
                var r = j.summary()
                if let vid = j.videoId, j.state == .done {
                    if let st = try? await state.api(j.channelId).videoStatus(vid) { r["youtube"] = st }
                }
                return (r, false)
            case "list_uploads":
                let n = (a["limit"] as? Int) ?? 10
                return (["uploads": state.jobs.prefix(max(1, min(50, n))).map { $0.summary() }], false)
            case "list_playlists":
                guard let ch = state.defaultChannel else { throw AppError("کانالی متصل نیست.") }
                return (["playlists": try await state.api(ch.id).listPlaylists()], false)
            case "create_playlist":
                guard let ch = state.defaultChannel else { throw AppError("کانالی متصل نیست.") }
                guard let t = a["title"] as? String else { throw AppError("title لازم است.") }
                let id = try await state.api(ch.id).createPlaylist(title: t, description: a["description"] as? String ?? "",
                                                                    privacy: a["privacy"] as? String ?? "public")
                return (["playlist_id": id, "title": t], false)
            case "list_categories":
                guard let ch = state.defaultChannel else { throw AppError("کانالی متصل نیست.") }
                let region = (a["region_code"] as? String) ?? "US"
                return (["categories": try await state.api(ch.id).categories(region: region)], false)
            case "set_thumbnail":
                guard let ch = state.defaultChannel else { throw AppError("کانالی متصل نیست.") }
                guard let vid = a["video_id"] as? String, let u = a["thumbnail_url"] as? String, let url = URL(string: u) else {
                    throw AppError("video_id و thumbnail_url لازم است.")
                }
                let (d, resp) = try await URLSession.shared.data(from: url)
                let mime = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "image/jpeg"
                try await state.api(ch.id).setThumbnail(videoId: vid, data: d, mime: mime.hasPrefix("image/") ? mime : "image/jpeg")
                return (["ok": true, "video_id": vid], false)
            case "add_to_playlist":
                guard let ch = state.defaultChannel else { throw AppError("کانالی متصل نیست.") }
                guard let vid = a["video_id"] as? String, let pid = a["playlist_id"] as? String else { throw AppError("video_id و playlist_id لازم است.") }
                try await state.api(ch.id).addToPlaylist(playlistId: pid, videoId: vid)
                return (["ok": true], false)
            case "add_caption":
                guard let ch = state.defaultChannel else { throw AppError("کانالی متصل نیست.") }
                guard let vid = a["video_id"] as? String, let u = a["caption_url"] as? String, let url = URL(string: u) else {
                    throw AppError("video_id و caption_url لازم است.")
                }
                let d = try await URLSession.shared.data(from: url).0
                try await state.api(ch.id).addCaption(videoId: vid, language: a["language"] as? String ?? "fa",
                                                      name: a["name"] as? String ?? "", data: d)
                return (["ok": true], false)
            case "update_video":
                guard let ch = state.defaultChannel else { throw AppError("کانالی متصل نیست.") }
                guard let vid = a["video_id"] as? String else { throw AppError("video_id لازم است.") }
                var snippet: [String: Any] = [:]
                var status: [String: Any] = [:]
                if let t = a["title"] as? String { snippet["title"] = t }
                if let d = a["description"] as? String { snippet["description"] = d }
                if let t = a["tags"] as? [String] { snippet["tags"] = t }
                if let c = a["category_id"] as? String { snippet["categoryId"] = c }
                if let p = a["privacy"] as? String { status["privacyStatus"] = p }
                if let p = a["publish_at"] as? String { status["publishAt"] = p; status["privacyStatus"] = "private" }
                var body: [String: Any] = ["id": vid]
                var parts: [String] = []
                if !snippet.isEmpty {
                    // snippet update requires title + categoryId; fetch current values
                    let cur = try await state.api(ch.id).getJSON("https://www.googleapis.com/youtube/v3/videos?part=snippet&id=\(vid)")
                    var s = ((cur["items"] as? [[String: Any]])?.first?["snippet"] as? [String: Any]) ?? [:]
                    for (k, v) in snippet { s[k] = v }
                    s.removeValue(forKey: "thumbnails"); s.removeValue(forKey: "localized")
                    body["snippet"] = s; parts.append("snippet")
                }
                if !status.isEmpty { body["status"] = status; parts.append("status") }
                guard !parts.isEmpty else { throw AppError("چیزی برای تغییر داده نشد.") }
                try await state.api(ch.id).updateVideo(body, parts: parts.joined(separator: ","))
                return (["ok": true, "video_id": vid], false)
            default:
                throw AppError("ابزار ناشناخته: \(name)")
            }
        } catch {
            return (["error": error.localizedDescription], true)
        }
    }

    static let instructions = """
    HarkTube publishes videos to a YouTube channel that its owner connected inside the HarkTube Mac app. \
    The channel is configured in the app; you never need channel credentials. \
    To publish: make the video file reachable by a direct HTTPS link (e.g. a presigned URL), then call upload_video \
    with full metadata. It returns a job_id immediately; poll get_upload_status every ~30s until state is done or failed, \
    then give the user the url. Use privacy=private + publish_at (ISO 8601 UTC) to schedule. Daily API quota is limited \
    (~100 uploads/day per Google project).
    """

    static var tools: [[String: Any]] {
        let d = Data(toolsJSON.utf8)
        return (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
    }

    static let toolsJSON = #"""
[
 {
  "name": "upload_video",
  "title": "Publish a video to YouTube",
  "description": "Queue a video for upload to the connected YouTube channel with all metadata. Returns job_id at once; the upload runs in the background. Poll get_upload_status.",
  "inputSchema": {
   "type": "object",
   "required": [
    "video_url",
    "title"
   ],
   "properties": {
    "video_url": {
     "type": "string",
     "description": "Direct HTTPS link to the video file (presigned URL). mp4/mov/webm etc."
    },
    "title": {
     "type": "string",
     "description": "Max 100 characters, no < or >."
    },
    "description": {
     "type": "string",
     "description": "Max 5000 bytes. Hashtags allowed."
    },
    "tags": {
     "type": "array",
     "items": {
      "type": "string"
     },
     "description": "Keywords, total under 500 characters."
    },
    "category_id": {
     "type": "string",
     "description": "YouTube category id: 1 Film, 2 Autos, 10 Music, 15 Pets, 17 Sports, 19 Travel, 20 Gaming, 22 People & Blogs, 23 Comedy, 24 Entertainment, 25 News, 26 Howto & Style, 27 Education, 28 Science & Tech, 29 Nonprofits."
    },
    "privacy": {
     "type": "string",
     "enum": [
      "public",
      "unlisted",
      "private"
     ]
    },
    "publish_at": {
     "type": "string",
     "description": "Scheduled publish time, ISO 8601 UTC (e.g. 2026-12-20T15:30:00Z). Video stays private until then."
    },
    "made_for_kids": {
     "type": "boolean",
     "description": "COPPA declaration. Default false."
    },
    "contains_synthetic_media": {
     "type": "boolean",
     "description": "True if it has realistic AI-generated or altered content."
    },
    "language": {
     "type": "string",
     "description": "Title/description language, BCP-47 (fa, en, ar...)."
    },
    "audio_language": {
     "type": "string",
     "description": "Spoken language, BCP-47."
    },
    "thumbnail_url": {
     "type": "string",
     "description": "Direct link to JPG/PNG, 1280x720, under 2 MB."
    },
    "playlist_id": {
     "type": "string"
    },
    "playlist_title": {
     "type": "string",
     "description": "Add to this playlist by name; created if missing."
    },
    "captions": {
     "type": "array",
     "description": "Subtitle files (SRT/VTT).",
     "items": {
      "type": "object",
      "required": [
       "url",
       "language"
      ],
      "properties": {
       "url": {
        "type": "string"
       },
       "language": {
        "type": "string"
       },
       "name": {
        "type": "string"
       }
      }
     }
    },
    "chapters": {
     "type": "array",
     "description": "Chapters added to the description. First at 0:00, at least 3, each 10s+.",
     "items": {
      "type": "object",
      "required": [
       "time",
       "title"
      ],
      "properties": {
       "time": {
        "type": "string",
        "description": "m:ss or h:mm:ss"
       },
       "title": {
        "type": "string"
       }
      }
     }
    },
    "license": {
     "type": "string",
     "enum": [
      "youtube",
      "creativeCommon"
     ]
    },
    "embeddable": {
     "type": "boolean"
    },
    "public_stats_viewable": {
     "type": "boolean"
    },
    "notify_subscribers": {
     "type": "boolean"
    },
    "recording_date": {
     "type": "string",
     "description": "YYYY-MM-DD"
    },
    "localizations": {
     "type": "object",
     "description": "Translated metadata, e.g. {\"en\": {\"title\": \"...\", \"description\": \"...\"}}"
    }
   }
  }
 },
 {
  "name": "get_upload_status",
  "description": "Status of an upload job: queued, downloading, uploading (progress %), finishing, done (with url), failed (with error).",
  "inputSchema": {
   "type": "object",
   "required": [
    "job_id"
   ],
   "properties": {
    "job_id": {
     "type": "string"
    }
   }
  }
 },
 {
  "name": "list_uploads",
  "description": "Recent upload jobs, newest first.",
  "inputSchema": {
   "type": "object",
   "properties": {
    "limit": {
     "type": "integer"
    }
   }
  }
 },
 {
  "name": "list_playlists",
  "description": "Playlists on the connected channel.",
  "inputSchema": {
   "type": "object",
   "properties": {}
  }
 },
 {
  "name": "create_playlist",
  "description": "Create a playlist.",
  "inputSchema": {
   "type": "object",
   "required": [
    "title"
   ],
   "properties": {
    "title": {
     "type": "string"
    },
    "description": {
     "type": "string"
    },
    "privacy": {
     "type": "string",
     "enum": [
      "public",
      "unlisted",
      "private"
     ]
    }
   }
  }
 },
 {
  "name": "list_categories",
  "description": "Assignable YouTube video categories for a region.",
  "inputSchema": {
   "type": "object",
   "properties": {
    "region_code": {
     "type": "string",
     "description": "ISO country code, default US"
    }
   }
  }
 },
 {
  "name": "set_thumbnail",
  "description": "Set a custom thumbnail on an uploaded video.",
  "inputSchema": {
   "type": "object",
   "required": [
    "video_id",
    "thumbnail_url"
   ],
   "properties": {
    "video_id": {
     "type": "string"
    },
    "thumbnail_url": {
     "type": "string"
    }
   }
  }
 },
 {
  "name": "add_to_playlist",
  "description": "Add an uploaded video to a playlist.",
  "inputSchema": {
   "type": "object",
   "required": [
    "video_id",
    "playlist_id"
   ],
   "properties": {
    "video_id": {
     "type": "string"
    },
    "playlist_id": {
     "type": "string"
    }
   }
  }
 },
 {
  "name": "add_caption",
  "description": "Upload a subtitle file (SRT/VTT) to a video.",
  "inputSchema": {
   "type": "object",
   "required": [
    "video_id",
    "caption_url",
    "language"
   ],
   "properties": {
    "video_id": {
     "type": "string"
    },
    "caption_url": {
     "type": "string"
    },
    "language": {
     "type": "string"
    },
    "name": {
     "type": "string"
    }
   }
  }
 },
 {
  "name": "update_video",
  "description": "Change title, description, tags, category, privacy or schedule of an uploaded video.",
  "inputSchema": {
   "type": "object",
   "required": [
    "video_id"
   ],
   "properties": {
    "video_id": {
     "type": "string"
    },
    "title": {
     "type": "string"
    },
    "description": {
     "type": "string"
    },
    "tags": {
     "type": "array",
     "items": {
      "type": "string"
     }
    },
    "category_id": {
     "type": "string"
    },
    "privacy": {
     "type": "string",
     "enum": [
      "public",
      "unlisted",
      "private"
     ]
    },
    "publish_at": {
     "type": "string"
    }
   }
  }
 }
]
"""#
}
