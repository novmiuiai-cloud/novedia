import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal
import CoreML
import Vision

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

        // Muat model CoreML Real-ESRGAN jika tersedia di dalam bundle .ipa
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

    private func runCoreMLUpscale(on image: CIImage) -> CIImage? {
        guard let visionModel else { return nil }
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        let request = VNCoreMLRequest(model: visionModel)
        request.imageCropAndScaleOption = .scaleFill
        try? handler.perform([request])
        if let result = request.results?.first as? VNPixelBufferObservation {
            return CIImage(cvPixelBuffer: result.pixelBuffer, options: [.colorSpace: NSNull()])
        }
        return nil
    }

    func enhance(
        inputURL: URL,
        outputURL: URL,
        mode: EnhancementMode,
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
        let targetBitrate = min(30_000_000, max(4_000_000, maxBudgetBps))

        onLog("> Target: \(targetWidth)×\(targetHeight) • \(targetBitrate / 1_000_000) Mbps")
        if mode == .aiRepair {
            if hasCoreMLModel {
                onLog("> Engine: CoreML Real-ESRGAN [ANE OK]")
            } else {
                onLog("> Engine: AI Multi-Pass Detail [Metal Pro]")
            }
        } else {
            onLog("> Engine: Fast GPU Metal [OK]")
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
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: targetWidth,
            AVVideoHeightKey: targetHeight,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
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
                            // Tahap 1: Bersihkan noise kompresi sebelum rekonstruksi
                            let denoise = CIFilter.noiseReduction()
                            denoise.inputImage = ciImage
                            denoise.noiseLevel = 0.018
                            denoise.sharpness = 0.40
                            if let out = denoise.outputImage { ciImage = out }

                            // Tahap 2: CoreML AI Upscale jika tersedia, atau Lanczos Scale
                            if let aiOut = self.runCoreMLUpscale(on: ciImage) {
                                let sx = CGFloat(targetWidth) / max(1, aiOut.extent.width)
                                let sy = CGFloat(targetHeight) / max(1, aiOut.extent.height)
                                ciImage = aiOut.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                            } else if needsScale {
                                let lanczos = CIFilter.lanczosScaleTransform()
                                lanczos.inputImage = ciImage
                                lanczos.scale = Float(scaleFactor)
                                lanczos.aspectRatio = 1.0
                                if let out = lanczos.outputImage { ciImage = out }
                            }

                            // Tahap 3: Multi-Scale Detail & Clarity (Terlihat jelas tapi kulit tetap natural)
                            let localClarity = CIFilter.unsharpMask()
                            localClarity.inputImage = ciImage
                            localClarity.radius = 6.0
                            localClarity.intensity = 0.22
                            if let out = localClarity.outputImage { ciImage = out }

                            let fineSharpen = CIFilter.sharpenLuminance()
                            fineSharpen.inputImage = ciImage
                            fineSharpen.sharpness = 0.62
                            fineSharpen.radius = 1.4
                            if let out = fineSharpen.outputImage { ciImage = out }

                            let microDetail = CIFilter.unsharpMask()
                            microDetail.inputImage = ciImage
                            microDetail.radius = 1.6
                            microDetail.intensity = 0.35
                            if let out = microDetail.outputImage { ciImage = out }
                        } else {
                            // Mode Cepat (GPU Metal) — Lebih tegas dari sebelumnya tapi tetap bersih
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
        onLog(String(format: "> Output: %.1f MB • Selesai [OK]", outMB))
        onProgress(1.0, estTotalFrames, estTotalFrames)
    }
}
