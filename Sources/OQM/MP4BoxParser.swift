import Foundation

enum OQMError: LocalizedError {
    case invalidFile(String)
    case noAudioTrack
    case unsupportedAudio(String)
    case patchFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFile(let msg): return "OQM: \(msg)"
        case .noAudioTrack: return "OQM requires 1 stereo AAC-LC audio track."
        case .unsupportedAudio(let msg): return "OQM Audio: \(msg)"
        case .patchFailed(let msg): return "OQM Patch failed: \(msg)"
        }
    }
}

struct TopLevelMP4Box {
    let type: String
    let start: UInt64
    let size: UInt64
    let header: UInt64
    let isZeroLength: Bool
}

final class MP4Box {
    var type: String
    var payload: Data
    var children: [MP4Box]?

    init(type: String, payload: Data = Data(), children: [MP4Box]? = nil) {
        self.type = type
        self.payload = payload
        self.children = children
    }

    func deepCopy() -> MP4Box {
        if let children { return MP4Box(type: type, children: children.map { $0.deepCopy() }) }
        return MP4Box(type: type, payload: Data(payload))
    }

    func find(_ path: String...) -> MP4Box? { find(pathArray: path) }

    func find(pathArray: [String]) -> MP4Box? {
        guard let first = pathArray.first else { return self }
        guard let next = children?.first(where: { $0.type == first }) else { return nil }
        return pathArray.count == 1 ? next : next.find(pathArray: Array(pathArray.dropFirst()))
    }

    func findAll(_ type: String) -> [MP4Box] {
        (children ?? []).filter { $0.type == type }
    }

    func bodyData() -> Data {
        guard let children else { return payload }
        var out = Data()
        for child in children { out.append(child.serialize()) }
        return out
    }

    func serialize() -> Data {
        let body = bodyData()
        let total = UInt64(body.count) + 8
        let typeBytes = MP4Binary.fourccBytes(type)
        if total > 0xFFFF_FFFF {
            var out = Data(capacity: 16 + body.count)
            out.append(MP4Binary.packU32(1))
            out.append(typeBytes)
            out.append(MP4Binary.packU64(total + 8))
            out.append(body)
            return out
        }
        var out = Data(capacity: Int(total))
        out.append(MP4Binary.packU32(UInt32(total)))
        out.append(typeBytes)
        out.append(body)
        return out
    }
}

enum MP4Binary {
    static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "edts", "dinf"]

    static func fourccBytes(_ value: String) -> Data {
        var bytes = Array(value.utf8.prefix(4))
        while bytes.count < 4 { bytes.append(0x20) }
        return Data(bytes)
    }

    static func readFourCC(_ data: Data, at offset: Int) throws -> String {
        guard offset >= 0, offset + 4 <= data.count else { throw OQMError.invalidFile("Truncated FourCC header.") }
        let b = data.startIndex + offset
        return String(bytes: [data[b], data[b + 1], data[b + 2], data[b + 3]], encoding: .isoLatin1) ?? "????"
    }

    static func readU32(_ data: Data, at offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { throw OQMError.invalidFile("Truncated 32-bit header.") }
        let b = data.startIndex + offset
        return (UInt32(data[b]) << 24) | (UInt32(data[b + 1]) << 16) | (UInt32(data[b + 2]) << 8) | UInt32(data[b + 3])
    }

    static func readU64(_ data: Data, at offset: Int) throws -> UInt64 {
        let hi = UInt64(try readU32(data, at: offset))
        let lo = UInt64(try readU32(data, at: offset + 4))
        return (hi << 32) | lo
    }

    static func readInt(_ data: Data, at offset: Int, width: Int) throws -> UInt64 {
        if width == 8 { return try readU64(data, at: offset) }
        return UInt64(try readU32(data, at: offset))
    }

    static func packU32(_ value: UInt32) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    static func packU64(_ value: UInt64) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    static func packU32s(_ values: [UInt32]) -> Data {
        var out = Data(capacity: values.count * 4)
        for v in values { out.append(packU32(v)) }
        return out
    }

    static func writeInt(_ data: inout Data, at offset: Int, width: Int, value: UInt64) throws {
        guard offset >= 0, offset + width <= data.count else { throw OQMError.patchFailed("Write offset out of bounds.") }
        let start = data.startIndex + offset
        if width == 4 {
            guard value < 0xFFFF_FFFF else { throw OQMError.patchFailed("32-bit header value overflow.") }
            data.replaceSubrange(start..<(start + 4), with: packU32(UInt32(value)))
        } else {
            data.replaceSubrange(start..<(start + 8), with: packU64(value))
        }
    }

    static func readTopLevel(from handle: FileHandle, fileSize: UInt64) throws -> [TopLevelMP4Box] {
        var boxes: [TopLevelMP4Box] = []
        var pos: UInt64 = 0
        while pos + 8 <= fileSize {
            try handle.seek(toOffset: pos)
            guard let head = try handle.read(upToCount: Int(min(16, fileSize - pos))), head.count >= 8 else { break }
            let rawSize = try readU32(head, at: 0)
            let type = try readFourCC(head, at: 4)
            var header: UInt64 = 8
            var size = UInt64(rawSize)
            var isZero = false
            if rawSize == 1 {
                guard head.count >= 16 else { throw OQMError.invalidFile("Truncated 64-bit header.") }
                size = try readU64(head, at: 8)
                header = 16
            } else if rawSize == 0 {
                size = fileSize - pos
                isZero = true
            }
            guard size >= header, pos + size <= fileSize else { throw OQMError.invalidFile("Invalid box size for \(type).") }
            boxes.append(TopLevelMP4Box(type: type, start: pos, size: size, header: header, isZeroLength: isZero))
            pos += size
            if boxes.count >= 10_000 { throw OQMError.invalidFile("Top-level box count exceeded limit.") }
        }
        return boxes
    }

    static func parseStrict(_ data: Data, depth: Int = 0) throws -> [MP4Box] {
        guard depth < 16 else { throw OQMError.invalidFile("Box nesting depth exceeded.") }
        var result: [MP4Box] = []
        var pos = 0
        while pos < data.count {
            guard pos + 8 <= data.count else { throw OQMError.invalidFile("Truncated child box.") }
            let size = Int(try readU32(data, at: pos))
            let type = try readFourCC(data, at: pos + 4)
            guard size >= 8, pos + size <= data.count else { throw OQMError.invalidFile("Invalid child box size for \(type).") }
            let payload = Data(data[(data.startIndex + pos + 8)..<(data.startIndex + pos + size)])
            if containers.contains(type) {
                result.append(MP4Box(type: type, children: try parseStrict(payload, depth: depth + 1)))
            } else {
                result.append(MP4Box(type: type, payload: payload))
            }
            pos += size
        }
        return result
    }
}
