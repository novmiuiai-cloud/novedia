import Foundation

enum ZernioError: LocalizedError {
    case missingAPIKey
    case missingAccount
    case invalidResponse
    case apiError(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "Zernio API key is not configured in Settings."
        case .missingAccount: return "No TikTok account connected in Zernio."
        case .invalidResponse: return "Unrecognized response from Zernio server."
        case .apiError(let code, let msg): return "Zernio HTTP \(code): \(msg)"
        }
    }
}

struct ZernioUploadResult: Sendable {
    let postID: String
    let status: String
    let postURL: String?
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        onProgress(ratio)
    }
}

enum ZernioUploader {
    private static let baseURL = "https://zernio.com/api/v1"

    static func fetchTikTokAccounts(apiKey: String) async throws -> [ZernioTikTokAccount] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ZernioError.missingAPIKey }

        var req = URLRequest(url: URL(string: "\(baseURL)/accounts")!)
        req.httpMethod = "GET"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30

        let (data, resp) = try await URLSession.shared.data(for: req)
        try validateHTTP(resp, data: data)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZernioError.invalidResponse
        }
        let rawList = (json["accounts"] as? [[String: Any]]) ?? (json["data"] as? [[String: Any]]) ?? []
        var out: [ZernioTikTokAccount] = []
        for item in rawList {
            let platform = (item["platform"] as? String ?? "").lowercased()
            guard platform == "tiktok" else { continue }
            let id = (item["_id"] as? String) ?? (item["id"] as? String) ?? ""
            guard !id.isEmpty else { continue }
            let username = (item["username"] as? String) ?? ""
            let displayName = (item["displayName"] as? String) ?? (item["name"] as? String) ?? username
            var profileId: String?
            if let pid = item["profileId"] as? String {
                profileId = pid
            } else if let pObj = item["profileId"] as? [String: Any] {
                profileId = (pObj["_id"] as? String) ?? (pObj["id"] as? String)
            }
            let isActive = (item["isActive"] as? Bool) ?? true
            out.append(ZernioTikTokAccount(
                id: id,
                username: username,
                displayName: displayName,
                profileId: profileId,
                isActive: isActive
            ))
        }
        return out
    }

    static func uploadVideoToTikTok(
        fileURL: URL,
        apiKey: String,
        account: ZernioTikTokAccount,
        caption: String,
        scheduledFor: Date? = nil,
        allowComment: Bool,
        allowDuet: Bool,
        allowStitch: Bool,
        onProgress: @escaping @Sendable (Double) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> ZernioUploadResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ZernioError.missingAPIKey }

        // 1. Minta Presigned URL
        onLog("> Zernio: Requesting presigned upload URL...")
        onProgress(0.05)

        var presignReq = URLRequest(url: URL(string: "\(baseURL)/media/presign")!)
        presignReq.httpMethod = "POST"
        presignReq.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        presignReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        presignReq.timeoutInterval = 30
        let presignBody: [String: Any] = [
            "filename": fileURL.lastPathComponent,
            "contentType": "video/mp4"
        ]
        presignReq.httpBody = try JSONSerialization.data(withJSONObject: presignBody)

        let (pData, pResp) = try await URLSession.shared.data(for: presignReq)
        try validateHTTP(pResp, data: pData)

        guard let pJSON = try? JSONSerialization.jsonObject(with: pData) as? [String: Any],
              let uploadUrlStr = pJSON["uploadUrl"] as? String,
              let publicUrlStr = pJSON["publicUrl"] as? String,
              let uploadURL = URL(string: uploadUrlStr) else {
            throw ZernioError.invalidResponse
        }

        // 2. Streaming PUT langsung dari file tmp (hemat RAM)
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let mb = ((attrs?[.size] as? NSNumber)?.doubleValue ?? 0) / (1024.0 * 1024.0)
        onLog(String(format: "> Zernio: Uploading %.1f MB (direct stream)...", mb))

        var putReq = URLRequest(url: uploadURL)
        putReq.httpMethod = "PUT"
        putReq.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        putReq.timeoutInterval = 600

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        let delegate = UploadProgressDelegate { ratio in
            onProgress(0.08 + ratio * 0.77)
        }
        let (uData, uResp) = try await session.upload(for: putReq, fromFile: fileURL, delegate: delegate)
        try validateHTTP(uResp, data: uData)
        onLog("> Zernio: File upload complete [OK]")

        // 3. Publish / Kirim Draft ke TikTok via POST /v1/posts
        onProgress(0.90)
        if let scheduleDate = scheduledFor {
            let df = DateFormatter()
            df.dateStyle = .medium
            df.timeStyle = .short
            onLog("> Zernio: Scheduling for TikTok (\(account.handleLabel)) • \(df.string(from: scheduleDate))...")
        } else {
            onLog("> Zernio: Publishing to TikTok (\(account.handleLabel))...")
        }

        var tiktokSettings: [String: Any] = [
            "privacy_level": "PUBLIC_TO_EVERYONE",
            "allow_comment": allowComment,
            "allow_duet": allowDuet,
            "allow_stitch": allowStitch,
            "commercial_content_type": "none",
            "content_preview_confirmed": true,
            "express_consent_given": true,
            "media_type": "video",
            "auto_add_music": false,
            "video_made_with_ai": false
        ]

        var postBody: [String: Any] = [
            "content": caption.trimmingCharacters(in: .whitespacesAndNewlines),
            "mediaItems": [
                [
                    "type": "video",
                    "url": publicUrlStr,
                    "filename": fileURL.lastPathComponent,
                    "mimeType": "video/mp4"
                ]
            ],
            "platforms": [
                [
                    "platform": "tiktok",
                    "accountId": account.id
                ]
            ],
            "tiktokSettings": tiktokSettings
        ]
        if let scheduleDate = scheduledFor {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            postBody["scheduledFor"] = iso.string(from: scheduleDate)
            postBody["timezone"] = TimeZone.current.identifier
        } else {
            postBody["publishNow"] = true
        }
        if let pid = account.profileId, !pid.isEmpty {
            postBody["profileId"] = pid
        }

        var postReq = URLRequest(url: URL(string: "\(baseURL)/posts")!)
        postReq.httpMethod = "POST"
        postReq.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
        postReq.timeoutInterval = 180
        postReq.httpBody = try JSONSerialization.data(withJSONObject: postBody)

        let (rData, rResp) = try await URLSession.shared.data(for: postReq)
        guard let http = rResp as? HTTPURLResponse else { throw ZernioError.invalidResponse }

        if http.statusCode == 207 {
            let errMsg = extractPlatformError(from: rData) ?? "TikTok rejected part or all of the publish request (HTTP 207)."
            throw ZernioError.apiError(207, errMsg)
        }
        try validateHTTP(rResp, data: rData)

        let root = (try? JSONSerialization.jsonObject(with: rData) as? [String: Any]) ?? [:]
        let postObj = (root["post"] as? [String: Any]) ?? root
        let postID = (postObj["_id"] as? String) ?? (postObj["id"] as? String) ?? "ok"
        let status = (postObj["status"] as? String) ?? "published"
        let platforms = (postObj["platforms"] as? [[String: Any]]) ?? []
        let firstPlat = platforms.first
        if let pErr = firstPlat?["errorMessage"] as? String, !pErr.isEmpty {
            throw ZernioError.apiError(http.statusCode, pErr)
        }
        let postURL = firstPlat?["platformPostUrl"] as? String

        onProgress(1.0)
        return ZernioUploadResult(postID: postID, status: status, postURL: postURL)
    }

    private static func validateHTTP(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw ZernioError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            let msg = extractErrorMessage(from: data) ?? "Request rejected by server."
            throw ZernioError.apiError(http.statusCode, msg)
        }
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let s = obj["error"] as? String, !s.isEmpty { return s }
            if let errDict = obj["error"] as? [String: Any], let m = errDict["message"] as? String, !m.isEmpty { return m }
            if let m = obj["message"] as? String, !m.isEmpty { return m }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? String(raw!.prefix(180)) : nil
    }

    private static func extractPlatformError(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let post = (obj["post"] as? [String: Any]) ?? obj
        if let list = post["platforms"] as? [[String: Any]] {
            for item in list {
                if let msg = item["errorMessage"] as? String, !msg.isEmpty { return msg }
            }
        }
        return extractErrorMessage(from: data)
    }
}
