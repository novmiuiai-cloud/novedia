import Foundation

struct SilentTailReport: Sendable {
    let tailFrames: Int
    let tailDurationSec: Double
    let sampleRate: Int
    let outputSizeMB: Double
}

enum SilentTailPatcher {
    private static let aacRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
    private static let silentFrame = Data([33, 16, 4, 96, 140, 28])
    private static let chunkBytes = 2 * 1024 * 1024

    private struct HeaderFields { let offset: Int; let width: Int; let duration: UInt64; let scale: UInt64 }
    private struct DescriptorSpan { let tag: UInt8; let start: Int; let end: Int }

    static func patch(inputURL: URL, outputURL: URL) throws -> SilentTailReport {
        try? FileManager.default.removeItem(at: outputURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: inputURL.path)
        guard let fileSize = (attrs[.size] as? NSNumber)?.uint64Value, fileSize >= 16 else {
            throw OQMError.invalidFile("Invalid input file size.")
        }

        let inHandle = try FileHandle(forReadingFrom: inputURL)
        defer { try? inHandle.close() }

        let top = try MP4Binary.readTopLevel(from: inHandle, fileSize: fileSize)
        guard let lastBox = top.last, lastBox.start + lastBox.size == fileSize,
              !top.contains(where: { ["moof", "sidx", "mfra", "ssix"].contains($0.type) }) else {
            throw OQMError.invalidFile("Unsupported MP4 layout or file already patched.")
        }

        let moovs = top.filter { $0.type == "moov" }
        let mdats = top.filter { $0.type == "mdat" }
        guard moovs.count == 1, !mdats.isEmpty, let moovInfo = moovs.first,
              moovInfo.header == 8, moovInfo.size <= 32 * 1024 * 1024 else {
            throw OQMError.invalidFile("Unsupported moov index structure.")
        }

        try inHandle.seek(toOffset: moovInfo.start)
        guard let moovRaw = try inHandle.read(upToCount: Int(moovInfo.size)),
              moovRaw.count == Int(moovInfo.size),
              let root = try MP4Binary.parseStrict(moovRaw).first, root.type == "moov" else {
            throw OQMError.invalidFile("Failed to read moov atom.")
        }

        let tracks = root.findAll("trak")
        func handler(_ trak: MP4Box) throws -> String {
            try MP4Binary.readFourCC(try need(trak, "mdia", "hdlr").payload, at: 8)
        }
        let videoTracks = try tracks.filter { try handler($0) == "vide" }
        let audioTracks = try tracks.filter { try handler($0) == "soun" }
        guard videoTracks.count == 1 else { throw OQMError.invalidFile("File must contain exactly 1 video track.") }
        guard audioTracks.count == 1 else {
            throw audioTracks.isEmpty ? OQMError.noAudioTrack : OQMError.unsupportedAudio("File contains more than 1 audio track.")
        }

        let audio = audioTracks[0]
        let media = try need(audio, "mdia")
        let minf = try need(media, "minf")
        let stbl = try need(minf, "stbl")

        let dref = try need(minf, "dinf", "dref").payload
        guard dref.count >= 8, try MP4Binary.readU32(dref, at: 0) == 0 else { throw OQMError.invalidFile("Invalid dref box.") }
        let refs = try MP4Binary.parseStrict(Data(dref[dref.startIndex.advanced(by: 8)...]))
        guard UInt32(refs.count) == (try MP4Binary.readU32(dref, at: 4)), !refs.isEmpty,
              try refs.allSatisfy({ ref in if ref.type != "url " { return false }; return (try MP4Binary.readU32(ref.payload, at: 0)) == 1 }) else {
            throw OQMError.invalidFile("External media references are not supported.")
        }

        let allowed: Set<String> = ["stsd", "stsz", "stsc", "stts", "stco", "co64", "sbgp", "sgpd", "subs", "free", "skip", "ctts", "stss", "stps", "sdtp", "stdp"]
        guard let stblChildren = stbl.children, stblChildren.allSatisfy({ allowed.contains($0.type) }) else {
            throw OQMError.unsupportedAudio("Audio stbl table contains unsupported atoms.")
        }

        let stsd = try need(stbl, "stsd")
        let (sampleRate, patchedStsd) = try patchAudioDescription(stsd)

        let stsz = try need(stbl, "stsz")
        let stszData = stsz.payload
        guard stszData.count >= 12, try MP4Binary.readU32(stszData, at: 0) == 0 else { throw OQMError.unsupportedAudio("Invalid stsz box.") }
        let uniform = try MP4Binary.readU32(stszData, at: 4)
        let samples = Int(try MP4Binary.readU32(stszData, at: 8))
        guard samples > 0, samples <= 5_000_000, stszData.count == 12 + (uniform != 0 ? 0 : samples * 4) else {
            throw OQMError.unsupportedAudio("Invalid stsz sample count.")
        }
        func sizeAt(_ i: Int) throws -> UInt32 { if uniform != 0 { return uniform }; return try MP4Binary.readU32(stszData, at: 12 + 4 * i) }

        let stsc = try need(stbl, "stsc")
        let runs = try tableCount(stsc, stride: 12)
        if stbl.find("stco") != nil && stbl.find("co64") != nil { throw OQMError.unsupportedAudio("Duplicate stco/co64 tables.") }
        let offsetsBox = try stbl.find("stco") ?? need(stbl, "co64")
        let oldWidth = offsetsBox.type == "co64" ? 8 : 4
        let chunks = try tableCount(offsetsBox, stride: oldWidth)
        func firstChunk(_ i: Int) throws -> UInt32 { try MP4Binary.readU32(stsc.payload, at: 8 + 12 * i) }
        guard runs > 0, chunks > 0, try firstChunk(0) == 1 else { throw OQMError.unsupportedAudio("Invalid audio chunks.") }
        for i in 0..<runs {
            let fc = try firstChunk(i)
            if i > 0 { guard fc > (try firstChunk(i - 1)) else { throw OQMError.unsupportedAudio("Invalid audio stsc chunk mapping.") } }
            guard fc <= UInt32(chunks),
                  try MP4Binary.readU32(stsc.payload, at: 12 + 12 * i) > 0,
                  try MP4Binary.readU32(stsc.payload, at: 16 + 12 * i) == 1 else {
                throw OQMError.unsupportedAudio("Invalid audio stsc chunk mapping.")
            }
        }

        var run = 0, sampled = 0
        for i in 0..<chunks {
            if run + 1 < runs, (try firstChunk(run + 1)) == UInt32(i + 1) { run += 1 }
            let n = Int(try MP4Binary.readU32(stsc.payload, at: 12 + 12 * run))
            guard sampled + n <= samples else { throw OQMError.unsupportedAudio("Total sample count exceeds stsz.") }
            var bytes: UInt64 = 0
            for _ in 0..<n {
                let sz = try sizeAt(sampled); sampled += 1
                guard sz > 0 else { throw OQMError.unsupportedAudio("Empty audio sample detected.") }
                bytes += UInt64(sz)
            }
            let at = try MP4Binary.readInt(offsetsBox.payload, at: 8 + i * oldWidth, width: oldWidth)
            guard mdats.contains(where: { at >= $0.start + $0.header && at + bytes <= $0.start + $0.size }) else {
                throw OQMError.unsupportedAudio("Audio chunk offset outside mdat.")
            }
        }
        guard sampled == samples else { throw OQMError.unsupportedAudio("Incomplete audio sample mapping.") }

        let stts = try need(stbl, "stts")
        let timingCount = try tableCount(stts, stride: 8)
        var timing: [(count: UInt32, delta: UInt32)] = []
        var audioDur: UInt64 = 0, timed = 0
        for i in 0..<timingCount {
            let c = try MP4Binary.readU32(stts.payload, at: 8 + 8 * i)
            let d = try MP4Binary.readU32(stts.payload, at: 12 + 8 * i)
            guard c > 0, d > 0 else { throw OQMError.unsupportedAudio("Timing stts tidak valid.") }
            timing.append((c, d)); timed += Int(c); audioDur += UInt64(c) * UInt64(d)
        }
        guard timed == samples else { throw OQMError.unsupportedAudio("Audio stts/stsz sample count mismatch.") }

        let mdhd = try need(media, "mdhd"), mvhd = try need(root, "mvhd"), tkhd = try need(audio, "tkhd")
        let ah = try headerFields(mdhd), mh = try headerFields(mvhd), th = try headerFields(tkhd)
        let durDiff = ah.duration >= audioDur ? ah.duration - audioDur : audioDur - ah.duration
        guard ah.scale > 0, mh.scale > 0, ah.duration > 0,
              durDiff <= UInt64(ceil(2048.0 * Double(ah.scale) / Double(sampleRate))),
              tkhd.payload.count > 3, (tkhd.payload[tkhd.payload.startIndex + 3] & 1) != 0, th.duration > 0 else {
            throw OQMError.unsupportedAudio("Inconsistent audio header duration.")
        }

        let tailFrames = max(10, Int(ceil(0.35 * Double(sampleRate) / 1024.0)))
        try updateOptionalTables(stblChildren, samples: samples, tailFrames: tailFrames)

        let audioTail = UInt64(floor(Double(tailFrames) * 1024.0 * Double(ah.scale) / Double(sampleRate)))
        let movieTail = UInt64((Double(audioTail) * Double(mh.scale) / Double(ah.scale)).rounded())
        guard movieTail > 0 else { throw OQMError.patchFailed("Silent tail duration is zero.") }

        let editExtra = try extendEditList(audio: audio, audioDur: audioDur, ah: ah, mh: mh, th: th, rate: sampleRate, movieTail: movieTail)
        var tkhdP = tkhd.payload; try MP4Binary.writeInt(&tkhdP, at: th.offset, width: th.width, value: th.duration + editExtra); tkhd.payload = tkhdP
        var mdhdP = mdhd.payload; try MP4Binary.writeInt(&mdhdP, at: ah.offset, width: ah.width, value: ah.duration + audioTail); mdhd.payload = mdhdP

        for i in 0..<tailFrames {
            let cur = UInt64(floor(Double(i + 1) * 1024.0 * Double(ah.scale) / Double(sampleRate)))
            let prev = UInt64(floor(Double(i) * 1024.0 * Double(ah.scale) / Double(sampleRate)))
            guard cur > prev, (cur - prev) <= 0xFFFF_FFFF else { throw OQMError.patchFailed("Invalid silent tail timing delta.") }
            let delta = UInt32(cur - prev)
            if timing.last?.delta == delta { timing[timing.count - 1].count += 1 } else { timing.append((1, delta)) }
        }
        var newStts = MP4Binary.packU32s([0, UInt32(timing.count)])
        for t in timing { newStts.append(MP4Binary.packU32s([t.count, t.delta])) }
        stts.payload = newStts

        var newStsz = MP4Binary.packU32s([0, 0, UInt32(samples + tailFrames)])
        for i in 0..<(samples + tailFrames) {
            newStsz.append(MP4Binary.packU32(i < samples ? (try sizeAt(i)) : UInt32(silentFrame.count)))
        }
        stsz.payload = newStsz

        let tailExtra = tailFrames - 8
        let firstOff = fileSize + 8
        let secondOff = firstOff + UInt64(tailExtra * silentFrame.count)
        let newWidth = (oldWidth == 8 || secondOff > 0xFFFF_FFFF) ? 8 : 4
        var newOff = MP4Binary.packU32s([0, UInt32(chunks + 2)])
        for i in 0..<(chunks + 2) {
            let val: UInt64; if i < chunks { val = try MP4Binary.readInt(offsetsBox.payload, at: 8 + i * oldWidth, width: oldWidth) } else { val = (i == chunks ? firstOff : secondOff) }
            newOff.append(newWidth == 8 ? MP4Binary.packU64(val) : MP4Binary.packU32(UInt32(val)))
        }
        offsetsBox.type = newWidth == 8 ? "co64" : "stco"
        offsetsBox.payload = newOff

        let oldStscTail = Data(stsc.payload[stsc.payload.startIndex.advanced(by: 8)...])
        func rebuildStsc(_ desc: UInt32) -> Data {
            var d = MP4Binary.packU32s([0, UInt32(runs + 2)])
            d.append(oldStscTail)
            d.append(MP4Binary.packU32s([UInt32(chunks + 1), UInt32(tailExtra), 1, UInt32(chunks + 2), 8, desc]))
            return d
        }
        stsc.payload = rebuildStsc(1)
        let cloned = audio.deepCopy()
        stsc.payload = rebuildStsc(2)
        stsd.payload = patchedStsd

        func idOff(_ b: MP4Box) -> Int { b.payload[b.payload.startIndex] == 1 ? 20 : 12 }
        let ids = try tracks.map { try MP4Binary.readU32(try need($0, "tkhd").payload, at: idOff(try need($0, "tkhd"))) }
        guard ids.allSatisfy({ $0 != 0 }), Set(ids).count == ids.count else { throw OQMError.invalidFile("Duplicate or zero track ID.") }
        let nextID = (ids.max() ?? 1) + 1
        let cTkhd = try need(cloned, "tkhd")
        var cTkhdP = cTkhd.payload; try MP4Binary.writeInt(&cTkhdP, at: idOff(cTkhd), width: 4, value: UInt64(nextID)); cTkhd.payload = cTkhdP

        var mvhdP = mvhd.payload
        let nextOff = mvhdP[mvhdP.startIndex] == 1 ? 108 : 96
        let oldNext = try MP4Binary.readU32(mvhdP, at: nextOff)
        try MP4Binary.writeInt(&mvhdP, at: nextOff, width: 4, value: max(UInt64(nextID) + 1, oldNext == 0xFFFF_FFFF ? 0 : UInt64(oldNext)))
        if mh.duration > 0 && !(mh.width == 4 && mh.duration == 0xFFFF_FFFF) {
            var longest = mh.duration
            for t in tracks {
                let f = try headerFields(try need(t, "tkhd"))
                if f.duration > 0 && !(f.width == 4 && f.duration == 0xFFFF_FFFF) { longest = max(longest, f.duration) }
            }
            try MP4Binary.writeInt(&mvhdP, at: mh.offset, width: mh.width, value: longest)
        }
        mvhd.payload = mvhdP

        guard var kids = root.children, let idx = kids.firstIndex(where: { $0 === audio }) else {
            throw OQMError.patchFailed("Failed to insert second audio track.")
        }
        kids.insert(cloned, at: idx + 1)
        root.children = kids

        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
            throw OQMError.patchFailed("Failed to create OQM output file.")
        }
        do {
            let outHandle = try FileHandle(forWritingTo: outputURL)
            defer { try? outHandle.close() }
            // True Faststart + Tight DTS Interleaving OQM: ftyp -> moov -> interleaved mdat -> silent mdat
            let prefixBoxes = top.filter { $0.type == "ftyp" }
            let bodyBoxes = top.filter { $0.start != moovInfo.start && $0.type != "ftyp" }
            let otherBodyBoxes = bodyBoxes.filter { $0.type != "mdat" && $0.type != "free" && $0.type != "wide" }
            let isHEVC = (moovRaw.range(of: Data("hvc1".utf8)) != nil) || (moovRaw.range(of: Data("hev1".utf8)) != nil)
            var customFtypData: Data? = nil
            if !isHEVC {
                var ftypPayload = Data("isom".utf8)
                ftypPayload.append(MP4Binary.packU32(512))
                ftypPayload.append(Data("isom".utf8))
                ftypPayload.append(Data("iso2".utf8))
                ftypPayload.append(Data("avc1".utf8))
                ftypPayload.append(Data("mp41".utf8))
                customFtypData = MP4Box(type: "ftyp", payload: ftypPayload).serialize()
            }
            let prefixSize: UInt64 = customFtypData.map { UInt64($0.count) } ?? prefixBoxes.reduce(UInt64(0)) { $0 + $1.size }
            let otherBodySize = otherBodyBoxes.reduce(UInt64(0)) { $0 + $1.size }

            struct InterleaveChunk {
                let origOffset: UInt64
                let length: UInt64
                let dtsSec: Double
                let isVideo: Bool
                let chunkIndex: Int
            }

            var trackTables: [(box: MP4Box, origWidth: Int, offsets: [UInt64])] = []
            var uniqueChunks: [InterleaveChunk] = []
            var seenOffsets: Set<UInt64> = []

            for trak in (root.children ?? []) where trak.type == "trak" {
                guard let mdia = trak.find("mdia"),
                      let mdhd = mdia.find("mdhd"),
                      let minf = mdia.find("minf"),
                      let stbl = minf.find("stbl"),
                      let stscBox = stbl.find("stsc"),
                      let stszBox = stbl.find("stsz"),
                      let sttsBox = stbl.find("stts"),
                      let offBox = stbl.find("stco") ?? stbl.find("co64") else { continue }

                var isVideoTrack = false
                if let hdlr = mdia.find("hdlr"), hdlr.payload.count >= 12 {
                    let hData = Data(hdlr.payload)
                    let hStart = hData.startIndex
                    let handlerType = String(bytes: hData[(hStart + 8)..<(hStart + 12)], encoding: .ascii)
                    isVideoTrack = (handlerType == "vide")
                }

                let mdhdData = Data(mdhd.payload)
                guard !mdhdData.isEmpty else { throw OQMError.patchFailed("Empty mdhd box.") }
                let mdhdVer = mdhdData[mdhdData.startIndex]
                let tsOff = (mdhdVer == 1) ? 20 : 12
                guard mdhdData.count >= tsOff + 4 else { throw OQMError.patchFailed("Truncated mdhd box.") }
                let timescale = try MP4Binary.readU32(mdhdData, at: tsOff)
                guard timescale > 0 else { throw OQMError.patchFailed("Invalid track timescale.") }

                let origWidth = (offBox.type == "co64") ? 8 : 4
                let p = Data(offBox.payload)
                guard p.count >= 8 else { throw OQMError.patchFailed("Invalid chunk offset table.") }
                let chunkCount = Int(try MP4Binary.readU32(p, at: 4))
                guard p.count >= 8 + chunkCount * origWidth else { throw OQMError.patchFailed("Truncated chunk offset table.") }
                var offsets: [UInt64] = []
                offsets.reserveCapacity(chunkCount)
                for i in 0..<chunkCount {
                    var v: UInt64 = 0
                    let base = 8 + i * origWidth
                    for b in 0..<origWidth {
                        v = (v << 8) | UInt64(p[p.startIndex + base + b])
                    }
                    offsets.append(v)
                }
                trackTables.append((offBox, origWidth, offsets))

                let stszData = Data(stszBox.payload)
                guard stszData.count >= 12 else { throw OQMError.patchFailed("Truncated stsz box.") }
                let fixedSampleSize = try MP4Binary.readU32(stszData, at: 4)
                let sampleCount = Int(try MP4Binary.readU32(stszData, at: 8))
                if fixedSampleSize == 0 {
                    guard stszData.count >= 12 + sampleCount * 4 else { throw OQMError.patchFailed("Truncated stsz table.") }
                }

                let stscData = Data(stscBox.payload)
                guard stscData.count >= 8 else { throw OQMError.patchFailed("Truncated stsc box.") }
                let stscCount = Int(try MP4Binary.readU32(stscData, at: 4))
                guard stscCount > 0, stscData.count >= 8 + stscCount * 12 else { throw OQMError.patchFailed("Truncated stsc table.") }
                var stscEntries: [(firstChunk: Int, spc: Int)] = []
                stscEntries.reserveCapacity(stscCount)
                for j in 0..<stscCount {
                    let fc = Int(try MP4Binary.readU32(stscData, at: 8 + j * 12))
                    let spc = Int(try MP4Binary.readU32(stscData, at: 12 + j * 12))
                    stscEntries.append((fc, spc))
                }

                let sttsData = Data(sttsBox.payload)
                guard sttsData.count >= 8 else { throw OQMError.patchFailed("Truncated stts box.") }
                let sttsCount = Int(try MP4Binary.readU32(sttsData, at: 4))
                guard sttsCount > 0, sttsData.count >= 8 + sttsCount * 8 else { throw OQMError.patchFailed("Truncated stts table.") }
                var sttsEntries: [(count: Int, delta: UInt32)] = []
                sttsEntries.reserveCapacity(sttsCount)
                for j in 0..<sttsCount {
                    let cnt = Int(try MP4Binary.readU32(sttsData, at: 8 + j * 8))
                    let dlt = try MP4Binary.readU32(sttsData, at: 12 + j * 8)
                    sttsEntries.append((cnt, dlt))
                }

                var stscIdx = 0
                var sampleIdx = 0
                var sttsIdx = 0
                var sttsRem = sttsEntries[0].count
                var currentDTS: UInt64 = 0

                for cIdx in 0..<chunkCount {
                    let chunkNum1 = cIdx + 1
                    while stscIdx + 1 < stscEntries.count && stscEntries[stscIdx + 1].firstChunk <= chunkNum1 {
                        stscIdx += 1
                    }
                    let spc = stscEntries[stscIdx].spc
                    let origOff = offsets[cIdx]
                    let dtsSec = Double(currentDTS) / Double(timescale)

                    var chunkLen: UInt64 = 0
                    if fixedSampleSize > 0 {
                        chunkLen = UInt64(spc) * UInt64(fixedSampleSize)
                    } else {
                        guard sampleIdx + spc <= sampleCount else { throw OQMError.patchFailed("Sample index overflow during interleaving.") }
                        for s in sampleIdx..<(sampleIdx + spc) {
                            chunkLen += UInt64(try MP4Binary.readU32(stszData, at: 12 + s * 4))
                        }
                    }
                    sampleIdx += spc

                    var rem = spc
                    while rem > 0 && sttsIdx < sttsEntries.count {
                        let take = min(rem, sttsRem)
                        currentDTS += UInt64(take) * UInt64(sttsEntries[sttsIdx].delta)
                        rem -= take
                        sttsRem -= take
                        if sttsRem == 0 {
                            sttsIdx += 1
                            if sttsIdx < sttsEntries.count {
                                sttsRem = sttsEntries[sttsIdx].count
                            }
                        }
                    }

                    if origOff < fileSize + 8 && !seenOffsets.contains(origOff) {
                        seenOffsets.insert(origOff)
                        uniqueChunks.append(InterleaveChunk(
                            origOffset: origOff,
                            length: chunkLen,
                            dtsSec: dtsSec,
                            isVideo: isVideoTrack,
                            chunkIndex: cIdx
                        ))
                    }
                }
            }
            guard !trackTables.isEmpty, !uniqueChunks.isEmpty else {
                throw OQMError.patchFailed("No track chunk offset tables found.")
            }

            uniqueChunks.sort { (a: InterleaveChunk, b: InterleaveChunk) -> Bool in
                if a.dtsSec != b.dtsSec { return a.dtsSec < b.dtsSec }
                if a.isVideo != b.isVideo { return !a.isVideo }
                return a.chunkIndex < b.chunkIndex
            }

            let silentByteLen = UInt64(silentFrame.count * tailFrames)
            let totalMdatPayload = uniqueChunks.reduce(UInt64(0)) { $0 + $1.length } + silentByteLen
            let mdatHeaderSize: UInt64 = (totalMdatPayload + 8 > 0xFFFF_FFFF) ? 16 : 8

            var moovData = root.serialize()
            var converged = false
            for _ in 0..<4 {
                let candidateSize = UInt64(moovData.count)
                let mdatPayloadStart = prefixSize + candidateSize + otherBodySize + mdatHeaderSize
                var offsetMap: [UInt64: UInt64] = [:]
                offsetMap.reserveCapacity(uniqueChunks.count)
                var cursor = mdatPayloadStart
                for uc in uniqueChunks {
                    offsetMap[uc.origOffset] = cursor
                    cursor += uc.length
                }
                let silentPayloadStart = cursor

                for entry in trackTables {
                    var remapped: [UInt64] = []
                    remapped.reserveCapacity(entry.offsets.count)
                    var maxVal: UInt64 = 0
                    for orig in entry.offsets {
                        let newVal: UInt64
                        if orig >= fileSize + 8 {
                            newVal = silentPayloadStart + (orig - (fileSize + 8))
                        } else if let mapped = offsetMap[orig] {
                            newVal = mapped
                        } else {
                            throw OQMError.patchFailed("Chunk offset not mapped during interleaving.")
                        }
                        if newVal > maxVal { maxVal = newVal }
                        remapped.append(newVal)
                    }
                    let outWidth = (entry.origWidth == 8 || maxVal > 0xFFFF_FFFF) ? 8 : 4
                    var buf = MP4Binary.packU32s([0, UInt32(remapped.count)])
                    buf.reserveCapacity(8 + remapped.count * outWidth)
                    for v in remapped {
                        buf.append(outWidth == 8 ? MP4Binary.packU64(v) : MP4Binary.packU32(UInt32(v)))
                    }
                    entry.box.type = outWidth == 8 ? "co64" : "stco"
                    entry.box.payload = buf
                }

                let nextData = root.serialize()
                if UInt64(nextData.count) == candidateSize {
                    moovData = nextData
                    converged = true
                    break
                }
                moovData = nextData
            }
            guard converged else { throw OQMError.patchFailed("Faststart moov size failed to converge.") }

            if let ftypOut = customFtypData {
                try outHandle.write(contentsOf: ftypOut)
            } else {
                for box in prefixBoxes {
                    try streamCopy(from: inHandle, to: outHandle, offset: box.start, length: box.size)
                }
            }
            try outHandle.write(contentsOf: moovData)
            for box in otherBodyBoxes {
                try streamCopy(from: inHandle, to: outHandle, offset: box.start, length: box.size)
            }
            if mdatHeaderSize == 8 {
                var mdatHdr = MP4Binary.packU32(UInt32(totalMdatPayload + 8))
                mdatHdr.append(Data("mdat".utf8))
                try outHandle.write(contentsOf: mdatHdr)
            } else {
                var mdatHdr = MP4Binary.packU32(1)
                mdatHdr.append(Data("mdat".utf8))
                mdatHdr.append(MP4Binary.packU64(totalMdatPayload + 16))
                try outHandle.write(contentsOf: mdatHdr)
            }
            for uc in uniqueChunks {
                if uc.length > 0 {
                    try streamCopy(from: inHandle, to: outHandle, offset: uc.origOffset, length: uc.length)
                }
            }
            var silence = Data(capacity: silentFrame.count * tailFrames)
            for _ in 0..<tailFrames { silence.append(silentFrame) }
            try outHandle.write(contentsOf: silence)
        }

        let outAttrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let outMB = ((outAttrs?[.size] as? NSNumber)?.doubleValue ?? 0) / (1024.0 * 1024.0)
        return SilentTailReport(tailFrames: tailFrames, tailDurationSec: Double(tailFrames * 1024) / Double(sampleRate), sampleRate: sampleRate, outputSizeMB: outMB)
    }

    private static func updateOptionalTables(_ children: [MP4Box], samples: Int, tailFrames: Int) throws {
        for item in children {
            var p = item.payload
            switch item.type {
            case "sbgp":
                guard !p.isEmpty, p[p.startIndex] == 0 || p[p.startIndex] == 1 else { throw OQMError.unsupportedAudio("Unsupported sbgp version.") }
                let h = p[p.startIndex] == 1 ? 12 : 8
                guard p.count >= h + 4 else { throw OQMError.unsupportedAudio("Truncated sbgp header.") }
                let groups = Int(try MP4Binary.readU32(p, at: h))
                guard p.count == h + 4 + groups * 8 else { throw OQMError.unsupportedAudio("Invalid sbgp table.") }
                var cov = 0; for g in 0..<groups { cov += Int(try MP4Binary.readU32(p, at: h + 4 + g * 8)) }
                guard cov <= samples else { throw OQMError.unsupportedAudio("sbgp sample coverage out of range.") }
                let extra = UInt32(samples - cov + tailFrames)
                if groups > 0, (try MP4Binary.readU32(p, at: p.count - 4)) == 0 {
                    let prev = try MP4Binary.readU32(p, at: p.count - 8)
                    try MP4Binary.writeInt(&p, at: p.count - 8, width: 4, value: UInt64(prev) + UInt64(extra))
                    item.payload = p
                } else {
                    var np = Data(p[p.startIndex..<p.startIndex.advanced(by: h)])
                    np.append(MP4Binary.packU32(UInt32(groups + 1)))
                    np.append(p[p.startIndex.advanced(by: h + 4)...])
                    np.append(MP4Binary.packU32s([extra, 0]))
                    item.payload = np
                }
            case "ctts":
                let n = try tableCount(item, stride: 8)
                var cov = 0
                for i in 0..<n {
                    cov += Int(try MP4Binary.readU32(p, at: 8 + i * 8))
                    guard try MP4Binary.readU32(p, at: 12 + i * 8) == 0 else { throw OQMError.unsupportedAudio("Unsupported non-zero audio ctts offset.") }
                }
                guard cov == samples else { throw OQMError.unsupportedAudio("Incomplete audio ctts table.") }
                var np = MP4Binary.packU32s([0, UInt32(n + 1)])
                np.append(p[p.startIndex.advanced(by: 8)...]); np.append(MP4Binary.packU32s([UInt32(tailFrames), 0]))
                item.payload = np
            case "stss", "stps":
                let n = try tableCount(item, stride: 4)
                var prev: UInt32 = 0
                for i in 0..<n {
                    let v = try MP4Binary.readU32(p, at: 8 + i * 4)
                    guard v > prev, Int(v) <= samples else { throw OQMError.unsupportedAudio("Invalid audio sync table.") }
                    prev = v
                }
                var np = MP4Binary.packU32s([0, UInt32(n + tailFrames)])
                np.append(p[p.startIndex.advanced(by: 8)...])
                for i in 0..<tailFrames { np.append(MP4Binary.packU32(UInt32(samples + i + 1))) }
                item.payload = np
            case "sdtp", "stdp":
                let stride = item.type == "sdtp" ? 1 : 2
                guard p.count == 4 + stride * samples else { throw OQMError.unsupportedAudio("Invalid audio dependency table.") }
                p.append(Data(count: stride * tailFrames)); item.payload = p
            default: break
            }
        }
    }

    private static func extendEditList(audio: MP4Box, audioDur: UInt64, ah: HeaderFields, mh: HeaderFields, th: HeaderFields, rate: Int, movieTail: UInt64) throws -> UInt64 {
        var extra = movieTail
        guard let edts = audio.find("edts") else {
            let exp = UInt64((Double(audioDur) * Double(mh.scale) / Double(ah.scale)).rounded())
            guard (th.duration >= exp ? th.duration - exp : exp - th.duration) <= 1 else { throw OQMError.unsupportedAudio("Inconsistent untrimmed audio duration.") }
            return extra
        }
        let elst = try need(edts, "elst")
        var p = elst.payload
        guard !p.isEmpty, p[p.startIndex] == 0 || p[p.startIndex] == 1 else { throw OQMError.unsupportedAudio("Unsupported elst version.") }
        let w = p[p.startIndex] == 1 ? 8 : 4, count = Int(try MP4Binary.readU32(p, at: 4)), stride = 2 * w + 4
        guard (count == 1 || count == 2), p.count == 8 + count * stride else { throw OQMError.unsupportedAudio("Unsupported audio edit list structure.") }
        let at = 8 + (count - 1) * stride
        let seg = try MP4Binary.readInt(p, at: at, width: w), mTime = try MP4Binary.readInt(p, at: at + w, width: w)
        guard try MP4Binary.readU32(p, at: at + 2 * w) == 65536 else { throw OQMError.unsupportedAudio("Audio edit list rate is not 1.0.") }
        var emptySeg: UInt64 = 0
        if count == 2 {
            let s = p.startIndex.advanced(by: 8 + w)
            guard p[s..<s.advanced(by: w)].allSatisfy({ $0 == 0xFF }), try MP4Binary.readU32(p, at: 8 + 2 * w) == 65536 else {
                throw OQMError.unsupportedAudio("Unsupported empty edit in elst.")
            }
            emptySeg = try MP4Binary.readInt(p, at: 8, width: w)
        }
        let expDur = seg + emptySeg
        guard (th.duration >= expDur ? th.duration - expDur : expDur - th.duration) <= 1, audioDur >= mTime else {
            throw OQMError.unsupportedAudio("Audio elst does not match tkhd duration.")
        }
        let diff = Int64(audioDur - mTime) * Int64(mh.scale) - Int64(seg) * Int64(ah.scale)
        guard abs(diff) <= Int64(ceil(2048.0 * Double(ah.scale) / Double(rate))) * Int64(mh.scale) else {
            throw OQMError.unsupportedAudio("Audio priming trim exceeds limit.")
        }
        if diff > 0 { extra += UInt64((diff + Int64(ah.scale) - 1) / Int64(ah.scale)) }
        try MP4Binary.writeInt(&p, at: at, width: w, value: seg + extra)
        elst.payload = p
        return extra
    }

    private static func streamCopy(from r: FileHandle, to w: FileHandle, offset: UInt64, length: UInt64) throws {
        guard length > 0 else { return }
        try r.seek(toOffset: offset)
        var rem = length
        while rem > 0 {
            try autoreleasepool {
                guard let buf = try r.read(upToCount: Int(min(UInt64(chunkBytes), rem))), !buf.isEmpty else {
                    throw OQMError.patchFailed("Unexpected EOF while streaming mdat.")
                }
                try w.write(contentsOf: buf)
                rem -= UInt64(buf.count)
            }
        }
    }

    private static func need(_ box: MP4Box, _ path: String...) throws -> MP4Box {
        guard let b = box.find(pathArray: path) else { throw OQMError.invalidFile("Missing MP4 atom: \(path.joined(separator: "/")).") }
        return b
    }

    private static func tableCount(_ box: MP4Box, stride: Int) throws -> Int {
        let b = box.payload
        guard b.count >= 8, try MP4Binary.readU32(b, at: 0) == 0 else { throw OQMError.unsupportedAudio("Invalid \(box.type) header.") }
        let n = Int(try MP4Binary.readU32(b, at: 4))
        guard n <= 5_000_000, b.count == 8 + n * stride else { throw OQMError.unsupportedAudio("Invalid \(box.type) table length.") }
        return n
    }

    private static func headerFields(_ box: MP4Box) throws -> HeaderFields {
        let b = box.payload
        guard !b.isEmpty, b[b.startIndex] == 0 || b[b.startIndex] == 1 else { throw OQMError.invalidFile("Unsupported \(box.type) version.") }
        let v1 = b[b.startIndex] == 1, w = v1 ? 8 : 4, isTkhd = box.type == "tkhd"
        let off = isTkhd ? (v1 ? 28 : 20) : (v1 ? 24 : 16)
        let dur = try MP4Binary.readInt(b, at: off, width: w); let sc: UInt64 = isTkhd ? 0 : UInt64(try MP4Binary.readU32(b, at: off - 4)); return HeaderFields(offset: off, width: w, duration: dur, scale: sc)
    }

    private static func readDesc(_ d: Data, start: Int, limit: Int? = nil) throws -> DescriptorSpan {
        let endLim = limit ?? d.count
        guard start >= 0, start < endLim else { throw OQMError.unsupportedAudio("Missing AAC esds descriptor.") }
        let tag = d[d.startIndex + start]; var pos = start + 1, len = 0
        for _ in 0..<4 {
            guard pos < endLim else { throw OQMError.unsupportedAudio("Truncated AAC esds descriptor.") }
            let v = Int(d[d.startIndex + pos]); pos += 1; len = len * 128 + (v & 0x7F)
            if (v & 0x80) == 0 {
                guard pos + len <= endLim else { throw OQMError.unsupportedAudio("Invalid AAC descriptor length.") }
                return DescriptorSpan(tag: tag, start: pos, end: pos + len)
            }
        }
        throw OQMError.unsupportedAudio("Invalid AAC descriptor format.")
    }

    private static func packDesc(_ tag: UInt8, _ payload: Data) -> Data {
        let l = payload.count
        var out = Data([tag, UInt8(0x80 | ((l >> 21) & 0x7F)), UInt8(0x80 | ((l >> 14) & 0x7F)), UInt8(0x80 | ((l >> 7) & 0x7F)), UInt8(l & 0x7F)])
        out.append(payload); return out
    }

    private static func patchAudioDescription(_ stsd: MP4Box) throws -> (Int, Data) {
        let data = stsd.payload
        guard data.count >= 44, try MP4Binary.readU32(data, at: 0) == 0, try MP4Binary.readU32(data, at: 4) == 1 else {
            throw OQMError.unsupportedAudio("Unsupported audio stsd description.")
        }
        let sample = Data(data[data.startIndex.advanced(by: 8)...])
        guard try MP4Binary.readFourCC(sample, at: 4) == "mp4a", Int(try MP4Binary.readU32(sample, at: 0)) == sample.count,
              sample.count >= 36, sample[16] == 0, sample[17] == 0, sample[24] == 0, sample[25] == 2 else {
            throw OQMError.unsupportedAudio("Audio must be unencrypted stereo AAC.")
        }
        let entries = try MP4Binary.parseStrict(Data(sample[36...]))
        guard let esds = entries.first(where: { $0.type == "esds" }), !entries.contains(where: { $0.type == "sinf" || $0.type == "wave" }) else {
            throw OQMError.unsupportedAudio("Unsupported AAC esds box.")
        }
        let e = esds.payload
        guard e.count >= 4, try MP4Binary.readU32(e, at: 0) == 0 else { throw OQMError.unsupportedAudio("Unsupported esds flags.") }
        let dec = try readDesc(e, start: 4)
        guard dec.tag == 3, dec.end - dec.start >= 3, e[e.startIndex + dec.start + 2] == 0 else { throw OQMError.unsupportedAudio("Unsupported ES descriptor.") }

        var rateIdx = -1, rebuilt = Data(), pos = dec.start + 3
        while pos < dec.end {
            let item = try readDesc(e, start: pos, limit: dec.end)
            if item.tag != 4 {
                rebuilt.append(e[e.startIndex.advanced(by: pos)..<e.startIndex.advanced(by: item.end)])
            } else {
                guard item.end - item.start >= 13, e[e.startIndex + item.start] == 64 else { throw OQMError.unsupportedAudio("Audio codec must be AAC.") }
                var nested = Data(), at = item.start + 13
                while at < item.end {
                    let sub = try readDesc(e, start: at, limit: item.end)
                    if sub.tag != 5 {
                        nested.append(e[e.startIndex.advanced(by: at)..<e.startIndex.advanced(by: sub.end)])
                    } else {
                        let cfg = Data(e[e.startIndex.advanced(by: sub.start)..<e.startIndex.advanced(by: sub.end)])
                        guard rateIdx < 0, cfg.count >= 2, (cfg[0] >> 3) == 2, (cfg[1] & 127) == 16 else { throw OQMError.unsupportedAudio("Audio must be stereo AAC-LC.") }
                        rateIdx = Int(((cfg[0] & 7) << 1) | (cfg[1] >> 7))
                        guard rateIdx < aacRates.count else { throw OQMError.unsupportedAudio("Unrecognized AAC sample rate.") }
                        let extraBits = cfg.dropFirst(2).map { (byte: UInt8) -> String in let b = String(byte, radix: 2); return String(repeating: "0", count: max(0, 8 - b.count)) + b }.joined()
                        guard !extraBits.contains("1") || (extraBits.hasPrefix("0101011011100101") && extraBits.dropFirst(16).allSatisfy({ $0 == "0" })) else {
                            throw OQMError.unsupportedAudio("Unsupported AAC configuration.")
                        }
                        let rBinRaw = String(rateIdx, radix: 2); let rBin = String(repeating: "0", count: max(0, 4 - rBinRaw.count)) + rBinRaw
                        var bits = "00010" + rBin + "0000000000001" + rBin + "00000001000000000000000010000"
                        if bits.count % 8 != 0 { bits += String(repeating: "0", count: 8 - bits.count % 8) }
                        bits += "00000000"
                        var cfgBytes = Data(), idx = bits.startIndex
                        while idx < bits.endIndex {
                            let nxt = bits.index(idx, offsetBy: 8)
                            cfgBytes.append(UInt8(bits[idx..<nxt], radix: 2) ?? 0); idx = nxt
                        }
                        nested.append(packDesc(5, cfgBytes))
                    }
                    at = sub.end
                }
                var dcd = Data(e[e.startIndex.advanced(by: item.start)..<e.startIndex.advanced(by: item.start + 13)])
                dcd.append(nested); rebuilt.append(packDesc(4, dcd))
            }
            pos = item.end
        }
        guard rateIdx >= 0 else { throw OQMError.unsupportedAudio("Missing AAC AudioSpecificConfig.") }
        var esBody = Data(e[e.startIndex.advanced(by: dec.start)..<e.startIndex.advanced(by: dec.start + 3)]); esBody.append(rebuilt)
        var newEsds = Data(e[e.startIndex..<e.startIndex.advanced(by: 4)]); newEsds.append(packDesc(3, esBody)); newEsds.append(e[e.startIndex.advanced(by: dec.end)...])
        esds.payload = newEsds

        var rep = Data(sample[8..<36]); for ent in entries { rep.append(ent.serialize()) }
        var outStsd = MP4Binary.packU32s([0, 2]); outStsd.append(sample); outStsd.append(MP4Box(type: "mp4a", payload: rep).serialize())
        return (aacRates[rateIdx], outStsd)
    }
}
