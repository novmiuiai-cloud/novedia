import AVFoundation
import CoreImage
import Foundation
import Vision

struct LocalCaptionResult: Sendable {
    let formattedText: String
    let categoryLabel: String
    let frameCount: Int
}

enum LocalCaptioner {
    private struct TopicRule {
        let key: String
        let displayName: String
        let weight: Double
        let isForeground: Bool
        let triggers: [String]
        let captions: [String]
        let hashtags: [String]
    }

    private struct VisualMood {
        let luma: Double
        let saturation: Double
        let warmth: Double
    }

    private static let ignoredLabels: Set<String> = [
        "outdoor", "indoor", "closeup", "structure", "material",
        "pattern", "texture", "design", "background", "still_life",
        "photography", "art"
    ]

    private static let topicRules: [TopicRule] = [
        TopicRule(
            key: "bird",
            displayName: "Bird & Wildlife",
            weight: 1.48,
            isForeground: true,
            triggers: [
                "bird", "parrot", "songbird", "passerine", "pigeon", "dove",
                "owl", "eagle", "hawk", "duck", "rooster", "chicken",
                "poultry", "feather", "avian", "finch", "sparrow", "canary",
                "crow", "beak", "wing", "birdcage", "cage", "lovebird",
                "magpie", "heron"
            ],
            captions: [
                "Peaceful bird moment in crisp natural detail.",
                "Every feather sharp in slow, calm motion.",
                "Quiet wings and gentle nature vibes.",
                "Simple beauty perched in natural light.",
                "Calm avian visuals straight from nature."
            ],
            hashtags: ["birds", "wildlife", "nature", "birdlovers", "peaceful"]
        ),
        TopicRule(
            key: "flower",
            displayName: "Flower & Flora",
            weight: 1.44,
            isForeground: true,
            triggers: [
                "flower", "blossom", "petal", "rose", "orchid", "sunflower",
                "tulip", "daisy", "floral", "bouquet", "bloom", "lotus",
                "hibiscus", "lily", "jasmine", "wildflower", "bud", "flora",
                "marigold", "lavender"
            ],
            captions: [
                "Fresh blooms glowing in soft natural light.",
                "Delicate petals captured in crisp detail.",
                "Pure floral beauty up close.",
                "Quiet blossoms and calm natural colors.",
                "Simple flower aesthetics for your feed."
            ],
            hashtags: ["flowers", "bloom", "nature", "floral", "aesthetic"]
        ),
        TopicRule(
            key: "insect",
            displayName: "Macro & Insects",
            weight: 1.46,
            isForeground: true,
            triggers: [
                "insect", "butterfly", "bee", "honeybee", "dragonfly",
                "beetle", "spider", "ant", "moth", "caterpillar",
                "arthropod", "bug", "invertebrate", "ladybug", "grasshopper",
                "mantis", "wasp", "cricket", "firefly"
            ],
            captions: [
                "A tiny creature captured in crisp macro detail.",
                "Up close with nature's smallest wonders.",
                "Macro wildlife moving at its own quiet pace.",
                "Tiny wings and sharp natural texture.",
                "Look closely — small life in crystal detail."
            ],
            hashtags: ["macro", "insects", "nature", "wildlife", "closeup"]
        ),
        TopicRule(
            key: "pet",
            displayName: "Pets & Animals",
            weight: 1.38,
            isForeground: true,
            triggers: [
                "cat", "dog", "puppy", "kitten", "pet", "mammal", "animal",
                "horse", "rabbit", "fish", "aquarium", "reptile", "frog",
                "turtle", "hamster", "feline", "canine", "goat", "cow",
                "sheep", "deer", "squirrel"
            ],
            captions: [
                "Pure animal charm in crisp detail.",
                "Instant mood booster in one calm clip.",
                "Sweetest moment on your feed today.",
                "Living gently with zero worries.",
                "Wholesome animal vibes in clean HD."
            ],
            hashtags: ["pets", "animals", "cute", "wholesome", "animalsoftiktok"]
        ),
        TopicRule(
            key: "food",
            displayName: "Food & Culinary",
            weight: 1.35,
            isForeground: true,
            triggers: [
                "food", "dish", "meal", "cuisine", "snack", "dessert", "cake",
                "bread", "fruit", "vegetable", "noodle", "meat", "seafood",
                "sushi", "pizza", "burger", "cooking", "plate", "pasta",
                "salad", "rice", "soup", "bakery"
            ],
            captions: [
                "Fresh flavors captured in crisp detail.",
                "Too good not to film first.",
                "Warning: this might make you hungry.",
                "Rich texture and fresh taste on deck.",
                "Simple comfort food looking its best."
            ],
            hashtags: ["food", "foodie", "delicious", "foodtok", "yummy"]
        ),
        TopicRule(
            key: "drink",
            displayName: "Coffee & Drinks",
            weight: 1.35,
            isForeground: true,
            triggers: [
                "coffee", "tea", "espresso", "latte", "drink", "beverage",
                "cup", "mug", "cocktail", "juice", "cafe", "boba",
                "smoothie", "matcha"
            ],
            captions: [
                "Slow sips and calm aesthetics.",
                "Fresh pour in crisp natural detail.",
                "Take a breather and enjoy this cup.",
                "Warm tones and good brew energy.",
                "Simple drink aesthetics hitting right."
            ],
            hashtags: ["coffee", "cafe", "aesthetic", "chill", "coffeetime"]
        ),
        TopicRule(
            key: "vehicle",
            displayName: "Cars & Rides",
            weight: 1.34,
            isForeground: true,
            triggers: [
                "car", "vehicle", "motorcycle", "motorbike", "scooter",
                "bicycle", "bike", "truck", "highway", "wheel", "automotive",
                "racing", "sedan", "suv", "helmet", "train", "bus"
            ],
            captions: [
                "Clean lines and sharp visual detail.",
                "Crisp automotive frames in HD.",
                "Smooth ride energy on your feed.",
                "Built clean, shot even cleaner.",
                "Pure street presence in every frame."
            ],
            hashtags: ["cars", "automotive", "ride", "cinematic", "street"]
        ),
        TopicRule(
            key: "leaf",
            displayName: "Leaves & Greenery",
            weight: 1.08,
            isForeground: false,
            triggers: [
                "leaf", "leaves", "foliage", "plant", "tree", "forest",
                "jungle", "garden", "grass", "botanical", "palm", "bamboo",
                "moss", "fern", "shrub", "woodland", "branch", "twig",
                "herb", "vine", "canopy", "sprout", "stem"
            ],
            captions: [
                "Fresh green leaves in crisp natural detail.",
                "Calm foliage and slow botanical vibes.",
                "Every leaf texture sharp in natural light.",
                "Peaceful greenery for a quiet pause.",
                "Pure green calm straight from nature."
            ],
            hashtags: ["leaves", "nature", "greenery", "plants", "peaceful"]
        ),
        TopicRule(
            key: "water",
            displayName: "Water & Coast",
            weight: 1.12,
            isForeground: false,
            triggers: [
                "beach", "ocean", "sea", "wave", "waterfall", "river", "lake",
                "pond", "stream", "coast", "shore", "water", "rain", "puddle",
                "raindrop", "pool", "dew", "droplet"
            ],
            captions: [
                "Calm water motion in crystal detail.",
                "Soothing natural flow to clear your mind.",
                "Cool tones and peaceful water vibes.",
                "Nature's quiet therapy in every drop.",
                "Just breathe and watch the gentle flow."
            ],
            hashtags: ["water", "nature", "relaxing", "calm", "aesthetic"]
        ),
        TopicRule(
            key: "sunset",
            displayName: "Sky & Golden Hour",
            weight: 1.12,
            isForeground: false,
            triggers: [
                "sunset", "sunrise", "dusk", "dawn", "twilight", "sky",
                "cloud", "horizon", "rainbow", "sunlight", "sunbeam", "moon",
                "star", "evening", "overcast"
            ],
            captions: [
                "Soft skies glowing in golden light.",
                "Natural sky colors better than any filter.",
                "Calm horizon and gentle evening mood.",
                "Look up — peaceful skies in crisp HD.",
                "Golden light fading in slow motion."
            ],
            hashtags: ["sky", "sunset", "goldenhour", "aesthetic", "cinematic"]
        ),
        TopicRule(
            key: "mountain",
            displayName: "Scenic Landscape",
            weight: 1.06,
            isForeground: false,
            triggers: [
                "mountain", "hill", "valley", "canyon", "cliff", "volcano",
                "ridge", "landscape", "scenery", "countryside", "rural",
                "village", "field", "meadow", "farm", "pasture", "terrace"
            ],
            captions: [
                "Peaceful rural scenery in crisp HD.",
                "Fresh air and wide open natural views.",
                "Quiet countryside calm in every frame.",
                "Escaping the noise for a scenic pause.",
                "Timeless landscape beauty up close."
            ],
            hashtags: ["landscape", "nature", "scenic", "countryside", "peaceful"]
        ),
        TopicRule(
            key: "city",
            displayName: "City & Street",
            weight: 1.04,
            isForeground: false,
            triggers: [
                "city", "urban", "street", "building", "architecture",
                "skyscraper", "bridge", "downtown", "neon", "nightlife",
                "alley", "tower", "landmark", "road", "house", "roof"
            ],
            captions: [
                "Urban scenes captured in crisp motion.",
                "Clean street frames with cinematic tone.",
                "Quiet city rhythm in sharp HD.",
                "Modern lines and smooth street light.",
                "Wandering through clean urban aesthetics."
            ],
            hashtags: ["city", "urban", "street", "cinematic", "aesthetic"]
        ),
        TopicRule(
            key: "sport",
            displayName: "Sports & Action",
            weight: 1.24,
            isForeground: true,
            triggers: [
                "sport", "fitness", "gym", "workout", "running", "football",
                "soccer", "basketball", "badminton", "swimming", "surfing",
                "skate", "cycling", "boxing", "athlete"
            ],
            captions: [
                "Clean movement and pure focus.",
                "All momentum in crisp HD detail.",
                "Sharp form from start to finish.",
                "Consistent energy in every frame.",
                "Smooth action captured cleanly."
            ],
            hashtags: ["sports", "fitness", "active", "motivation", "energy"]
        ),
        TopicRule(
            key: "tech",
            displayName: "Tech & Setup",
            weight: 1.26,
            isForeground: true,
            triggers: [
                "computer", "laptop", "keyboard", "screen", "monitor",
                "phone", "smartphone", "gaming", "console", "electronics",
                "desk", "workspace", "code", "coding", "software"
            ],
            captions: [
                "Clean setup, crisp visual focus.",
                "Sharp screen details and minimal vibes.",
                "Smooth tech aesthetics in HD.",
                "Clean workflow captured effortlessly.",
                "Minimal desk mood hitting right."
            ],
            hashtags: ["tech", "setup", "minimal", "digital", "aesthetic"]
        ),
        TopicRule(
            key: "music",
            displayName: "Music & Craft",
            weight: 1.24,
            isForeground: true,
            triggers: [
                "music", "guitar", "piano", "drum", "instrument", "concert",
                "stage", "painting", "drawing", "craft", "sculpture",
                "microphone", "studio"
            ],
            captions: [
                "Creative mood captured in crisp detail.",
                "Pure rhythm and clean visual tone.",
                "Artistry and motion coming together.",
                "Calm creative flow in sharp HD.",
                "Sound and aesthetics in harmony."
            ],
            hashtags: ["music", "creative", "vibes", "aesthetic", "craft"]
        ),
        TopicRule(
            key: "people",
            displayName: "Lifestyle & Moments",
            weight: 0.92,
            isForeground: false,
            triggers: [
                "person", "people", "portrait", "selfie", "face", "smile",
                "crowd", "fashion", "clothing", "outfit", "dance", "wedding",
                "family", "friends", "child"
            ],
            captions: [
                "Simple real moments in crisp HD.",
                "Good energy and clean natural frames.",
                "Everyday moments worth keeping.",
                "Warm vibes captured effortlessly.",
                "Clean lifestyle visuals for your feed."
            ],
            hashtags: ["lifestyle", "vibes", "daily", "moment", "aesthetic"]
        )
    ]

    static func generateCaption(for videoURL: URL) async -> LocalCaptionResult {
        return await Task.detached(priority: .userInitiated) { () -> LocalCaptionResult in
            let frames = extractFramesSync(from: videoURL)
            guard !frames.isEmpty else {
                return buildCaption(
                    labels: [],
                    ocrWords: [],
                    mood: VisualMood(luma: 0.5, saturation: 0.3, warmth: 0.0),
                    frameCount: 0,
                    seed: videoURL.lastPathComponent.hashValue
                )
            }

            var fullScores: [String: Double] = [:]
            var focusScores: [String: Double] = [:]
            var ocrWords: [String] = []
            let focusIndices: Set<Int> = frames.count >= 3 ? [1, 0] : [0]

            for (idx, cgImage) in frames.enumerated() {
                autoreleasepool {
                    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                    let classifyReq = VNClassifyImageRequest()
                    var requests: [VNRequest] = [classifyReq]

                    var textReq: VNRecognizeTextRequest?
                    if idx == 0 {
                        let req = VNRecognizeTextRequest()
                        req.recognitionLevel = .fast
                        req.usesLanguageCorrection = false
                        textReq = req
                        requests.append(req)
                    }

                    if (try? handler.perform(requests)) != nil {
                        for obs in (classifyReq.results ?? []).prefix(12) where obs.confidence >= 0.20 {
                            let id = obs.identifier.lowercased()
                            if ignoredLabels.contains(id) { continue }
                            let conf = Double(obs.confidence)
                            if conf > (fullScores[id] ?? 0.0) {
                                fullScores[id] = conf
                            }
                        }

                        if let tReq = textReq {
                            let lines = (tReq.results ?? []).compactMap { obs -> String? in
                                obs.topCandidates(1).first?.string
                            }
                            for line in lines.prefix(6) {
                                let tokens = line.lowercased().components(
                                    separatedBy: CharacterSet.alphanumerics.inverted
                                )
                                for tok in tokens where tok.count >= 3 {
                                    ocrWords.append(tok)
                                }
                            }
                        }
                    }

                    if focusIndices.contains(idx),
                       let crop = extractSubjectCrop(from: cgImage) {
                        let cropHandler = VNImageRequestHandler(cgImage: crop, options: [:])
                        let cropClassify = VNClassifyImageRequest()
                        if (try? cropHandler.perform([cropClassify])) != nil {
                            for obs in (cropClassify.results ?? []).prefix(10) where obs.confidence >= 0.18 {
                                let id = obs.identifier.lowercased()
                                if ignoredLabels.contains(id) { continue }
                                let conf = Double(obs.confidence)
                                if conf > (focusScores[id] ?? 0.0) {
                                    focusScores[id] = conf
                                }
                            }
                        }
                    }
                }
            }

            let allIDs = Set(fullScores.keys).union(focusScores.keys)
            var merged: [(String, Double)] = []
            for id in allIDs {
                let full = fullScores[id] ?? 0.0
                let focus = focusScores[id] ?? 0.0
                let boost = max(full, focus * 1.45)
                let bonus = (full > 0.0 && focus > 0.0) ? min(full, focus) * 0.20 : 0.0
                merged.append((id, boost + bonus))
            }
            merged.sort { $0.1 > $1.1 }

            let moodFrame = frames.count >= 2 ? frames[1] : frames[0]
            let mood = analyzeMood(of: moodFrame)
            let seed = abs(videoURL.lastPathComponent.hashValue ^ Int(Date().timeIntervalSince1970))

            return buildCaption(
                labels: merged,
                ocrWords: ocrWords,
                mood: mood,
                frameCount: frames.count,
                seed: seed
            )
        }.value
    }

    private static func extractSubjectCrop(from cgImage: CGImage) -> CGImage? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w >= 64, h >= 64 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)

        let saliencyReq = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        if (try? handler.perform([saliencyReq])) != nil,
           let box = saliencyReq.results?.first?.salientObjects?.first?.boundingBox,
           box.width >= 0.12, box.height >= 0.12,
           box.width <= 0.88, box.height <= 0.88 {
            let padX = box.width * 0.10
            let padY = box.height * 0.10
            let minX = max(0.0, box.minX - padX)
            let maxX = min(1.0, box.maxX + padX)
            let minY = max(0.0, box.minY - padY)
            let maxY = min(1.0, box.maxY + padY)
            let pxRect = CGRect(
                x: minX * w,
                y: (1.0 - maxY) * h,
                width: (maxX - minX) * w,
                height: (maxY - minY) * h
            ).integral.intersection(bounds)
            if pxRect.width >= 32, pxRect.height >= 32,
               let cropped = cgImage.cropping(to: pxRect) {
                return cropped
            }
        }

        let cw = (w * 0.62).rounded(.down)
        let ch = (h * 0.62).rounded(.down)
        let cx = ((w - cw) * 0.5).rounded(.down)
        let cy = ((h - ch) * 0.5).rounded(.down)
        return cgImage.cropping(to: CGRect(x: cx, y: cy, width: cw, height: ch))
    }

    private static func extractFramesSync(from videoURL: URL) -> [CGImage] {
        let asset = AVURLAsset(url: videoURL)
        let durationSec = CMTimeGetSeconds(asset.duration)
        let fractions: [Double]
        if !durationSec.isFinite || durationSec <= 0.6 {
            fractions = [0.0]
        } else if durationSec < 2.2 {
            fractions = [0.25, 0.70]
        } else {
            fractions = [0.15, 0.50, 0.85]
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 384, height: 384)
        let tolerance = CMTime(seconds: 0.4, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var frames: [CGImage] = []
        for frac in fractions {
            autoreleasepool {
                let sec = max(0.0, durationSec.isFinite ? durationSec * frac : 0.0)
                let time = CMTime(seconds: sec, preferredTimescale: 600)
                if let cg = try? generator.copyCGImage(at: time, actualTime: nil) {
                    frames.append(cg)
                }
            }
        }
        return frames
    }

    private static func analyzeMood(of cgImage: CGImage) -> VisualMood {
        let ci = CIImage(cgImage: cgImage)
        let extent = ci.extent
        guard extent.width > 0, extent.height > 0,
              let filter = CIFilter(name: "CIAreaAverage") else {
            return VisualMood(luma: 0.5, saturation: 0.3, warmth: 0.0)
        }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else {
            return VisualMood(luma: 0.5, saturation: 0.3, warmth: 0.0)
        }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CIContext(options: [.workingColorSpace: NSNull()])
        ctx.render(
            output,
            toBitmap: &px,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        let r = Double(px[0]) / 255.0
        let g = Double(px[1]) / 255.0
        let b = Double(px[2]) / 255.0
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let luma = 0.299 * r + 0.587 * g + 0.114 * b
        let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0.0
        return VisualMood(luma: luma, saturation: sat, warmth: r - b)
    }

    private static func buildCaption(
        labels: [(String, Double)],
        ocrWords: [String],
        mood: VisualMood,
        frameCount: Int,
        seed: Int
    ) -> LocalCaptionResult {
        let ocrSet = Set(ocrWords)
        let codeTokens: Set<String> = [
            "func", "const", "return", "import", "struct", "class",
            "async", "await", "swift", "python", "typescript"
        ]
        let hasCodeOCR = !ocrSet.isDisjoint(with: codeTokens)

        var ranked: [(rule: TopicRule, score: Double, topConf: Double)] = []
        for rule in topicRules {
            var matchedScores: [Double] = []
            for (label, conf) in labels {
                let parts = label
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                let matched = rule.triggers.contains { trig -> Bool in
                    if label == trig { return true }
                    return parts.contains { part in
                        part == trig || part == trig + "s" || part == trig + "es"
                    }
                }
                if matched {
                    matchedScores.append(conf)
                }
            }
            matchedScores.sort(by: >)
            var topConf = matchedScores.first ?? 0.0
            var score = 0.0
            if !matchedScores.isEmpty {
                let top2 = matchedScores.count > 1 ? matchedScores[1] : 0.0
                score = (topConf + top2 * 0.28) * rule.weight
            }
            if rule.key == "tech" && hasCodeOCR {
                score += 0.95
                topConf = max(topConf, 0.85)
            }
            if score >= 0.30 {
                ranked.append((rule: rule, score: score, topConf: topConf))
            }
        }

        let hasStrongForeground = ranked.contains { item -> Bool in
            item.rule.isForeground && (item.topConf >= 0.35 || item.score >= 0.50)
        }
        if hasStrongForeground {
            for i in ranked.indices where !ranked[i].rule.isForeground {
                ranked[i].score *= 0.62
            }
        }
        ranked.sort { $0.score > $1.score }

        let captionText: String
        let categoryLabel: String
        var candidateTags: [String] = []

        if let first = ranked.first {
            let primary = first.rule
            let idx = abs(seed) % primary.captions.count
            captionText = primary.captions[idx]
            categoryLabel = primary.displayName
            candidateTags.append(contentsOf: primary.hashtags.prefix(2))
            if ranked.count > 1, ranked[1].score >= first.score * 0.45 {
                candidateTags.append(contentsOf: ranked[1].rule.hashtags.prefix(1))
            }
            candidateTags.append(contentsOf: primary.hashtags.dropFirst(2))
        } else if mood.luma < 0.28 {
            let pool = [
                "Late-night mood in crisp visual detail.",
                "Quiet shadows and smooth cinema vibes.",
                "Dark aesthetic hitting just right."
            ]
            captionText = pool[abs(seed) % pool.count]
            categoryLabel = "Night Mood"
            candidateTags = ["nightvibes", "cinematic", "moody", "aesthetic"]
        } else if mood.saturation > 0.36 && mood.warmth > 0.06 {
            let pool = [
                "Warm tones and vivid detail in every frame.",
                "Crisp colors that pop straight off the screen.",
                "Golden glow and smooth HD motion."
            ]
            captionText = pool[abs(seed) % pool.count]
            categoryLabel = "Vibrant Glow"
            candidateTags = ["cinematic", "aesthetic", "vibrant", "visuals"]
        } else {
            let pool = [
                "Crisp HD visuals and smooth motion.",
                "Clean frames crafted for your feed.",
                "Sharp details from start to finish."
            ]
            captionText = pool[abs(seed) % pool.count]
            categoryLabel = "Clean Visuals"
            candidateTags = ["cinematic", "aesthetic", "visuals", "trending"]
        }

        let forbidden: Set<String> = ["novedia", "fyp"]
        var seen = forbidden
        var nicheTags: [String] = []
        for raw in candidateTags {
            let clean = sanitizeTag(raw)
            if clean.count >= 2 && !seen.contains(clean) {
                seen.insert(clean)
                nicheTags.append(clean)
                if nicheTags.count == 3 { break }
            }
        }
        for fb in ["cinematic", "aesthetic", "trending", "viral"] {
            if nicheTags.count >= 3 { break }
            if !seen.contains(fb) {
                seen.insert(fb)
                nicheTags.append(fb)
            }
        }

        let allTags = ["#novedia", "#fyp"] + nicheTags.prefix(3).map { "#\($0)" }
        let formatted = "\(captionText)\n\n\(allTags.joined(separator: " "))"
        return LocalCaptionResult(
            formattedText: formatted,
            categoryLabel: categoryLabel,
            frameCount: frameCount
        )
    }

    private static func sanitizeTag(_ input: String) -> String {
        let scalars = input.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        return String(String.UnicodeScalarView(scalars))
    }
}
