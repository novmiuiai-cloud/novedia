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
    static let defaultModel = "gemini-2.5-flash"
    static let availableModels: [String] = [
        "gemini-2.5-flash",
        "gemini-2.5-flash-lite",
        "gemini-2.0-flash"
    ]

    @Published var apiKey: String = ""
    @Published var selectedModel: String = GeminiStore.defaultModel

    var isConfigured: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init() {
        self.apiKey = GeminiKeychain.read(account: Self.apiKeyAccount)
        if let saved = UserDefaults.standard.string(forKey: Self.modelDefaultsKey),
           Self.availableModels.contains(saved) {
            self.selectedModel = saved
        }
    }

    func saveAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            GeminiKeychain.delete(account: Self.apiKeyAccount)
        } else {
            GeminiKeychain.save(trimmed, account: Self.apiKeyAccount)
        }
        self.apiKey = trimmed
    }

    func setModel(_ model: String) {
        guard Self.availableModels.contains(model) else { return }
        self.selectedModel = model
        UserDefaults.standard.set(model, forKey: Self.modelDefaultsKey)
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

    static func testConnection(apiKey: String, model: String) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiCaptionError.missingAPIKey }
        let targetModel = model.isEmpty ? GeminiStore.defaultModel : model
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(targetModel)") else {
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
        return "Connected (\(targetModel))"
    }

    static func generateCaption(
        for videoURL: URL,
        apiKey: String,
        model: String
    ) async throws -> GeminiCaptionResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiCaptionError.missingAPIKey }

        let frames = try await extractFrames(from: videoURL)
        let primaryModel = model.isEmpty ? GeminiStore.defaultModel : model

        var usedModel = primaryModel
        let rawText: String
        do {
            rawText = try await requestGemini(frames: frames, apiKey: key, model: primaryModel)
        } catch GeminiCaptionError.httpError(404, _) where primaryModel != "gemini-2.0-flash" {
            usedModel = "gemini-2.0-flash"
            rawText = try await requestGemini(frames: frames, apiKey: key, model: usedModel)
        }

        let formatted = formatOutput(from: rawText)
        return GeminiCaptionResult(
            formattedText: formatted,
            frameCount: frames.count,
            modelUsed: usedModel
        )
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
                fractions = [0.15, 0.50, 0.85]
            }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 512, height: 512)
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
                        if let jpeg = image.jpegData(compressionQuality: 0.55) {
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
                "maxOutputTokens": 256,
                "responseMimeType": "application/json"
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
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

        let joined = respParts.compactMap { $0["text"] as? String }.joined(separator: "\n")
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
