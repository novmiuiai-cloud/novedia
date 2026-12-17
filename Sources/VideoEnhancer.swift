import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal

enum EnhancerError: LocalizedError {
    case noVideoTrack
    case cannotCreateWriter
    case cannotCreateReader
    case cancelled
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "Track video tidak ditemukan."
        case .cannotCreateWriter: return "Gagal menyiapkan writer video."
        case .cannotCreateReader: return "Gagal membaca file video."
        case .cancelled: return "Proses dibatalkan."
        case .exportFailed(let msg): return "Gagal render: \(msg)"
        }
    }
}

final class VideoEnhancer: @unchecked Sendable {
    private let ciContext: CIContext
    private var isCancelled = false

    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            self.ciContext = CIContext(options: [.cacheIntermediates: false])
        }
    }

    func cancel() {
        isCancelled = true
    }

    func enhanceFastGPU(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        isCancelled = false
        try? FileManager.default.removeItem(at: outputURL)

        let asset = AVURLAsset(url: inputURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw EnhancerError.noVideoTrack
        }

        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let duration = try await asset.load(.duration)
        let durationSec = max(CMTimeGetSeconds(duration), 0.1)

        // Hitung ukuran target (sisi pendek maksimal 1080px, bilangan genap)
        let shortSide = min(naturalSize.width, naturalSize.height)
        let scaleFactor: CGFloat = shortSide > 0 ? (1080.0 / shortSide) : 1.0
        let targetWidth = max(2, Int((naturalSize.width * scaleFactor).rounded()) / 2 * 2)
        let targetHeight = max(2, Int((naturalSize.height * scaleFactor).rounded()) / 2 * 2)

        // Hitung bitrate dinamis (maks 30 Mbps, target aman <= 95 MB)
        let maxBudgetBps = Int((95.0 * 8.0 * 1024.0 * 1024.0) / durationSec)
        let targetBitrate = min(30_000_000, max(4_000_000, maxBudgetBps))

        guard let reader = try? AVAssetReader(asset: asset) else {
            throw EnhancerError.cannotCreateReader
        }
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else {
            throw EnhancerError.cannotCreateWriter
        }

        // Video Reader
        let readerVideoSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let readerVideoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerVideoSettings)
        readerVideoOutput.alwaysCopiesSampleData = false
        reader.add(readerVideoOutput)

        // Video Writer
        let writerVideoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: targetWidth,
            AVVideoHeightKey: targetHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: targetBitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let writerVideoInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerVideoSettings)
        writerVideoInput.transform = preferredTransform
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

        // Audio Pass-through (100% Lossless)
        var readerAudioOutput: AVAssetReaderTrackOutput?
        var writerAudioInput: AVAssetWriterInput?
        if let aTrack = audioTrack {
            let rAudio = AVAssetReaderTrackOutput(track: aTrack, outputSettings: nil)
            rAudio.alwaysCopiesSampleData = false
            if reader.canAdd(rAudio) {
                reader.add(rAudio)
                readerAudioOutput = rAudio
            }
            let wAudio = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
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
        let needsScale = (Int(naturalSize.width) != targetWidth || Int(naturalSize.height) != targetHeight)

        try await Task.detached(priority: .userInitiated) {
            // Proses Video Frame-by-Frame (Hemat RAM)
            while reader.status == .reading {
                if self.isCancelled {
                    reader.cancelReading()
                    writer.cancelWriting()
                    throw EnhancerError.cancelled
                }

                if !writerVideoInput.isReadyForMoreMediaData {
                    Thread.sleep(forTimeInterval: 0.005)
                    continue
                }

                guard let sampleBuffer = readerVideoOutput.copyNextSampleBuffer() else {
                    break
                }

                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

                autoreleasepool {
                    guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                          let pool = adaptor.pixelBufferPool else { return }

                    var ciImage = CIImage(cvPixelBuffer: imageBuffer)

                    // 1. Noise Reduction (Redam artefak kompresi)
                    let denoise = CIFilter.noiseReduction()
                    denoise.inputImage = ciImage
                    denoise.noiseLevel = 0.015
                    denoise.sharpness = 0.35
                    if let out = denoise.outputImage { ciImage = out }

                    // 2. Local Clarity / Dehaze
                    let dehaze = CIFilter.unsharpMask()
                    dehaze.inputImage = ciImage
                    dehaze.radius = 12.0
                    dehaze.intensity = 0.25
                    if let out = dehaze.outputImage { ciImage = out }

                    // 3. Kurva Nada & Warna Natural
                    let curve = CIFilter.toneCurve()
                    curve.inputImage = ciImage
                    curve.point0 = CGPoint(x: 0.0, y: 0.0)
                    curve.point1 = CGPoint(x: 0.12, y: 0.085)
                    curve.point2 = CGPoint(x: 0.5, y: 0.515)
                    curve.point3 = CGPoint(x: 0.85, y: 0.885)
                    curve.point4 = CGPoint(x: 1.0, y: 1.0)
                    if let out = curve.outputImage { ciImage = out }

                    let color = CIFilter.colorControls()
                    color.inputImage = ciImage
                    color.contrast = 1.05
                    color.saturation = 1.08
                    color.brightness = 0.005
                    if let out = color.outputImage { ciImage = out }

                    // 4. Lanczos Scaling ke 1080p
                    if needsScale {
                        let lanczos = CIFilter.lanczosScaleTransform()
                        lanczos.inputImage = ciImage
                        lanczos.scale = Float(scaleFactor)
                        lanczos.aspectRatio = 1.0
                        if let out = lanczos.outputImage { ciImage = out }
                    }

                    // 5. Dual-Stage Adaptive Detail
                    let sharpen = CIFilter.sharpenLuminance()
                    sharpen.inputImage = ciImage
                    sharpen.sharpness = 0.62
                    sharpen.radius = 1.5
                    if let out = sharpen.outputImage { ciImage = out }

                    let fineDetail = CIFilter.unsharpMask()
                    fineDetail.inputImage = ciImage
                    fineDetail.radius = 2.0
                    fineDetail.intensity = 0.42
                    if let out = fineDetail.outputImage { ciImage = out }

                    var outPixelBuffer: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPixelBuffer)
                    if let outBuf = outPixelBuffer {
                        let bounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
                        ciContext.render(ciImage, to: outBuf, bounds: bounds, colorSpace: CGColorSpaceCreateDeviceRGB())
                        adaptor.append(outBuf, withPresentationTime: pts)
                    }
                }

                let progress = min(0.95, max(0.0, CMTimeGetSeconds(pts) / durationSec))
                onProgress(progress)
            }

            writerVideoInput.markAsFinished()

            // Salin Audio Asli (Pass-through)
            if let rAudio = readerAudioOutput, let wAudio = writerAudioInput {
                while let audioSample = rAudio.copyNextSampleBuffer() {
                    if self.isCancelled {
                        reader.cancelReading()
                        writer.cancelWriting()
                        throw EnhancerError.cancelled
                    }
                    while !wAudio.isReadyForMoreMediaData {
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    wAudio.append(audioSample)
                }
                wAudio.markAsFinished()
            }
        }.value

        await writer.finishWriting()
        if writer.status == .failed {
            throw EnhancerError.exportFailed(writer.error?.localizedDescription ?? "Writer gagal.")
        }
        onProgress(1.0)
    }
}
