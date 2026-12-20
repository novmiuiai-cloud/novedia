import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import CoreText
import ImageIO
import Metal
import CoreML
import Vision
import UIKit

enum EnhancementMode: String, CaseIterable, Identifiable {
    case fastGPU = "Fast (GPU)"
    case aiRepair = "AI Repair"
    var id: String { rawValue }
}

enum OutputVideoCodec: String, CaseIterable, Identifiable, Sendable {
    case h264AntiLag = "h264"
    case hevcMax = "hevc"

    var id: String { rawValue }
    static let storageKey = "novedia_output_video_codec"

    static var saved: OutputVideoCodec {
        if let raw = UserDefaults.standard.string(forKey: storageKey),
           let parsed = OutputVideoCodec(rawValue: raw) {
            return parsed
        }
        return .h264AntiLag
    }

    var title: String {
        switch self {
        case .h264AntiLag: return "H.264 Anti-Lag"
        case .hevcMax: return "HEVC Max"
        }
    }

    var shortLabel: String {
        switch self {
        case .h264AntiLag: return "H.264"
        case .hevcMax: return "HEVC"
        }
    }

    var subtitle: String {
        switch self {
        case .h264AntiLag:
            return "Smooth TikTok playback • ~12 Mbps • 2s GOP (Recommended)"
        case .hevcMax:
            return "High-bitrate archive • ~24 Mbps • Max detail"
        }
    }

    var avCodecType: AVVideoCodecType {
        switch self {
        case .h264AntiLag: return .h264
        case .hevcMax: return .hevc
        }
    }

    var targetCeilingBps: Int {
        switch self {
        case .h264AntiLag: return 12_000_000
        case .hevcMax: return 24_000_000
        }
    }
}

struct VideoMetadata: Sendable {
    let fileName: String
    let fileSizeMB: Double
    let width: Int
    let height: Int
    let durationSec: Double
    let fps: Double
}

enum EnhancerError: LocalizedError {
    case noVideoTrack
    case cannotCreateWriter
    case cannotCreateReader
    case cancelled
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "No video track found."
        case .cannotCreateWriter: return "Failed to initialize video writer."
        case .cannotCreateReader: return "Failed to read video file."
        case .cancelled: return "Process cancelled."
        case .exportFailed(let msg): return "Render failed: \(msg)"
        }
    }
}

final class VideoEnhancer: @unchecked Sendable {
    private let ciContext: CIContext
    private var isCancelled = false
    private var visionModel: VNCoreMLModel?
    private let pauseCondition = NSCondition()
    private var isPausedForBackground = false
    private var isRenderingFrame = false
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid
    private var lifecycleObservers: [NSObjectProtocol] = []

    init() {
        let options: [CIContextOption: Any] = [
            .cacheIntermediates: false,
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull()
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: options)
        } else {
            self.ciContext = CIContext(options: options)
        }

        if let modelURL = Bundle.main.url(forResource: "RealESRGAN", withExtension: "mlmodelc") {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            if let mlModel = try? MLModel(contentsOf: modelURL, configuration: config),
               let vnModel = try? VNCoreMLModel(for: mlModel) {
                self.visionModel = vnModel
            }
        }
    }

    var hasCoreMLModel: Bool {
        visionModel != nil
    }

    func cancel() {
        pauseCondition.lock()
        isCancelled = true
        isPausedForBackground = false
        pauseCondition.broadcast()
        pauseCondition.unlock()
    }

    private func waitIfPaused() -> Bool {
        pauseCondition.lock()
        defer { pauseCondition.unlock() }
        while isPausedForBackground && !isCancelled { pauseCondition.wait() }
        return isCancelled
    }

    private func setPaused(_ paused: Bool) {
        pauseCondition.lock()
        isPausedForBackground = paused
        if !paused { pauseCondition.broadcast() }
        pauseCondition.unlock()
    }

    private func resumeFromBackground() -> Bool {
        pauseCondition.lock()
        let wasPaused = isPausedForBackground
        isPausedForBackground = false
        pauseCondition.broadcast()
        pauseCondition.unlock()
        return wasPaused
    }

    private func setRenderingFrame(_ active: Bool) {
        pauseCondition.lock()
        isRenderingFrame = active
        if !active { pauseCondition.broadcast() }
        pauseCondition.unlock()
    }

    private func waitForInFlightFrame(timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        pauseCondition.lock()
        while isRenderingFrame && Date() < deadline { pauseCondition.wait(until: deadline) }
        pauseCondition.unlock()
    }

    @MainActor
    private func endBackgroundTaskIfNeeded() {
        if bgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskID)
            bgTaskID = .invalid
        }
    }

    @MainActor
    private func startLifecycleMonitoring(onLog: @escaping @Sendable (String) -> Void) {
        stopLifecycleMonitoring()
        UIApplication.shared.isIdleTimerDisabled = true
        let nc = NotificationCenter.default
        let o1 = nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.setPaused(true)
            MainActor.assumeIsolated {
                if self.bgTaskID == .invalid {
                    self.bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "NovediaRenderPause") {
                        Task { @MainActor [weak self] in self?.endBackgroundTaskIfNeeded() }
                    }
                }
            }
            onLog("> App backgrounded: render paused...")
        }
        let o2 = nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.setPaused(true)
            self.waitForInFlightFrame(timeout: 1.5)
        }
        let o3 = nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let wasPaused = self.resumeFromBackground()
            MainActor.assumeIsolated { self.endBackgroundTaskIfNeeded() }
            if wasPaused { onLog("> App resumed: continuing render...") }
        }
        lifecycleObservers = [o1, o2, o3]
    }

    @MainActor
    private func stopLifecycleMonitoring() {
        for obs in lifecycleObservers { NotificationCenter.default.removeObserver(obs) }
        lifecycleObservers.removeAll()
        endBackgroundTaskIfNeeded()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func inspectVideo(url: URL) async throws -> VideoMetadata {
        let asset = AVURLAsset(url: url)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw EnhancerError.noVideoTrack
        }
        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let transformed = naturalSize.applying(transform)
        let w = Int(abs(transformed.width))
        let h = Int(abs(transformed.height))
        let duration = try await asset.load(.duration)
        let durSec = max(CMTimeGetSeconds(duration), 0.1)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.doubleValue ?? 0
        return VideoMetadata(
            fileName: url.lastPathComponent,
            fileSizeMB: bytes / (1_000_000.0),
            width: w,
            height: h,
            durationSec: durSec,
            fps: nominalFPS > 0 ? nominalFPS : 30.0
        )
    }

    private func cgOrientation(from transform: CGAffineTransform) -> CGImagePropertyOrientation {
        let angle = Int((atan2(transform.b, transform.a) * 180.0 / .pi).rounded())
        let norm = ((angle % 360) + 360) % 360
        let det = transform.a * transform.d - transform.b * transform.c
        let isMirrored = det < 0

        switch (norm, isMirrored) {
        case (90, false): return .right
        case (90, true): return .rightMirrored
        case (180, false): return .down
        case (180, true): return .downMirrored
        case (270, false): return .left
        case (270, true): return .leftMirrored
        case (_, true): return .upMirrored
        default: return .up
        }
    }

    private func makeWatermarkImage() -> CIImage? {
        let fontSize: CGFloat = 10.0
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.35)
        ]
        let attrStr = NSAttributedString(string: "novedia", attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let textHeight = ascent + descent

        let pad: CGFloat = 2.0
        let width = max(2, Int((textWidth + pad * 2).rounded(.up)))
        let height = max(2, Int((textHeight + pad * 2).rounded(.up)))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldSmoothFonts(true)

        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(line, ctx)

        guard let cgImg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cgImg, options: [.colorSpace: NSNull()])
    }

    private func alignToTarget(_ image: CIImage, width: Int, height: Int) -> CIImage {
        let targetBounds = CGRect(x: 0, y: 0, width: width, height: height)
        var aligned = image
        if aligned.extent.origin.x != 0 || aligned.extent.origin.y != 0 {
            aligned = aligned.transformed(by: CGAffineTransform(
                translationX: -aligned.extent.origin.x,
                y: -aligned.extent.origin.y
            ))
        }
        let w = aligned.extent.width
        let h = aligned.extent.height
        if w > 0 && h > 0 && (abs(w - CGFloat(width)) > 0.5 || abs(h - CGFloat(height)) > 0.5) {
            let sx = CGFloat(width) / w
            let sy = CGFloat(height) / h
            aligned = aligned.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        return aligned.cropped(to: targetBounds)
    }

    private func applyPunchyHDGrade(to image: CIImage) -> CIImage {
        var graded = image

        let curve = CIFilter.toneCurve()
        curve.inputImage = graded
        curve.point0 = CGPoint(x: 0.0, y: 0.0)
        curve.point1 = CGPoint(x: 0.24, y: 0.205)
        curve.point2 = CGPoint(x: 0.50, y: 0.505)
        curve.point3 = CGPoint(x: 0.76, y: 0.79)
        curve.point4 = CGPoint(x: 1.0, y: 1.0)
        if let out = curve.outputImage { graded = out }

        let vibrance = CIFilter.vibrance()
        vibrance.inputImage = graded
        vibrance.amount = 0.34
        if let out = vibrance.outputImage { graded = out }

        let colorCtrl = CIFilter.colorControls()
        colorCtrl.inputImage = graded
        colorCtrl.saturation = 1.14
        colorCtrl.contrast = 1.08
        colorCtrl.brightness = -0.005
        if let out = colorCtrl.outputImage { graded = out }

        return graded
    }

    private func applyDiagonalWatermark(
        to image: CIImage,
        watermark: CIImage,
        timeSec: Double,
        durationSec: Double,
        targetWidth: Int,
        targetHeight: Int
    ) -> CIImage {
        let tw = CGFloat(targetWidth)
        let th = CGFloat(targetHeight)
        let wmW = watermark.extent.width
        let wmH = watermark.extent.height

        // Kompensasi padding internal 2px agar tepi teks tepat 12px dari pinggir video
        let margin: CGFloat = 10.0

        // Core Image origin (0,0) di kiri-bawah:
        // Mulai: ujung kiri atas (startX, startY) -> Akhir: ujung kanan bawah (endX, endY)
        let startX = margin
        let endX = max(startX, tw - margin - wmW)
        let endY = margin
        let startY = max(endY, th - margin - wmH)

        let safeTime = timeSec.isFinite ? max(0.0, timeSec) : 0.0
        let progress = CGFloat(min(1.0, safeTime / max(durationSec, 0.001)))

        let px = (startX + (endX - startX) * progress).rounded()
        let py = (startY + (endY - startY) * progress).rounded()

        let moved = watermark.transformed(by: CGAffineTransform(translationX: px, y: py))
        return moved.composited(over: image)
    }

    private func runSingleTile(_ tile: CIImage) -> CIImage? {
        guard let visionModel else { return nil }
        let normalized = tile.transformed(by: CGAffineTransform(translationX: -tile.extent.origin.x, y: -tile.extent.origin.y))
        let rect = CGRect(origin: .zero, size: normalized.extent.size)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cgImg = ciContext.createCGImage(normalized, from: rect, format: .RGBA8, colorSpace: srgb) else {
            return nil
        }
        let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
        let request = VNCoreMLRequest(model: visionModel)
        request.imageCropAndScaleOption = .scaleFill
        try? handler.perform([request])
        if let result = request.results?.first as? VNPixelBufferObservation {
            return CIImage(cvPixelBuffer: result.pixelBuffer, options: [.colorSpace: NSNull()])
        }
        return nil
    }

    private func runSmartTiledAI(on image: CIImage, targetWidth: Int, targetHeight: Int) -> CIImage? {
        guard visionModel != nil else { return nil }
        let ext = image.extent
        let tw = CGFloat(targetWidth)
        let th = CGFloat(targetHeight)

        if ext.height >= ext.width {
            let halfH = ext.height / 2.0
            let bottomRect = CGRect(x: ext.minX, y: ext.minY, width: ext.width, height: halfH)
            let topRect = CGRect(x: ext.minX, y: ext.minY + halfH, width: ext.width, height: ext.height - halfH)

            guard let aiBottom = runSingleTile(image.cropped(to: bottomRect)),
                  let aiTop = runSingleTile(image.cropped(to: topRect)) else { return nil }

            let halfTargetH = th / 2.0
            let scaledBottom = aiBottom.transformed(by: CGAffineTransform(
                scaleX: tw / max(1, aiBottom.extent.width),
                y: halfTargetH / max(1, aiBottom.extent.height)
            ))
            let scaledTop = aiTop.transformed(by: CGAffineTransform(
                scaleX: tw / max(1, aiTop.extent.width),
                y: (th - halfTargetH) / max(1, aiTop.extent.height)
            )).transformed(by: CGAffineTransform(translationX: 0, y: halfTargetH))

            return scaledTop.composited(over: scaledBottom)
        } else {
            let halfW = ext.width / 2.0
            let leftRect = CGRect(x: ext.minX, y: ext.minY, width: halfW, height: ext.height)
            let rightRect = CGRect(x: ext.minX + halfW, y: ext.minY, width: ext.width - halfW, height: ext.height)

            guard let aiLeft = runSingleTile(image.cropped(to: leftRect)),
                  let aiRight = runSingleTile(image.cropped(to: rightRect)) else { return nil }

            let halfTargetW = tw / 2.0
            let scaledLeft = aiLeft.transformed(by: CGAffineTransform(
                scaleX: halfTargetW / max(1, aiLeft.extent.width),
                y: th / max(1, aiLeft.extent.height)
            ))
            let scaledRight = aiRight.transformed(by: CGAffineTransform(
                scaleX: (tw - halfTargetW) / max(1, aiRight.extent.width),
                y: th / max(1, aiRight.extent.height)
            )).transformed(by: CGAffineTransform(translationX: halfTargetW, y: 0))

            return scaledRight.composited(over: scaledLeft)
        }
    }

    func enhance(
        inputURL: URL,
        outputURL: URL,
        mode: EnhancementMode,
        codec: OutputVideoCodec = .h264AntiLag,
        onProgress: @escaping @Sendable (Double, Int, Int) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        pauseCondition.lock()
        isCancelled = false
        isPausedForBackground = false
        isRenderingFrame = false
        pauseCondition.unlock()
        try? FileManager.default.removeItem(at: outputURL)
        await startLifecycleMonitoring(onLog: onLog)
        defer { Task { @MainActor in self.stopLifecycleMonitoring() } }

        let asset = AVURLAsset(url: inputURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw EnhancerError.noVideoTrack
        }

        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let orientation = cgOrientation(from: preferredTransform)

        let transformedSize = naturalSize.applying(preferredTransform)
        let displayWidth = max(2.0, abs(transformedSize.width))
        let displayHeight = max(2.0, abs(transformedSize.height))

        let duration = try await asset.load(.duration)
        let durationSec = max(CMTimeGetSeconds(duration), 0.1)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let estTotalFrames = max(1, Int((durationSec * (nominalFPS > 0 ? nominalFPS : 30.0)).rounded()))

        let shortSide = min(displayWidth, displayHeight)
        let scaleFactor: CGFloat = shortSide > 0 ? (1080.0 / shortSide) : 1.0
        let targetWidth = max(2, Int((displayWidth * scaleFactor).rounded()) / 2 * 2)
        let targetHeight = max(2, Int((displayHeight * scaleFactor).rounded()) / 2 * 2)

        let maxBudgetBps = Int((95.0 * 8.0 * 1024.0 * 1024.0) / durationSec)
        let targetBitrate = min(codec.targetCeilingBps, max(4_000_000, maxBudgetBps))
        let effectiveFPS = min(60.0, max(24.0, nominalFPS > 0 ? nominalFPS : 30.0))
        let gopKeyFrameInterval = max(24, Int((effectiveFPS * 2.0).rounded()))
        let watermarkCI = makeWatermarkImage()
        onLog("> Target: \(targetWidth)×\(targetHeight) • \(codec.shortLabel) \(targetBitrate / 1_000_000) Mbps • GOP 2s")
        if mode == .aiRepair {
            if hasCoreMLModel {
                onLog("> Engine: CoreML Real-ESRGAN v3 [ANE OK]")
            } else {
                onLog("> Engine: AI Multi-Pass Detail [Metal Pro]")
            }
        } else {
            onLog("> Engine: Fast GPU Metal [OK]")
        }
        onLog("> Audio: \(audioTrack != nil ? "AAC 192kbps Stereo [SYNC]" : "No Audio")")
        onLog("> Starting render (\(estTotalFrames) frames)...")

        guard let reader = try? AVAssetReader(asset: asset) else {
            throw EnhancerError.cannotCreateReader
        }
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else {
            throw EnhancerError.cannotCreateWriter
        }

        let readerVideoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        readerVideoOutput.alwaysCopiesSampleData = false
        reader.add(readerVideoOutput)

        var compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: targetBitrate,
            AVVideoMaxKeyFrameIntervalKey: gopKeyFrameInterval,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0
        ]
        if codec == .h264AntiLag {
            compressionProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compressionProps[AVVideoAllowFrameReorderingKey] = true
        }
        let writerVideoSettings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: targetWidth,
            AVVideoHeightKey: targetHeight,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: compressionProps
        ]
        let writerVideoInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerVideoSettings)
        writerVideoInput.transform = .identity
        writerVideoInput.expectsMediaDataInRealTime = false

        let pixelBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: targetWidth,
            kCVPixelBufferHeightKey as String: targetHeight,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerVideoInput,
            sourcePixelBufferAttributes: pixelBufferAttrs
        )
        writer.add(writerVideoInput)

        var readerAudioOutput: AVAssetReaderTrackOutput?
        var writerAudioInput: AVAssetWriterInput?
        if let aTrack = audioTrack {
            let audioReadSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let rAudio = AVAssetReaderTrackOutput(track: aTrack, outputSettings: audioReadSettings)
            rAudio.alwaysCopiesSampleData = false
            if reader.canAdd(rAudio) {
                reader.add(rAudio)
                readerAudioOutput = rAudio
            }

            let audioWriteSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44100,
                AVEncoderBitRateKey: 192_000
            ]
            let wAudio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioWriteSettings)
            wAudio.expectsMediaDataInRealTime = false
            if writer.canAdd(wAudio) {
                writer.add(wAudio)
                writerAudioInput = wAudio
            }
        }

        writer.shouldOptimizeForNetworkUse = true
        guard reader.startReading(), writer.startWriting() else {
            throw EnhancerError.exportFailed(reader.error?.localizedDescription ?? writer.error?.localizedDescription ?? "Unknown")
        }
        writer.startSession(atSourceTime: .zero)

        let ciContext = self.ciContext
        let needsScale = (Int(displayWidth.rounded()) != targetWidth || Int(displayHeight.rounded()) != targetHeight)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            let videoQueue = DispatchQueue(label: "com.novmiui.novedia.video", qos: .userInitiated)
            let audioQueue = DispatchQueue(label: "com.novmiui.novedia.audio", qos: .userInitiated)

            var videoFinished = false
            var frameCount = 0
            group.enter()
            writerVideoInput.requestMediaDataWhenReady(on: videoQueue) {
                while writerVideoInput.isReadyForMoreMediaData && !videoFinished {
                    if self.waitIfPaused() {
                        videoFinished = true
                        writerVideoInput.markAsFinished()
                        reader.cancelReading()
                        group.leave()
                        return
                    }

                    self.setRenderingFrame(true)
                    guard let sampleBuffer = readerVideoOutput.copyNextSampleBuffer() else {
                        self.setRenderingFrame(false)
                        videoFinished = true
                        writerVideoInput.markAsFinished()
                        group.leave()
                        return
                    }

                    frameCount += 1
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    let ptsSec = CMTimeGetSeconds(pts)

                    autoreleasepool {
                        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                              let pool = adaptor.pixelBufferPool else { return }

                        var ciImage = CIImage(cvPixelBuffer: imageBuffer, options: [.colorSpace: NSNull()])
                        if orientation != .up {
                            ciImage = ciImage.oriented(orientation)
                            if ciImage.extent.origin != .zero {
                                ciImage = ciImage.transformed(by: CGAffineTransform(
                                    translationX: -ciImage.extent.origin.x,
                                    y: -ciImage.extent.origin.y
                                ))
                            }
                        }

                        if mode == .aiRepair {
                            if let aiOut = self.runSmartTiledAI(on: ciImage, targetWidth: targetWidth, targetHeight: targetHeight) {
                                var baseImg = ciImage

                                let preClean = CIFilter.noiseReduction()
                                preClean.inputImage = baseImg
                                preClean.noiseLevel = 0.008
                                preClean.sharpness = 0.35
                                if let out = preClean.outputImage { baseImg = out }

                                if needsScale {
                                    let lanczos = CIFilter.lanczosScaleTransform()
                                    lanczos.inputImage = baseImg
                                    lanczos.scale = Float(scaleFactor)
                                    lanczos.aspectRatio = 1.0
                                    if let out = lanczos.outputImage { baseImg = out }
                                }
                                baseImg = self.alignToTarget(baseImg, width: targetWidth, height: targetHeight)
                                let aiAligned = self.alignToTarget(aiOut, width: targetWidth, height: targetHeight)

                                let lumaBlend = CIFilter.luminosityBlendMode()
                                lumaBlend.inputImage = aiAligned
                                lumaBlend.backgroundImage = baseImg
                                let colorLockedAI = lumaBlend.outputImage ?? aiAligned

                                // Video resolusi rendah: restorasi AI kuat (0.62); video native 1080p: jaga tekstur mikro asli (0.22)
                                let aiWeight: Float = shortSide < 900.0 ? 0.62 : 0.22
                                let blend = CIFilter.dissolveTransition()
                                blend.inputImage = baseImg
                                blend.targetImage = colorLockedAI
                                blend.time = aiWeight
                                ciImage = blend.outputImage ?? baseImg

                                let microDetail = CIFilter.sharpenLuminance()
                                microDetail.inputImage = ciImage
                                microDetail.sharpness = 0.30
                                microDetail.radius = 0.65
                                if let out = microDetail.outputImage { ciImage = out }

                                let crispEdge = CIFilter.unsharpMask()
                                crispEdge.inputImage = ciImage
                                crispEdge.radius = 0.80
                                crispEdge.intensity = 0.56
                                if let out = crispEdge.outputImage { ciImage = out }

                                ciImage = self.applyPunchyHDGrade(to: ciImage)
                            } else {
                                let denoise = CIFilter.noiseReduction()
                                denoise.inputImage = ciImage
                                denoise.noiseLevel = 0.016
                                denoise.sharpness = 0.25
                                if let out = denoise.outputImage { ciImage = out }

                                if needsScale {
                                    let lanczos = CIFilter.lanczosScaleTransform()
                                    lanczos.inputImage = ciImage
                                    lanczos.scale = Float(scaleFactor)
                                    lanczos.aspectRatio = 1.0
                                    if let out = lanczos.outputImage { ciImage = out }
                                }

                                let unsharp = CIFilter.unsharpMask()
                                unsharp.inputImage = ciImage
                                unsharp.radius = 0.85
                                unsharp.intensity = 0.44
                                if let out = unsharp.outputImage { ciImage = out }

                                ciImage = self.applyPunchyHDGrade(to: ciImage)
                            }
                        } else {
                            let denoise = CIFilter.noiseReduction()
                            denoise.inputImage = ciImage
                            denoise.noiseLevel = 0.015
                            denoise.sharpness = 0.25
                            if let out = denoise.outputImage { ciImage = out }

                            if needsScale {
                                let lanczos = CIFilter.lanczosScaleTransform()
                                lanczos.inputImage = ciImage
                                lanczos.scale = Float(scaleFactor)
                                lanczos.aspectRatio = 1.0
                                if let out = lanczos.outputImage { ciImage = out }
                            }

                            let unsharp = CIFilter.unsharpMask()
                            unsharp.inputImage = ciImage
                            unsharp.radius = 0.85
                            unsharp.intensity = 0.42
                            if let out = unsharp.outputImage { ciImage = out }

                            ciImage = self.applyPunchyHDGrade(to: ciImage)
                        }

                        if let watermarkCI {
                            ciImage = self.applyDiagonalWatermark(
                                to: ciImage,
                                watermark: watermarkCI,
                                timeSec: ptsSec,
                                durationSec: durationSec,
                                targetWidth: targetWidth,
                                targetHeight: targetHeight
                            )
                        }

                        var outPixelBuffer: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPixelBuffer)
                        if let outBuf = outPixelBuffer {
                            let bounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
                            ciContext.render(ciImage.cropped(to: bounds), to: outBuf, bounds: bounds, colorSpace: nil)
                            adaptor.append(outBuf, withPresentationTime: pts)
                        }
                    }

                    self.setRenderingFrame(false)
                    let progress = min(0.95, max(0.0, ptsSec / durationSec))
                    onProgress(progress, frameCount, estTotalFrames)
                }
            }

            if let rAudio = readerAudioOutput, let wAudio = writerAudioInput {
                var audioFinished = false
                group.enter()
                wAudio.requestMediaDataWhenReady(on: audioQueue) {
                    while wAudio.isReadyForMoreMediaData && !audioFinished {
                        if self.waitIfPaused() {
                            audioFinished = true
                            wAudio.markAsFinished()
                            group.leave()
                            return
                        }

                        guard let audioSample = rAudio.copyNextSampleBuffer() else {
                            audioFinished = true
                            wAudio.markAsFinished()
                            group.leave()
                            return
                        }

                        wAudio.append(audioSample)
                    }
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                if self.isCancelled {
                    writer.cancelWriting()
                    continuation.resume(throwing: EnhancerError.cancelled)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }

        await writer.finishWriting()
        if writer.status == .failed {
            let rawErr = writer.error?.localizedDescription ?? "Video writer failed."
            if rawErr.localizedCaseInsensitiveContains("interrupted") {
                throw EnhancerError.exportFailed("Render interrupted by iOS after staying in the background too long. Keep Novedia open while processing.")
            }
            throw EnhancerError.exportFailed(rawErr)
        }

        let outAttrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let outMB = ((outAttrs?[.size] as? NSNumber)?.doubleValue ?? 0) / (1024.0 * 1024.0)
        onLog(String(format: "> Output: %.1f MB • %@ Complete [OK]", outMB, codec.shortLabel))
        onProgress(1.0, estTotalFrames, estTotalFrames)
    }
}
