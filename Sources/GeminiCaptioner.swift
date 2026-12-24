import Foundation
import AVFoundation
import UIKit
import Security
import SwiftUI

private enum GeminiKeychain {
    private static let service = "com.novmiui.novedia.gemini"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func read(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
final class GeminiStore: ObservableObject {
    private static let apiKeyAccount = "gemini_api_key"
    private static let modelDefaultsKey = "novedia_gemini_model"
    private static let modelsCacheKey = "novedia_gemini_models"
    static let defaultModel = "auto"
    static let fallbackModels: [String] = [
        "auto",
        "gemini-3.8-flash",
        "gemini-flash-latest"
    ]

    @Published var apiKey: String = ""
    @Published var selectedModel: String = GeminiStore.defaultModel
    @Published var availableModels: [String] = GeminiStore.fallbackModels

    var isConfigured: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init() {
        self.apiKey = GeminiKeychain.read(account: Self.apiKeyAccount)
        if let cached = UserDefaults.standard.stringArray(forKey: Self.modelsCacheKey),
           !cached.isEmpty {
            let list = cached.contains("auto") ? cached : ["auto"] + cached
            self.availableModels = list
        }
        let legacy: Set<String> = [
            "gemini-2.0-flash",
            "gemini-2.5-flash",
            "gemini-2.5-flash-lite"
        ]
        if let saved = UserDefaults.standard.string(forKey: Self.modelDefaultsKey),
           !saved.isEmpty,
           !legacy.contains(saved),
           self.availableModels.contains(saved) {
            self.selectedModel = saved
        } else {
            self.selectedModel = Self.defaultModel
            UserDefaults.standard.set(Self.defaultModel, forKey: Self.modelDefaultsKey)
        }
    }

    func saveAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        GeminiKeychain.save(trimmed, account: Self.apiKeyAccount)
        self.apiKey = trimmed
    }

    func setModel(_ model: String) {
        let chosen = model.isEmpty ? Self.defaultModel : model
        self.selectedModel = chosen
        UserDefaults.standard.set(chosen, forKey: Self.modelDefaultsKey)
    }

    func updateAvailableModels(_ liveModels: [String]) {
        var unique: [String] = ["auto"]
        for m in liveModels where !m.isEmpty && !unique.contains(m) {
            unique.append(m)
        }
        self.availableModels = unique
        UserDefaults.standard.set(unique, forKey: Self.modelsCacheKey)
        if selectedModel != "auto" && !unique.contains(selectedModel) {
            setModel(Self.defaultModel)
        }
    }

    func clearAPIKey() {
        GeminiKeychain.delete(account: Self.apiKeyAccount)
        self.apiKey = ""
    }
}

enum GeminiCaptionError: LocalizedError {
    case missingAPIKey
    case frameExtractionFailed
    case invalidURL
    case httpError(Int, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Gemini API key not configured. Add it in Settings."
        case .frameExtractionFailed:
            return "Failed to extract preview frames from video."
        case .invalidURL:
            return "Invalid Gemini API endpoint URL."
        case .httpError(let code, let message):
            return "Gemini API error (\(code)): \(message)"
        case .emptyResponse:
            return "Gemini returned an empty response."
        }
    }
}

struct GeminiCaptionResult {
    let formattedText: String
    let frameCount: Int
    let modelUsed: String
}

enum GeminiCaptioner {
    private struct ParsedPayload: Decodable {
        let caption: String?
        let hashtags: [String]?
    }

    static func fetchAvailableModels(apiKey: String) async throws -> [String] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiCaptionError.missingAPIKey }
        guard let url = URL(
            string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=100"
        ) else {
            throw GeminiCaptionError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw GeminiCaptionError.httpError(status, extractAPIErrorMessage(from: data))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["models"] as? [[String: Any]] else {
            return []
        }
        let blocked = [
            "embedding", "imagen", "veo", "tts", "audio", "image",
            "robotics", "computer-use", "deep-research", "live",
            "aqa", "learnlm", "gemma", "1.0", "1.5", "2.0"
        ]
        var list: [String] = []
        for item in items {
            guard let raw = item["name"] as? String else { continue }
            let methods = item["supportedGenerationMethods"] as? [String] ?? []
            guard methods.contains("generateContent") else { continue }
            let id = raw.hasPrefix("models/") ? String(raw.dropFirst(7)) : raw
            let low = id.lowercased()
            guard low.hasPrefix("gemini-") else { continue }
            if blocked.contains(where: { low.contains($0) }) { continue }
            list.append(id)
        }
        return list.sorted { a, b -> Bool in
            let ra = modelRank(a)
            let rb = modelRank(b)
            if ra.tier != rb.tier { return ra.tier < rb.tier }
            if ra.major != rb.major { return ra.major > rb.major }
            if ra.minor != rb.minor { return ra.minor > rb.minor }
            return a.count < b.count
        }
    }

    private static func modelRank(_ id: String) -> (tier: Int, major: Int, minor: Int) {
        let low = id.lowercased()
        let rest = low.hasPrefix("gemini-") ? String(low.dropFirst(7)) : low
        let ver = rest.split(separator: "-").first.map(String.init) ?? ""
        let parts = ver.split(separator: ".")
        let major = parts.count > 0 ? (Int(parts[0]) ?? 0) : 0
        let minor = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        let isFlash = low.contains("flash")
        let isLite = low.contains("lite")
        let isExp = low.contains("preview") || low.contains("exp") || low.contains("thinking")
        let tier: Int
        if isFlash && !isLite && !isExp && major > 0 {
            tier = 0
        } else if isFlash && isLite && !isExp && major > 0 {
            tier = 1
        } else if isFlash {
            tier = 2
        } else {
            tier = 3
        }
        return (tier, major, minor)
    }

    static func testConnection(apiKey: String, model: String) async throws -> String {
        let models = try await fetchAvailableModels(apiKey: apiKey)
        guard let top = models.first else {
            throw GeminiCaptionError.httpError(404, "No compatible Gemini models found.")
        }
        return "Auto: \(top) (\(models.count) models)"
    }

    static func generateCaption(
        for videoURL: URL,
        apiKey: String,
        model: String
    ) async throws -> GeminiCaptionResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiCaptionError.missingAPIKey }
        let frames = try await extractFrames(from: videoURL)

        let cacheKey = "novedia_gemini_models"
        let lastOKKey = "novedia_gemini_last_ok_model"
        let chosen = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAuto = chosen.isEmpty || chosen == "auto"

        var queue: [String] = []
        if !isAuto {
            queue.append(chosen)
        } else {
            if let lastOK = UserDefaults.standard.string(forKey: lastOKKey),
               !lastOK.isEmpty, lastOK != "auto" {
                queue.append(lastOK)
            }
            if let cached = UserDefaults.standard.stringArray(forKey: cacheKey) {
                for m in cached where !m.isEmpty && m != "auto" && !queue.contains(m) {
                    queue.append(m)
                    if queue.count >= 5 { break }
                }
            }
        }

        var discovered = false
        if queue.isEmpty {
            let live = try await fetchAvailableModels(apiKey: key)
            discovered = true
            if !live.isEmpty {
                UserDefaults.standard.set(["auto"] + live, forKey: cacheKey)
            }
            queue.append(contentsOf: live.prefix(5))
            if queue.isEmpty {
                queue.append("gemini-flash-latest")
            }
        }

        var tried = Set<String>()
        var lastError: Error?
        var idx = 0

        while idx < queue.count && tried.count < 4 {
            let candidate = queue[idx]
            idx += 1
            if tried.contains(candidate) { continue }
            tried.insert(candidate)
            do {
                let rawText = try await requestGemini(
                    frames: frames,
                    apiKey: key,
                    model: candidate
                )
                let formatted = formatOutput(from: rawText)
                UserDefaults.standard.set(candidate, forKey: lastOKKey)
                return GeminiCaptionResult(
                    formattedText: formatted,
                    frameCount: frames.count,
                    modelUsed: candidate
                )
            } catch {
                lastError = error
                var shouldRetry = false
                if let capErr = error as? GeminiCaptionError {
                    switch capErr {
                    case .httpError(let code, _):
                        shouldRetry = (
                            code == 400 || code == 404 || code == 429 ||
                            code == 500 || code == 502 || code == 503 || code == 504
                        )
                    case .emptyResponse:
                        shouldRetry = true
                    default:
                        shouldRetry = false
                    }
                } else if let urlErr = error as? URLError {
                    shouldRetry = (
                        urlErr.code == .timedOut ||
                        urlErr.code == .networkConnectionLost ||
                        urlErr.code == .cannotConnectToHost
                    )
                }

                if shouldRetry {
                    if !discovered {
                        discovered = true
                        let live: [String]
                        if let fetched = try? await fetchAvailableModels(apiKey: key) {
                            live = fetched
                        } else {
                            live = []
                        }
                        if !live.isEmpty {
                            UserDefaults.standard.set(["auto"] + live, forKey: cacheKey)
                        }
                        for m in live.prefix(5) where !tried.contains(m) && !queue.contains(m) {
                            queue.append(m)
                        }
                    }
                    continue
                }
                throw error
            }
        }
        throw lastError ?? GeminiCaptionError.httpError(404, "No available Gemini model found.")
    }

    private static func extractFrames(from videoURL: URL) async throws -> [Data] {
        let probeAsset = AVURLAsset(url: videoURL)
        var durationSec: Double = 0.0
        if let loaded = try? await probeAsset.load(.duration) {
            durationSec = CMTimeGetSeconds(loaded)
        }

        return try await Task.detached(priority: .userInitiated) { () throws -> [Data] in
            let asset = AVURLAsset(url: videoURL)
            let fractions: [Double]
            if !durationSec.isFinite || durationSec <= 0.4 {
                fractions = [0.0]
            } else if durationSec < 2.0 {
                fractions = [0.25, 0.75]
            } else {
                fractions = [0.25, 0.75]
            }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 384, height: 384)
            let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance

            var frames: [Data] = []
            for frac in fractions {
                autoreleasepool {
                    let sec = max(0.0, durationSec.isFinite ? durationSec * frac : 0.0)
                    let time = CMTime(seconds: sec, preferredTimescale: 600)
                    if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
                        let image = UIImage(cgImage: cgImage)
                        if let jpeg = image.jpegData(compressionQuality: 0.45) {
                            frames.append(jpeg)
                        }
                    }
                }
            }

            guard !frames.isEmpty else {
                throw GeminiCaptionError.frameExtractionFailed
            }
            return frames
        }.value
    }

    private static func requestGemini(
        frames: [Data],
        apiKey: String,
        model: String
    ) async throws -> String {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw GeminiCaptionError.invalidURL
        }

        var parts: [[String: Any]] = frames.map { data -> [String: Any] in
            return [
                "inline_data": [
                    "mime_type": "image/jpeg",
                    "data": data.base64EncodedString()
                ]
            ]
        }

        let prompt = """
        Analyze these TikTok video frames and generate:
        1. One short, catchy English caption matching the exact video content (max 12 words, 1-2 relevant emojis allowed, NO hashtags inside the caption).
        2. Exactly 3 popular high-volume (millions of views) niche TikTok hashtags matching the video subject (lowercase, letters/numbers only, no spaces, do NOT include novedia or fyp).
        Respond ONLY with valid JSON: {"caption":"...","hashtags":["tag1","tag2","tag3"]}
        """
        parts.append(["text": prompt])

        let body: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": parts
                ]
            ],
            "generationConfig": [
                "temperature": 0.7,
                "maxOutputTokens": 512,
                "responseMimeType": "application/json"
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 18
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw GeminiCaptionError.httpError(status, extractAPIErrorMessage(from: data))
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let respParts = content["parts"] as? [[String: Any]] else {
            throw GeminiCaptionError.emptyResponse
        }

        let visibleParts = respParts.filter { ($0["thought"] as? Bool) != true }
        let activeParts = visibleParts.isEmpty ? respParts : visibleParts
        let joined = activeParts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            throw GeminiCaptionError.emptyResponse
        }
        return joined
    }

    private static func formatOutput(from rawText: String) -> String {
        var cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            let stripped = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            cleaned = stripped.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }

        var captionText = ""
        var rawTags: [String] = []

        if let jsonData = cleaned.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(ParsedPayload.self, from: jsonData) {
            captionText = parsed.caption ?? ""
            rawTags = parsed.hashtags ?? []
        } else {
            captionText = rawText
        }

        let captionWords = captionText
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .filter { !$0.hasPrefix("#") }
        let finalCaption = captionWords.isEmpty
            ? "Crisp moments captured in HD."
            : captionWords.joined(separator: " ")

        let forbidden: Set<String> = ["novedia", "fyp"]
        var nicheTags: [String] = []
        var seen: Set<String> = forbidden

        for raw in rawTags {
            let sanitized = sanitizeTag(raw)
            if sanitized.count >= 2 && !seen.contains(sanitized) {
                seen.insert(sanitized)
                nicheTags.append(sanitized)
                if nicheTags.count == 3 { break }
            }
        }

        let fallbacks = ["viral", "trending", "cinematic", "aesthetic", "explore"]
        for fb in fallbacks where nicheTags.count < 3 {
            if !seen.contains(fb) {
                seen.insert(fb)
                nicheTags.append(fb)
            }
        }

        let allTags = ["#novedia", "#fyp"] + nicheTags.prefix(3).map { "#\($0)" }
        return "\(finalCaption)\n\n\(allTags.joined(separator: " "))"
    }

    private static func sanitizeTag(_ input: String) -> String {
        let scalars = input.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func extractAPIErrorMessage(from data: Data) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = root["error"] as? [String: Any],
           let msg = err["message"] as? String,
           !msg.isEmpty {
            return msg
        }
        return String(data: data, encoding: .utf8)?.prefix(120).description ?? "Unknown error"
    }
}
