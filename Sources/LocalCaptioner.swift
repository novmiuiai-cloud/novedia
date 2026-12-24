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
        let triggers: [String]
        let captions: [String]
        let hashtags: [String]
    }

    private struct VisualMood {
        let luma: Double
        let saturation: Double
        let warmth: Double
    }

    private static let topicRules: [TopicRule] = [
        TopicRule(
            key: "bird",
            displayName: "Bird & Wildlife",
            weight: 1.35,
            triggers: [
                "bird", "parrot", "songbird", "pigeon", "owl", "eagle",
                "duck", "rooster", "chicken", "feather", "avian", "finch",
                "sparrow", "canary", "cage", "crow", "dove", "hawk"
            ],
            captions: [
                "Peaceful moments with nature's quiet melody.",
                "Just calm wings and slow morning vibes.",
                "Every feather in crisp detail.",
                "Soft songs and serene natural beauty.",
                "Slow down and enjoy this peaceful view."
            ],
            hashtags: ["birds", "nature", "wildlife", "birdlovers", "peaceful"]
        ),
        TopicRule(
            key: "flower",
            displayName: "Flower & Flora",
            weight: 1.30,
            triggers: [
                "flower", "blossom", "petal", "rose", "orchid", "sunflower",
                "tulip", "daisy", "floral", "bouquet", "bloom", "lotus",
                "hibiscus", "lily", "jasmine", "wildflower"
            ],
            captions: [
                "Fresh blooms glowing in natural light.",
                "Soft petals and pure calm energy.",
                "Nature never misses with colors like this.",
                "Quiet beauty blooming up close.",
                "Simple floral aesthetics for your feed."
            ],
            hashtags: ["flowers", "nature", "aesthetic", "bloom", "floral"]
        ),
        TopicRule(
            key: "insect",
            displayName: "Macro & Insects",
            weight: 1.35,
            triggers: [
                "insect", "butterfly", "bee", "dragonfly", "beetle", "spider",
                "ant", "moth", "caterpillar", "arthropod", "bug", "invertebrate",
                "ladybug", "grasshopper", "mantis"
            ],
            captions: [
                "A tiny world captured in crisp detail.",
                "Up close with nature's smallest wonders.",
                "Macro details you almost missed.",
                "Quiet life moving at its own pace.",
                "Look closely — nature is full of magic."
            ],
            hashtags: ["macro", "nature", "insects", "wildlife", "closeup"]
        ),
        TopicRule(
            key: "pet",
            displayName: "Pets & Animals",
            weight: 1.30,
            triggers: [
                "cat", "dog", "puppy", "kitten", "pet", "mammal", "animal",
                "horse", "rabbit", "fish", "aquarium", "reptile", "frog",
                "turtle", "hamster", "feline", "canine"
            ],
            captions: [
                "Pure joy in one simple moment.",
                "Instant mood booster right here.",
                "Cutest scene on your feed today.",
                "Living life with zero worries.",
                "Too wholesome not to share."
            ],
            hashtags: ["pets", "animals", "cute", "wholesome", "animalsoftiktok"]
        ),
        TopicRule(
            key: "food",
            displayName: "Food & Culinary",
            weight: 1.25,
            triggers: [
                "food", "dish", "meal", "cuisine", "snack", "dessert", "cake",
                "bread", "fruit", "vegetable", "noodle", "meat", "seafood",
                "sushi", "pizza", "burger", "cooking", "plate", "pasta", "salad"
            ],
            captions: [
                "Too good not to film first.",
                "Fresh flavors that hit every single time.",
                "Warning: this might make you hungry.",
                "Crispy, fresh, and ready to enjoy.",
                "Simple comfort food at its best."
            ],
            hashtags: ["food", "foodie", "delicious", "foodtok", "yummy"]
        ),
        TopicRule(
            key: "drink",
            displayName: "Coffee & Drinks",
            weight: 1.25,
            triggers: [
                "coffee", "tea", "espresso", "latte", "drink", "beverage",
                "cup", "mug", "cocktail", "juice", "cafe", "boba", "smoothie"
            ],
            captions: [
                "Slow sips and calm vibes only.",
                "Starting the moment with a fresh pour.",
                "Aesthetic drinks hit different today.",
                "Take a breather and enjoy this cup.",
                "Good brew, better mood."
            ],
            hashtags: ["coffee", "cafe", "aesthetic", "chill", "coffeetime"]
        ),
        TopicRule(
            key: "vehicle",
            displayName: "Cars & Rides",
            weight: 1.25,
            triggers: [
                "car", "vehicle", "motorcycle", "motorbike", "scooter",
                "bicycle", "bike", "truck", "highway", "wheel", "automotive",
                "racing", "sedan", "suv", "helmet"
            ],
            captions: [
                "Clean lines and smooth motion.",
                "Built for the open road.",
                "Crisp visuals on every turn.",
                "Pure street energy in motion.",
                "Just the ride and the rhythm."
            ],
            hashtags: ["cars", "automotive", "ride", "cinematic", "street"]
        ),
        TopicRule(
            key: "water",
            displayName: "Water & Coast",
            weight: 1.15,
            triggers: [
                "beach", "ocean", "sea", "wave", "waterfall", "river", "lake",
                "pond", "stream", "coast", "shore", "water", "rain", "puddle",
                "raindrop", "pool"
            ],
            captions: [
                "Let the calm flow clear your mind.",
                "Peaceful water vibes in crystal detail.",
                "Just breathe and watch the current.",
                "Nature's best therapy right here.",
                "Cool tones and soothing motion."
            ],
            hashtags: ["nature", "water", "relaxing", "aesthetic", "calm"]
        ),
        TopicRule(
            key: "sunset",
            displayName: "Sky & Golden Hour",
            weight: 1.15,
            triggers: [
                "sunset", "sunrise", "dusk", "dawn", "twilight", "sky",
                "cloud", "horizon", "rainbow", "sunlight", "sunbeam", "moon",
                "star", "evening"
            ],
            captions: [
                "Chasing golden light before it fades.",
                "Skies painted better than any filter.",
                "Golden hour never disappoints.",
                "Look up — the view is worth it.",
                "Soft skies and quiet evening vibes."
            ],
            hashtags: ["sunset", "sky", "goldenhour", "aesthetic", "cinematic"]
        ),
        TopicRule(
            key: "mountain",
            displayName: "Scenic Landscape",
            weight: 1.10,
            triggers: [
                "mountain", "hill", "valley", "canyon", "cliff", "volcano",
                "ridge", "landscape", "scenery", "countryside", "rural",
                "field", "meadow", "farm", "pasture"
            ],
            captions: [
                "Views that make you pause everything.",
                "Fresh air and wide open horizons.",
                "Escaping the noise for a quiet view.",
                "Peaceful scenery in every frame.",
                "Nature at its finest angle."
            ],
            hashtags: ["landscape", "nature", "travel", "scenic", "cinematic"]
        ),
        TopicRule(
            key: "plant",
            displayName: "Nature & Greenery",
            weight: 1.00,
            triggers: [
                "plant", "foliage", "leaf", "leaves", "tree", "forest",
                "jungle", "garden", "grass", "botanical", "palm", "bamboo",
                "moss", "fern", "shrub", "woodland", "branch"
            ],
            captions: [
                "Calm green tones and fresh air vibes.",
                "Slow aesthetic straight from nature.",
                "Peaceful greenery in every detail.",
                "Take a quiet pause with this view.",
                "Pure natural calm for your screen."
            ],
            hashtags: ["nature", "plants", "aesthetic", "peaceful", "greenery"]
        ),
        TopicRule(
            key: "city",
            displayName: "City & Street",
            weight: 1.05,
            triggers: [
                "city", "urban", "street", "building", "architecture",
                "skyscraper", "bridge", "downtown", "neon", "nightlife",
                "alley", "tower", "landmark", "road"
            ],
            captions: [
                "City rhythm captured in crisp motion.",
                "Urban frames with cinematic glow.",
                "Wandering through the city vibe.",
                "Street scenes that speak for themselves.",
                "Clean lights and modern energy."
            ],
            hashtags: ["city", "urban", "cinematic", "aesthetic", "street"]
        ),
        TopicRule(
            key: "sport",
            displayName: "Sports & Action",
            weight: 1.20,
            triggers: [
                "sport", "fitness", "gym", "workout", "running", "football",
                "soccer", "basketball", "badminton", "swimming", "surfing",
                "skate", "cycling", "boxing", "athlete"
            ],
            captions: [
                "All focus, all momentum.",
                "Clean movement and pure energy.",
                "Pushing the pace every single rep.",
                "Built through consistency and grit.",
                "Watch the form in crisp motion."
            ],
            hashtags: ["sports", "fitness", "motivation", "active", "energy"]
        ),
        TopicRule(
            key: "tech",
            displayName: "Tech & Setup",
            weight: 1.20,
            triggers: [
                "computer", "laptop", "keyboard", "screen", "monitor",
                "phone", "smartphone", "gaming", "console", "electronics",
                "desk", "workspace", "code", "coding", "software"
            ],
            captions: [
                "Clean visuals, sharp focus mode.",
                "Minimal setup, maximum flow.",
                "Crisp details straight from the screen.",
                "Late-night workflow hitting different.",
                "Smooth tech aesthetics on deck."
            ],
            hashtags: ["tech", "setup", "minimal", "aesthetic", "digital"]
        ),
        TopicRule(
            key: "music",
            displayName: "Music & Art",
            weight: 1.20,
            triggers: [
                "music", "guitar", "piano", "drum", "instrument", "concert",
                "stage", "art", "painting", "drawing", "craft", "sculpture",
                "microphone", "studio"
            ],
            captions: [
                "Feel the rhythm in every frame.",
                "Creative energy flowing effortlessly.",
                "Turn up the vibe and enjoy.",
                "Art and motion coming together.",
                "Pure sound and visual mood."
            ],
            hashtags: ["music", "art", "creative", "vibes", "aesthetic"]
        ),
        TopicRule(
            key: "people",
            displayName: "Lifestyle & Moments",
            weight: 0.90,
            triggers: [
                "person", "people", "portrait", "selfie", "face", "smile",
                "crowd", "fashion", "clothing", "outfit", "dance", "wedding",
                "family", "friends", "child"
            ],
            captions: [
                "Keeping it real in every frame.",
                "Good energy, clean visuals.",
                "Little moments worth remembering.",
                "Main-character vibe in crisp HD.",
                "Simple daily moments done right."
            ],
            hashtags: ["lifestyle", "vibes", "daily", "aesthetic", "moment"]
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

            var labelScores: [String: Double] = [:]
            var ocrWords: [String] = []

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
                        let results = classifyReq.results ?? []
                        for obs in results.prefix(14) where obs.confidence >= 0.12 {
                            let id = obs.identifier.lowercased()
                            let conf = Double(obs.confidence)
                            let prev = labelScores[id] ?? 0.0
                            if conf > prev {
                                labelScores[id] = conf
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
                }
            }

            let mood = analyzeMood(of: frames[0])
            let sortedLabels = labelScores.map { ($0.key, $0.value) }
                .sorted { $0.1 > $1.1 }
            let seed = abs(videoURL.lastPathComponent.hashValue ^ Int(Date().timeIntervalSince1970))

            return buildCaption(
                labels: sortedLabels,
                ocrWords: ocrWords,
                mood: mood,
                frameCount: frames.count,
                seed: seed
            )
        }.value
    }

    private static func extractFramesSync(from videoURL: URL) -> [CGImage] {
        let asset = AVURLAsset(url: videoURL)
        let durationSec = CMTimeGetSeconds(asset.duration)
        let fractions: [Double]
        if !durationSec.isFinite || durationSec <= 0.6 {
            fractions = [0.0]
        } else if durationSec < 2.5 {
            fractions = [0.25]
        } else {
            fractions = [0.25, 0.75]
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 384, height: 384)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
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
        var ranked: [(rule: TopicRule, score: Double)] = []
        let ocrSet = Set(ocrWords)
        let codeTokens: Set<String> = [
            "func", "const", "return", "import", "struct", "class",
            "async", "await", "swift", "python", "typescript"
        ]
        let hasCodeOCR = !ocrSet.isDisjoint(with: codeTokens)

        for rule in topicRules {
            var score = 0.0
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
                    score += conf * rule.weight
                }
            }
            if rule.key == "tech" && hasCodeOCR {
                score += 0.95
            }
            if score > 0.14 {
                ranked.append((rule: rule, score: score))
            }
        }
        ranked.sort { $0.score > $1.score }

        let captionText: String
        let categoryLabel: String
        var candidateTags: [String] = []

        if let primary = ranked.first?.rule {
            let idx = abs(seed) % primary.captions.count
            captionText = primary.captions[idx]
            categoryLabel = primary.displayName
            candidateTags.append(contentsOf: primary.hashtags.prefix(2))
            if ranked.count > 1 {
                candidateTags.append(contentsOf: ranked[1].rule.hashtags.prefix(2))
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
