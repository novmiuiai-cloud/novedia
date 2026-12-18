import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

extension UTType {
    static let cubeLUT = UTType(filenameExtension: "cube") ?? .data
}

struct SavedLUT: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let url: URL
}

struct ParsedLUT: @unchecked Sendable {
    let name: String
    let dimension: Int
    let cubeData: Data
}

enum LUTError: LocalizedError {
    case invalidFormat(String)
    case readFailed

    var errorDescription: String? {
        switch self {
        case .invalidFormat(let reason): return "Format LUT tidak valid: \(reason)"
        case .readFailed: return "Gagal membaca file .cube."
        }
    }
}

enum LUTManager {
    static var lutsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("LUTs", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func listSavedLUTs() -> [SavedLUT] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: lutsDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map { url in
                SavedLUT(
                    id: url.lastPathComponent,
                    name: url.deletingPathExtension().lastPathComponent,
                    url: url
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func importLUT(from sourceURL: URL) throws -> SavedLUT {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        // Validasi isi file .cube sebelum disimpan permanen
        _ = try parseCube(url: sourceURL)

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let cleanName = baseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "CustomLUT" : baseName
        let destURL = lutsDirectory.appendingPathComponent("\(cleanName).cube")

        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: sourceURL, to: destURL)

        return SavedLUT(id: destURL.lastPathComponent, name: cleanName, url: destURL)
    }

    static func deleteLUT(_ lut: SavedLUT) {
        try? FileManager.default.removeItem(at: lut.url)
    }

    static func parseCube(url: URL) throws -> ParsedLUT {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw LUTError.readFailed
        }

        var size = 0
        var values: [(Float, Float, Float)] = []
        values.reserveCapacity(33 * 33 * 33)

        content.enumerateLines { rawLine, _ in
            let noComment: Substring
            if let hashIdx = rawLine.firstIndex(of: "#") {
                noComment = rawLine[..<hashIdx]
            } else {
                noComment = Substring(rawLine)
            }
            let trimmed = noComment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }

            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard !parts.isEmpty else { return }

            let first = parts[0].uppercased()
            if first == "LUT_3D_SIZE", parts.count >= 2, let n = Int(parts[1]) {
                size = n
                return
            }
            if first == "TITLE" || first == "DOMAIN_MIN" || first == "DOMAIN_MAX" || first == "LUT_1D_SIZE" {
                return
            }

            if parts.count >= 3,
               let r = Float(parts[0]),
               let g = Float(parts[1]),
               let b = Float(parts[2]) {
                values.append((
                    min(max(r, 0.0), 1.0),
                    min(max(g, 0.0), 1.0),
                    min(max(b, 0.0), 1.0)
                ))
            }
        }

        guard size >= 2 else {
            throw LUTError.invalidFormat("LUT_3D_SIZE tidak ditemukan (hanya mendukung 3D .cube).")
        }
        let expectedCount = size * size * size
        guard values.count == expectedCount else {
            throw LUTError.invalidFormat("Jumlah data (\(values.count)) tidak cocok dengan ukuran \(size)³.")
        }

        // CoreImage CIColorCube iOS mendukung maks dimensi 64; jika 65+ lakukan resample trilinear ke 33
        let finalSize: Int
        let finalValues: [(Float, Float, Float)]
        if size > 64 {
            finalSize = 33
            finalValues = resampleTrilinear(values: values, fromSize: size, toSize: finalSize)
        } else {
            finalSize = size
            finalValues = values
        }

        var floats = [Float](repeating: 1.0, count: finalSize * finalSize * finalSize * 4)
        for i in 0..<finalValues.count {
            let base = i * 4
            floats[base] = finalValues[i].0
            floats[base + 1] = finalValues[i].1
            floats[base + 2] = finalValues[i].2
            floats[base + 3] = 1.0
        }

        let cubeData = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return ParsedLUT(
            name: url.deletingPathExtension().lastPathComponent,
            dimension: finalSize,
            cubeData: cubeData
        )
    }

    private static func resampleTrilinear(
        values: [(Float, Float, Float)],
        fromSize s: Int,
        toSize t: Int
    ) -> [(Float, Float, Float)] {
        var result: [(Float, Float, Float)] = []
        result.reserveCapacity(t * t * t)

        func sample(_ r: Int, _ g: Int, _ b: Int) -> (Float, Float, Float) {
            return values[(b * s + g) * s + r]
        }

        func lerp(_ a: (Float, Float, Float), _ b: (Float, Float, Float), _ f: Float) -> (Float, Float, Float) {
            return (
                a.0 + (b.0 - a.0) * f,
                a.1 + (b.1 - a.1) * f,
                a.2 + (b.2 - a.2) * f
            )
        }

        let scale = Float(s - 1) / Float(t - 1)
        for tb in 0..<t {
            let sb = Float(tb) * scale
            let b0 = Int(sb)
            let b1 = min(b0 + 1, s - 1)
            let db = sb - Float(b0)

            for tg in 0..<t {
                let sg = Float(tg) * scale
                let g0 = Int(sg)
                let g1 = min(g0 + 1, s - 1)
                let dg = sg - Float(g0)

                for tr in 0..<t {
                    let sr = Float(tr) * scale
                    let r0 = Int(sr)
                    let r1 = min(r0 + 1, s - 1)
                    let dr = sr - Float(r0)

                    let c000 = sample(r0, g0, b0)
                    let c100 = sample(r1, g0, b0)
                    let c010 = sample(r0, g1, b0)
                    let c110 = sample(r1, g1, b0)
                    let c001 = sample(r0, g0, b1)
                    let c101 = sample(r1, g0, b1)
                    let c011 = sample(r0, g1, b1)
                    let c111 = sample(r1, g1, b1)

                    let c00 = lerp(c000, c100, dr)
                    let c10 = lerp(c010, c110, dr)
                    let c01 = lerp(c001, c101, dr)
                    let c11 = lerp(c011, c111, dr)

                    let c0 = lerp(c00, c10, dg)
                    let c1 = lerp(c01, c11, dg)
                    result.append(lerp(c0, c1, db))
                }
            }
        }
        return result
    }

    static func applyLUT(to image: CIImage, lut: ParsedLUT, intensity: Double) -> CIImage {
        let clamped = min(max(intensity, 0.0), 1.0)
        guard clamped > 0.001 else { return image }

        let cubeFilter = CIFilter.colorCube()
        cubeFilter.inputImage = image
        cubeFilter.cubeDimension = Float(lut.dimension)
        cubeFilter.cubeData = lut.cubeData

        guard let lutOut = cubeFilter.outputImage else { return image }
        if clamped >= 0.999 {
            return lutOut
        }

        let blend = CIFilter.dissolveTransition()
        blend.inputImage = image
        blend.targetImage = lutOut
        blend.time = Float(clamped)
        return blend.outputImage ?? lutOut
    }
}
