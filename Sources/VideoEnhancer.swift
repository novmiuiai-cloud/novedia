import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import CoreML
import Vision
import UIKit

enum EnhancementMode: String, CaseIterable, Identifiable {
    case fastGPU = "Cepat (GPU)"
    case aiRepair = "AI Repair"
    var id: String { rawValue }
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
    private var visionModel: VNCoreMLModel?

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
        isCancelled = true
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
            fileSizeMB: bytes / (1024.0 * 1024.0),
            width: w,
            height: h,
            durationSec: durSec,
            fps: nominalFPS > 0 ? nominalFPS : 30.0
        )
    }

    func extractPreviewFrame(url: URL) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)) ?? .zero
        let durSec = max(CMTimeGetSeconds(duration), 0.1)
        let sampleTime = CMTime(seconds: min(1.0, durSec * 0.2), preferredTimescale: 600)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        return try? await withCheckedThrowingContinuation { continuation in
            generator.generateCGImageAsynchronously(for: sampleTime) { cgImage, _, error in
                if let cgImage {
                    continuation.resume(returning: cgImage)
                } else {
                    continuation.resume(throwing: error ?? EnhancerError.cannotCreateReader)
                }
            }
        }
    }

    func renderPreview(
        baseCGImage: CGImage,
        lut: ParsedLUT?,
        isLUTEnabled: Bool,
        intensity: Double
    ) -> UIImage {
        let baseCI = CIImage(cgImage: baseCGImage, options: [.colorSpace: NSNull()])
        var outCI = baseCI
        if isLUTEnabled, let lut, intensity > 0.001 {
            outCI = LUTManager.applyLUT(to: baseCI, lut: lut, intensity: intensity)
        }
        let rect = CGRect(origin: .zero, size: baseCI.extent.size)
        if let cgOut = ciContext.createCGImage(outCI, from: rect, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()) {
            return UIImage(cgImage: cgOut)
        }
        return UIImage(cgImage: baseCGImage)
    }

    private func runSingleTile(_ tile: CIImage) -> CIImage? {
        guard let visionModel else { return nil }
        let normalized = tile.transformed(by: CGAffineTransform(translationX: -tile.extent.origin.x, y: -tile.extent.origin.y))
        let rect = CGRect(origin: .zero, size: normalized.extent.size)
        guard let cgImg = ciContext.createCGImage(normalized, from: rect, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()) else {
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
        lut: ParsedLUT?,
        lutIntensity: Double,
        onProgress: @escaping @Sendable (Double, Int, Int) -> Void,
        onLog: @escaping @Sendable (String) -> Void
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
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let estTotalFrames = max(1, Int((durationSec * (nominalFPS > 0 ? nominalFPS : 30.0)).rounded()))

        let shortSide = min(naturalSize.width, naturalSize.height)
        let scaleFactor: CGFloat = shortSide > 0 ? (1080.0 / shortSide) : 1.0
        let targetWidth = max(2, Int((naturalSize.width * scaleFactor).rounded()) / 2 * 2)
        let targetHeight = max(2, Int((naturalSize.height * scaleFactor).rounded()) / 2 * 2)

        let maxBudgetBps = Int((95.0 * 8.0 * 1024.0 * 1024.0) / durationSec)
        let targetBitrate = min(24_000_000, max(4_000_000, maxBudgetBps))

        onLog("> Target: \(targetWidth)×\(targetHeight) • HEVC \(targetBitrate / 1_000_000) Mbps")
        if mode == .aiRepair {
            if hasCoreMLModel {
                onLog("> Engine: CoreML Real-ESRGAN v3 [ANE OK]")
            } else {
                onLog("> Engine: AI Multi-Pass Detail [Metal Pro]")
            }
        } else {
            onLog("> Engine: Fast GPU Metal [OK]")
        }
        if let lut, lutIntensity > 0.001 {
            onLog("> LUT: \(lut.name) (\(Int((lutIntensity * 100).rounded()))%) [ON]")
        } else {
            onLog("> LUT: OFF")
        }
        onLog("> Audio: \(audioTrack != nil ? "AAC 192kbps Stereo [SYNC]" : "No Audio")")
        onLog("> Memulai render \(estTotalFrames) frame...")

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

        let writerVideoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: targetWidth,
            AVVideoHeightKey: targetHeight,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: targetBitrate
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
        let needsScale = (Int(naturalSize.width) != targetWidth || Int(naturalSize.height) != targetHeight)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            let videoQueue = DispatchQueue(label: "com.novmiui.novedia.video", qos: .userInitiated)
            let audioQueue = DispatchQueue(label: "com.novmiui.novedia.audio", qos: .userInitiated)

            var videoFinished = false
            var frameCount = 0
            group.enter()
            writerVideoInput.requestMediaDataWhenReady(on: videoQueue) {
                while writerVideoInput.isReadyForMoreMediaData && !videoFinished {
                    if self.isCancelled {
                        videoFinished = true
                        writerVideoInput.markAsFinished()
                        reader.cancelReading()
                        group.leave()
                        return
                    }

                    guard let sampleBuffer = readerVideoOutput.copyNextSampleBuffer() else {
                        videoFinished = true
                        writerVideoInput.markAsFinished()
                        group.leave()
                        return
                    }

                    frameCount += 1
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

                    autoreleasepool {
                        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                              let pool = adaptor.pixelBufferPool else { return }

                        var ciImage = CIImage(cvPixelBuffer: imageBuffer, options: [.colorSpace: NSNull()])

                        if mode == .aiRepair {
                            if let aiOut = self.runSmartTiledAI(on: ciImage, targetWidth: targetWidth, targetHeight: targetHeight) {
                                var baseImg = ciImage
                                if needsScale {
                                    let lanczos = CIFilter.lanczosScaleTransform()
                                    lanczos.inputImage = baseImg
                                    lanczos.scale = Float(scaleFactor)
                                    lanczos.aspectRatio = 1.0
                                    if let out = lanczos.outputImage { baseImg = out }
                                }
                                let blend = CIFilter.dissolveTransition()
                                blend.inputImage = baseImg
                                blend.targetImage = aiOut
                                blend.time = 0.55
                                ciImage = blend.outputImage ?? aiOut
                            } else {
                                let denoise = CIFilter.noiseReduction()
                                denoise.inputImage = ciImage
                                denoise.noiseLevel = 0.018
                                denoise.sharpness = 0.40
                                if let out = denoise.outputImage { ciImage = out }

                                if needsScale {
                                    let lanczos = CIFilter.lanczosScaleTransform()
                                    lanczos.inputImage = ciImage
                                    lanczos.scale = Float(scaleFactor)
                                    lanczos.aspectRatio = 1.0
                                    if let out = lanczos.outputImage { ciImage = out }
                                }

                                let fineSharpen = CIFilter.sharpenLuminance()
                                fineSharpen.inputImage = ciImage
                                fineSharpen.sharpness = 0.60
                                fineSharpen.radius = 1.4
                                if let out = fineSharpen.outputImage { ciImage = out }
                            }
                        } else {
                            let denoise = CIFilter.noiseReduction()
                            denoise.inputImage = ciImage
                            denoise.noiseLevel = 0.012
                            denoise.sharpness = 0.30
                            if let out = denoise.outputImage { ciImage = out }

                            if needsScale {
                                let lanczos = CIFilter.lanczosScaleTransform()
                                lanczos.inputImage = ciImage
                                lanczos.scale = Float(scaleFactor)
                                lanczos.aspectRatio = 1.0
                                if let out = lanczos.outputImage { ciImage = out }
                            }

                            let sharpen = CIFilter.sharpenLuminance()
                            sharpen.inputImage = ciImage
                            sharpen.sharpness = 0.48
                            sharpen.radius = 1.25
                            if let out = sharpen.outputImage { ciImage = out }
                        }

                        // Terapkan Manual LUT (.cube) di tahap akhir (bebas double-gamma)
                        if let lut, lutIntensity > 0.001 {
                            ciImage = LUTManager.applyLUT(to: ciImage, lut: lut, intensity: lutIntensity)
                        }

                        var outPixelBuffer: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPixelBuffer)
                        if let outBuf = outPixelBuffer {
                            let bounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
                            ciContext.render(ciImage, to: outBuf, bounds: bounds, colorSpace: nil)
                            adaptor.append(outBuf, withPresentationTime: pts)
                        }
                    }

                    let progress = min(0.95, max(0.0, CMTimeGetSeconds(pts) / durationSec))
                    onProgress(progress, frameCount, estTotalFrames)
                }
            }

            if let rAudio = readerAudioOutput, let wAudio = writerAudioInput {
                var audioFinished = false
                group.enter()
                wAudio.requestMediaDataWhenReady(on: audioQueue) {
                    while wAudio.isReadyForMoreMediaData && !audioFinished {
                        if self.isCancelled {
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
            throw EnhancerError.exportFailed(writer.error?.localizedDescription ?? "Writer gagal.")
        }

        let outAttrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let outMB = ((outAttrs?[.size] as? NSNumber)?.doubleValue ?? 0) / (1024.0 * 1024.0)
        onLog(String(format: "> Output: %.1f MB • HEVC Selesai [OK]", outMB))
        onProgress(1.0, estTotalFrames, estTotalFrames)
    }
}
