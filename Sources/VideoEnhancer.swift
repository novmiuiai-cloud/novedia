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

        // Bitrate dinamis (maks 30 Mbps, target aman <= 95 MB)
        let maxBudgetBps = Int((95.0 * 8.0 * 1024.0 * 1024.0) / durationSec)
        let targetBitrate = min(30_000_000, max(4_000_000, maxBudgetBps))

        guard let reader = try? AVAssetReader(asset: asset) else {
            throw EnhancerError.cannotCreateReader
        }
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else {
            throw EnhancerError.cannotCreateWriter
        }

        // Video Reader & Writer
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

        // Audio Reader (PCM) & Writer (AAC 192kbps) — Diproses paralel agar 100% sinkron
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

        // Jalankan Video & Audio secara bersamaan (interleaved)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            let videoQueue = DispatchQueue(label: "com.novmiui.novedia.video", qos: .userInitiated)
            let audioQueue = DispatchQueue(label: "com.novmiui.novedia.audio", qos: .userInitiated)

            var videoFinished = false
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

                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

                    autoreleasepool {
                        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                              let pool = adaptor.pixelBufferPool else { return }

                        var ciImage = CIImage(cvPixelBuffer: imageBuffer, options: [.colorSpace: NSNull()])

                        let denoise = CIFilter.noiseReduction()
                        denoise.inputImage = ciImage
                        denoise.noiseLevel = 0.012
                        denoise.sharpness = 0.25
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
                        sharpen.sharpness = 0.35
                        sharpen.radius = 1.2
                        if let out = sharpen.outputImage { ciImage = out }

                        var outPixelBuffer: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPixelBuffer)
                        if let outBuf = outPixelBuffer {
                            let bounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
                            ciContext.render(ciImage, to: outBuf, bounds: bounds, colorSpace: nil)
                            adaptor.append(outBuf, withPresentationTime: pts)
                        }
                    }

                    let progress = min(0.95, max(0.0, CMTimeGetSeconds(pts) / durationSec))
                    onProgress(progress)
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
        onProgress(1.0)
    }
}
