import Foundation

/// YouTube Data API v3 client for one channel.
final class YouTubeAPI {
    let tokenProvider: (Bool) async throws -> String  // force refresh flag

    init(tokenProvider: @escaping (Bool) async throws -> String) {
        self.tokenProvider = tokenProvider
    }

    static func errorMessage(_ d: Data, status: Int) -> String {
        if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let e = j["error"] as? [String: Any] {
            var m = (e["message"] as? String) ?? "HTTP \(status)"
            if let errs = e["errors"] as? [[String: Any]], let r = errs.first?["reason"] as? String {
                m += " (\(r))"
                if r == "quotaExceeded" || r == "uploadLimitExceeded" { m += " — سهمیهٔ روزانهٔ API تمام شده است." }
            }
            return m
        }
        return "HTTP \(status)"
    }

    @discardableResult
    func call(_ method: String, _ url: String, json: Any? = nil, body: Data? = nil, contentType: String? = nil,
              headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            let token = try await tokenProvider(attempt > 0)
            var r = URLRequest(url: URL(string: url)!)
            r.httpMethod = method
            r.timeoutInterval = 120
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let json {
                r.httpBody = try JSONSerialization.data(withJSONObject: json)
                r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            } else if let body {
                r.httpBody = body
                if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            }
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            let (d, resp) = try await URLSession.shared.data(for: r)
            let http = resp as! HTTPURLResponse
            if http.statusCode == 401 && attempt == 0 { attempt += 1; continue }
            if http.statusCode >= 400 { throw AppError(YouTubeAPI.errorMessage(d, status: http.statusCode)) }
            return (d, http)
        }
    }

    func getJSON(_ url: String) async throws -> [String: Any] {
        let (d, _) = try await call("GET", url)
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? s
    }

    // MARK: Channel

    func myChannel() async throws -> ChannelAccount {
        let j = try await getJSON("https://www.googleapis.com/youtube/v3/channels?part=snippet,statistics&mine=true")
        guard let item = (j["items"] as? [[String: Any]])?.first, let id = item["id"] as? String else {
            throw AppError("این حساب گوگل کانال یوتیوب ندارد.")
        }
        let sn = item["snippet"] as? [String: Any] ?? [:]
        let thumbs = sn["thumbnails"] as? [String: Any]
        let thumb = ((thumbs?["default"] as? [String: Any])?["url"] as? String)
        let subs = (item["statistics"] as? [String: Any])?["subscriberCount"] as? String
        return ChannelAccount(id: id, title: sn["title"] as? String ?? id, thumbnail: thumb,
                              handle: sn["customUrl"] as? String, subscribers: subs)
    }

    // MARK: Video upload (resumable, chunked)

    func uploadVideo(file: URL, metadata: [String: Any], parts: String, notify: Bool,
                     progress: @escaping (Double) -> Void) async throws -> [String: Any] {
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw AppError("فایل ویدئو خالی است.") }
        let initURL = "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=\(parts)&notifySubscribers=\(notify)"
        let (_, resp) = try await call("POST", initURL, json: metadata, headers: [
            "X-Upload-Content-Length": "\(size)",
            "X-Upload-Content-Type": "video/*",
        ])
        guard let loc = resp.value(forHTTPHeaderField: "Location"), let session = URL(string: loc) else {
            throw AppError("یوتیوب آدرس آپلود را برنگرداند.")
        }
        let fh = try FileHandle(forReadingFrom: file)
        defer { try? fh.close() }
        let chunk: Int64 = 32 * 256 * 1024 * 4  // 32 MB
        var offset: Int64 = 0
        var failures = 0
        while true {
            do {
                if offset >= size {
                    // query final state
                    if let done = try await queryStatus(session, size: size, offset: &offset) { return done }
                    continue
                }
                let len = min(chunk, size - offset)
                try fh.seek(toOffset: UInt64(offset))
                let data = fh.readData(ofLength: Int(len))
                var r = URLRequest(url: session)
                r.httpMethod = "PUT"
                r.timeoutInterval = 600
                r.setValue("bytes \(offset)-\(offset + Int64(data.count) - 1)/\(size)", forHTTPHeaderField: "Content-Range")
                r.setValue("Bearer \(try await tokenProvider(false))", forHTTPHeaderField: "Authorization")
                let (d, rr) = try await URLSession.shared.upload(for: r, from: data)
                let code = (rr as! HTTPURLResponse).statusCode
                if code == 200 || code == 201 {
                    progress(1)
                    return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
                } else if code == 308 {
                    offset = YouTubeAPI.nextOffset((rr as! HTTPURLResponse).value(forHTTPHeaderField: "Range"))
                    progress(Double(offset) / Double(size))
                    failures = 0
                } else if [500, 502, 503, 504, 408, 429].contains(code) {
                    throw URLError(.networkConnectionLost)
                } else {
                    throw AppError(YouTubeAPI.errorMessage(d, status: code))
                }
            } catch let e as AppError {
                throw e
            } catch {
                failures += 1
                if failures > 10 { throw AppError("آپلود بعد از چند تلاش قطع شد: \(error.localizedDescription)") }
                try await Task.sleep(nanoseconds: UInt64(min(60, 1 << failures)) * 1_000_000_000)
                if let done = try? await queryStatus(session, size: size, offset: &offset) { return done }
            }
        }
    }

    private func queryStatus(_ session: URL, size: Int64, offset: inout Int64) async throws -> [String: Any]? {
        var r = URLRequest(url: session)
        r.httpMethod = "PUT"
        r.setValue("bytes */\(size)", forHTTPHeaderField: "Content-Range")
        r.setValue("0", forHTTPHeaderField: "Content-Length")
        r.setValue("Bearer \(try await tokenProvider(false))", forHTTPHeaderField: "Authorization")
        let (d, rr) = try await URLSession.shared.upload(for: r, from: Data())
        let http = rr as! HTTPURLResponse
        if http.statusCode == 200 || http.statusCode == 201 {
            return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        }
        if http.statusCode == 308 {
            offset = YouTubeAPI.nextOffset(http.value(forHTTPHeaderField: "Range"))
            return nil
        }
        throw AppError(YouTubeAPI.errorMessage(d, status: http.statusCode))
    }

    static func nextOffset(_ range: String?) -> Int64 {
        guard let range, let last = range.split(separator: "-").last, let n = Int64(last) else { return 0 }
        return n + 1
    }

    // MARK: Extras

    func setThumbnail(videoId: String, data: Data, mime: String) async throws {
        try await call("POST", "https://www.googleapis.com/upload/youtube/v3/thumbnails/set?videoId=\(videoId)",
                       body: data, contentType: mime)
    }

    func addCaption(videoId: String, language: String, name: String, data: Data) async throws {
        let boundary = "harktube-\(UUID().uuidString)"
        let sn: [String: Any] = ["videoId": videoId, "language": language, "name": name, "isDraft": false]
        let meta: [String: Any] = ["snippet": sn]
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(try JSONSerialization.data(withJSONObject: meta))
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        try await call("POST", "https://www.googleapis.com/upload/youtube/v3/captions?part=snippet&uploadType=multipart",
                       body: body, contentType: "multipart/related; boundary=\(boundary)")
    }

    func listPlaylists() async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        var page: String? = nil
        repeat {
            var u = "https://www.googleapis.com/youtube/v3/playlists?part=snippet,status,contentDetails&mine=true&maxResults=50"
            if let page { u += "&pageToken=\(page)" }
            let j = try await getJSON(u)
            for it in (j["items"] as? [[String: Any]]) ?? [] {
                let sn = it["snippet"] as? [String: Any] ?? [:]
                out.append([
                    "id": it["id"] as? String ?? "",
                    "title": sn["title"] as? String ?? "",
                    "privacy": (it["status"] as? [String: Any])?["privacyStatus"] as? String ?? "",
                    "items": (it["contentDetails"] as? [String: Any])?["itemCount"] as? Int ?? 0,
                ])
            }
            page = j["nextPageToken"] as? String
        } while page != nil && out.count < 500
        return out
    }

    func createPlaylist(title: String, description: String, privacy: String) async throws -> String {
        let (d, _) = try await call("POST", "https://www.googleapis.com/youtube/v3/playlists?part=snippet,status", json: [
            "snippet": ["title": title, "description": description],
            "status": ["privacyStatus": privacy],
        ])
        let j = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        guard let id = j["id"] as? String else { throw AppError("ساخت پلی‌لیست ناموفق بود.") }
        return id
    }

    func addToPlaylist(playlistId: String, videoId: String) async throws {
        try await call("POST", "https://www.googleapis.com/youtube/v3/playlistItems?part=snippet", json: [
            "snippet": ["playlistId": playlistId, "resourceId": ["kind": "youtube#video", "videoId": videoId]] as [String: Any],
        ])
    }

    func categories(region: String) async throws -> [[String: Any]] {
        let j = try await getJSON("https://www.googleapis.com/youtube/v3/videoCategories?part=snippet&regionCode=\(region)")
        return ((j["items"] as? [[String: Any]]) ?? []).compactMap { it in
            let sn = it["snippet"] as? [String: Any] ?? [:]
            guard sn["assignable"] as? Bool ?? false else { return nil }
            return ["id": it["id"] as? String ?? "", "title": sn["title"] as? String ?? ""]
        }
    }

    func videoStatus(_ id: String) async throws -> [String: Any] {
        let j = try await getJSON("https://www.googleapis.com/youtube/v3/videos?part=status,processingDetails&id=\(id)")
        guard let it = (j["items"] as? [[String: Any]])?.first else { return [:] }
        let st = it["status"] as? [String: Any] ?? [:]
        let pd = it["processingDetails"] as? [String: Any] ?? [:]
        return [
            "uploadStatus": st["uploadStatus"] as? String ?? "",
            "privacyStatus": st["privacyStatus"] as? String ?? "",
            "publishAt": st["publishAt"] as? String ?? "",
            "processingStatus": pd["processingStatus"] as? String ?? "",
            "rejectionReason": st["rejectionReason"] as? String ?? "",
            "failureReason": st["failureReason"] as? String ?? "",
        ]
    }

    func updateVideo(_ body: [String: Any], parts: String) async throws {
        try await call("PUT", "https://www.googleapis.com/youtube/v3/videos?part=\(parts)", json: body)
    }
}
