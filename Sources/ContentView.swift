import SwiftUI
import PhotosUI
import Photos
import UniformTypeIdentifiers
import UIKit

struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mp4" : received.file.pathExtension
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("novedia_in_\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: tempURL)
            return Self(url: tempURL)
        }
    }
}

enum ActiveSheet: Identifiable {
    case pickPhoto
    case importFile
    case exportFile(URL)
    case uploadTikTok(URL)

    var id: String {
        switch self {
        case .pickPhoto: return "pickPhoto"
        case .importFile: return "import"
        case .exportFile(let url): return "export-\(url.lastPathComponent)"
        case .uploadTikTok(let url): return "upload-\(url.lastPathComponent)"
        }
    }
}

struct DocumentImportPicker: UIViewControllerRepresentable {
    var onPick: (Result<URL, Error>?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.movie, .video, .mpeg4Movie, .quickTimeMovie, .audiovisualContent, .data],
            asCopy: true
        )
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (Result<URL, Error>?) -> Void
        init(onPick: @escaping (Result<URL, Error>?) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let srcURL = urls.first else { onPick(nil); return }
            let accessing = srcURL.startAccessingSecurityScopedResource()
            defer { if accessing { srcURL.stopAccessingSecurityScopedResource() } }
            do {
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("in_\(UUID().uuidString.prefix(8))", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let origName = srcURL.lastPathComponent.isEmpty ? "video.mp4" : srcURL.lastPathComponent
                let destURL = folder.appendingPathComponent(origName)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: srcURL, to: destURL)
                onPick(.success(destURL))
            } catch {
                onPick(.failure(error))
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}

struct RawPhotoVideoPicker: UIViewControllerRepresentable {
    var onStartLoading: () -> Void
    var onPick: (Result<URL, Error>?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStartLoading: onStartLoading, onPick: onPick)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .videos
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onStartLoading: () -> Void
        let onPick: (Result<URL, Error>?) -> Void
        private var didFinish = false

        init(onStartLoading: @escaping () -> Void, onPick: @escaping (Result<URL, Error>?) -> Void) {
            self.onStartLoading = onStartLoading
            self.onPick = onPick
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !didFinish else { return }
            didFinish = true

            guard let first = results.first else {
                DispatchQueue.main.async {
                    self.onPick(nil)
                }
                return
            }

            DispatchQueue.main.async {
                self.onStartLoading()
            }

            if let assetID = first.assetIdentifier {
                let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                if status == .authorized || status == .limited {
                    self.exportRawAsset(assetID: assetID, fallbackProvider: first.itemProvider)
                } else if status == .notDetermined {
                    PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                        if newStatus == .authorized || newStatus == .limited {
                            self.exportRawAsset(assetID: assetID, fallbackProvider: first.itemProvider)
                        } else {
                            self.exportViaItemProvider(first.itemProvider)
                        }
                    }
                } else {
                    self.exportViaItemProvider(first.itemProvider)
                }
            } else {
                self.exportViaItemProvider(first.itemProvider)
            }
        }

        private func exportRawAsset(assetID: String, fallbackProvider: NSItemProvider) {
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
            guard let asset = fetch.firstObject else {
                self.exportViaItemProvider(fallbackProvider)
                return
            }

            let resources = PHAssetResource.assetResources(for: asset)
            let chosen = resources.first(where: { $0.type == .fullSizeVideo })
                ?? resources.first(where: { $0.type == .video })
            guard let resource = chosen else {
                self.exportViaItemProvider(fallbackProvider)
                return
            }

            do {
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("in_\(UUID().uuidString.prefix(8))", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

                let rawName = resource.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
                let safeName = (rawName.isEmpty ? "video.mp4" : rawName).replacingOccurrences(of: "/", with: "_")
                let destURL = folder.appendingPathComponent(safeName)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }

                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true

                PHAssetResourceManager.default().writeData(for: resource, toFile: destURL, options: options) { error in
                    if let error = error {
                        try? FileManager.default.removeItem(at: folder)
                        if (error as NSError).code != NSUserCancelledError {
                            self.exportViaItemProvider(fallbackProvider)
                        } else {
                            DispatchQueue.main.async {
                                self.onPick(.failure(error))
                            }
                        }
                        return
                    }
                    DispatchQueue.main.async {
                        self.onPick(.success(destURL))
                    }
                }
            } catch {
                self.exportViaItemProvider(fallbackProvider)
            }
        }

        private func exportViaItemProvider(_ provider: NSItemProvider) {
            let typeID: String
            if provider.hasItemConformingToTypeIdentifier(UTType.mpeg4Movie.identifier) {
                typeID = UTType.mpeg4Movie.identifier
            } else if provider.hasItemConformingToTypeIdentifier(UTType.quickTimeMovie.identifier) {
                typeID = UTType.quickTimeMovie.identifier
            } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                typeID = UTType.movie.identifier
            } else {
                typeID = UTType.audiovisualContent.identifier
            }

            provider.loadFileRepresentation(forTypeIdentifier: typeID) { srcURL, error in
                if let error = error {
                    DispatchQueue.main.async {
                        self.onPick(.failure(error))
                    }
                    return
                }
                guard let srcURL = srcURL else {
                    let err = NSError(
                        domain: "NovediaPicker",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Failed to read original video from Photos."]
                    )
                    DispatchQueue.main.async {
                        self.onPick(.failure(err))
                    }
                    return
                }
                do {
                    let folder = FileManager.default.temporaryDirectory
                        .appendingPathComponent("in_\(UUID().uuidString.prefix(8))", isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

                    let ext = srcURL.pathExtension.isEmpty ? "mov" : srcURL.pathExtension
                    let suggested = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let rawBase = suggested.isEmpty ? srcURL.deletingPathExtension().lastPathComponent : suggested
                    let safeBase = rawBase.replacingOccurrences(of: "/", with: "_")
                    let finalName: String
                    if safeBase.lowercased().hasSuffix(".\(ext.lowercased())") {
                        finalName = safeBase
                    } else {
                        finalName = "\(safeBase).\(ext)"
                    }
                    let destURL = folder.appendingPathComponent(finalName)
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try FileManager.default.removeItem(at: destURL)
                    }
                    try FileManager.default.copyItem(at: srcURL, to: destURL)

                    DispatchQueue.main.async {
                        self.onPick(.success(destURL))
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.onPick(.failure(error))
                    }
                }
            }
        }
    }
}

struct DocumentExportPicker: UIViewControllerRepresentable {
    let url: URL
    let onComplete: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onComplete: onComplete) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onComplete: (Bool) -> Void
        init(onComplete: @escaping (Bool) -> Void) { self.onComplete = onComplete }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onComplete(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onComplete(false) }
    }
}

struct ContentView: View {
    @StateObject private var zernio = ZernioStore()
    @StateObject private var gemini = GeminiStore()

    var body: some View {
        TabView {
            EnhanceHomeView(zernio: zernio, gemini: gemini)
                .tabItem { Label("Enhance", systemImage: "sparkles.tv.fill") }
            SettingsView(zernio: zernio, gemini: gemini)
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
        .tint(.cyan)
    }
}

private struct EnhanceHomeView: View {
    @ObservedObject var zernio: ZernioStore
    @ObservedObject var gemini: GeminiStore
    @State private var inputFileSizeMB: Double = 0
    @AppStorage(OutputVideoCodec.storageKey) private var selectedCodecRaw: String = OutputVideoCodec.h264AntiLag.rawValue
    @State private var activeSheet: ActiveSheet?
    @State private var inputURL: URL?
    @State private var outputURL: URL?
    @State private var outputIsOQM = false
    @State private var isProcessing = false
    @State private var isUploading = false
    @State private var progress: Double = 0
    @State private var currentFrame = 0
    @State private var totalFrames = 0
    @State private var statusTitle = "Ready to process video"
    @State private var logs: [String] = [
        "> Waiting for input video..."
    ]
    @State private var enhancer = VideoEnhancer()

    private var isBusy: Bool { isProcessing || isUploading }
    private var activeCodec: OutputVideoCodec { OutputVideoCodec(rawValue: selectedCodecRaw) ?? .h264AntiLag }
    private var canDirectUpload: Bool { zernio.hasAPIKey && zernio.selectedAccount != nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                VStack(spacing: 3) {
                    Text("NOVEDIA")
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .tracking(2.0)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.15, green: 0.90, blue: 1.0),
                                    Color(red: 0.38, green: 0.65, blue: 1.0),
                                    Color(red: 0.72, green: 0.42, blue: 1.0),
                                    Color(red: 1.0, green: 0.42, blue: 0.72),
                                    Color(red: 1.0, green: 0.75, blue: 0.35)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    Text("NOVEDIA ENGINE \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "4.5")")
                        .font(.caption2.monospaced()).tracking(1.4).foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                    // Unified Video Input Menu (Photo Library / Choose Files)
                    Menu {
                        Button {
                            activeSheet = .pickPhoto
                        } label: {
                            Label("Photo Library", systemImage: "photo.on.rectangle.angled")
                        }
                        Button {
                            activeSheet = .importFile
                        } label: {
                            Label("Choose Files", systemImage: "folder")
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus.circle.fill")
                            Text("Select Video")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.cyan.opacity(0.16))
                        .foregroundStyle(.cyan)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.cyan.opacity(0.45), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(isBusy)
                    .padding(.top, 10)

                    // Codec Checkbox: Checked = H.264 Anti-Lag, Unchecked = HEVC Max
                    Button {
                        selectedCodecRaw = (activeCodec == .h264AntiLag)
                            ? OutputVideoCodec.hevcMax.rawValue
                            : OutputVideoCodec.h264AntiLag.rawValue
                    } label: {
                        HStack(alignment: .center, spacing: 10) {
                            Text("Fix Lag Novedia Engine")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Image(systemName: activeCodec == .h264AntiLag ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(activeCodec == .h264AntiLag ? .green : .white.opacity(0.45))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.white.opacity(0.22), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)

// Slot Progres & Aksi Statis di Atas Log (Tinggi Terkunci 112pt)
                    ZStack {
                        if isBusy {
                            VStack(spacing: 10) {
                                HStack(alignment: .center, spacing: 12) {
                                    Text("\(Int(progress * 100))%")
                                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                                        .foregroundStyle(isUploading ? .pink : .green)
                                        .monospacedDigit()

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(statusTitle)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(
                                            isUploading
                                            ? "ZERNIO DIRECT • \(zernio.selectedAccount?.handleLabel ?? "TIKTOK")"
                                            : "METAL GPU • \(activeCodec.shortLabel)\(totalFrames > 0 ? " • \(currentFrame)/\(totalFrames)" : "")"
                                        )
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    }

                                    Spacer(minLength: 4)

                                    if isProcessing {
                                        Button("Cancel", role: .destructive) {
                                            enhancer.cancel()
                                            appendLog("> Cancelling process...")
                                        }
                                        .font(.caption.weight(.semibold))
                                        .buttonStyle(.bordered)
                                    }
                                }

                                ProgressView(value: progress)
                                    .tint(isUploading ? .pink : .green)
                                    .scaleEffect(x: 1, y: 1.8, anchor: .center)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        } else if let outputURL {
                            VStack(spacing: 8) {
                                if outputIsOQM {
                                    if canDirectUpload {
                                        HStack(spacing: 10) {
                                            Button { activeSheet = .uploadTikTok(outputURL) } label: {
                                                Label("Upload TikTok", systemImage: "paperplane.fill")
                                                    .font(.subheadline.weight(.bold))
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 13)
                                                    .background(Color.pink)
                                                    .foregroundStyle(.white)
                                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                            }
                                            Button { activeSheet = .exportFile(outputURL) } label: {
                                                Label("Save to Files", systemImage: "folder.badge.plus")
                                                    .font(.subheadline.weight(.semibold))
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 13)
                                                    .background(Color.teal)
                                                    .foregroundStyle(.black)
                                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                            }
                                        }
                                        HStack {
                                            Text("Account: \(zernio.selectedAccount?.handleLabel ?? "-")")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            Spacer()
                                            if let inputURL {
                                                Button { startEnhance(url: inputURL) } label: {
                                                    Label("Re-enhance", systemImage: "arrow.clockwise")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(.cyan)
                                                }
                                            }
                                        }
                                    } else {
                                        Button { activeSheet = .exportFile(outputURL) } label: {
                                            Label("Save to Files (OQM Safe)", systemImage: "folder.badge.plus")
                                                .font(.headline)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 13)
                                                .background(Color.teal)
                                                .foregroundStyle(.black)
                                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                        }
                                        HStack {
                                            Text("Add Zernio API key in Settings for Direct Upload")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Spacer()
                                            if let inputURL {
                                                Button { startEnhance(url: inputURL) } label: {
                                                    Label("Re-enhance", systemImage: "arrow.clockwise")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(.cyan)
                                                }
                                            }
                                        }
                                    }
                                } else {
                                    HStack(spacing: 8) {
                                        Button { saveToPhotos(url: outputURL) } label: {
                                            Label("Photos", systemImage: "square.and.arrow.down")
                                                .font(.subheadline.weight(.semibold))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 12)
                                                .background(Color.blue)
                                                .foregroundStyle(.white)
                                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                        }
                                        Button { activeSheet = .exportFile(outputURL) } label: {
                                            Label("Files", systemImage: "folder.badge.plus")
                                                .font(.subheadline.weight(.semibold))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 12)
                                                .background(Color.teal.opacity(0.22))
                                                .foregroundStyle(.teal)
                                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                        }
                                        if canDirectUpload {
                                            Button { activeSheet = .uploadTikTok(outputURL) } label: {
                                                Label("TikTok", systemImage: "paperplane.fill")
                                                    .font(.subheadline.weight(.semibold))
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 12)
                                                    .background(Color.pink)
                                                    .foregroundStyle(.white)
                                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                            }
                                        }
                                    }
                                    HStack {
                                        Text("Saved ready • \(activeCodec.title)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        if let inputURL {
                                            Button { startEnhance(url: inputURL) } label: {
                                                Label("Re-enhance", systemImage: "arrow.clockwise")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.cyan)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                        } else {
                            VStack(spacing: 8) {
                                Button {
                                    if let url = inputURL {
                                        startEnhance(url: url)
                                    }
                                } label: {
                                    Label("Enhance Video", systemImage: "sparkles")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 13)
                                        .background(inputURL != nil ? Color.cyan : Color.cyan.opacity(0.28))
                                        .foregroundStyle(inputURL != nil ? .black : .white.opacity(0.55))
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                                .disabled(inputURL == nil)
                                Text(inputURL != nil ? "Ready to process" : "Tap Select Video")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 112)
                    .background(Color.white.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.22), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    // Kotak Log Statis di Bawah Panel Progres (Ukuran Tetap, Teks Naik Otomatis)
                    VStack(alignment: .leading, spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(logs.enumerated()), id: \.offset) { idx, line in
                                        Text(line)
                                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                                            .foregroundStyle(lineColor(for: line))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .id(idx)
                                    }
                                }
                                .padding(14)
                            }
                            .onChange(of: logs.count) { _ in
                                if let last = logs.indices.last {
                                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 0.04, green: 0.05, blue: 0.07))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.22), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .pickPhoto:
                        RawPhotoVideoPicker(
                            onStartLoading: {
                                activeSheet = nil
                                appendLog("> Loading original video from Photos...")
                            },
                            onPick: { handleImportedCopy($0, source: "Photos") }
                        )
                    case .importFile:
                    DocumentImportPicker { handleImportedCopy($0) }
                case .exportFile(let url):
                    DocumentExportPicker(url: url) { saved in
                        activeSheet = nil
                        appendLog(saved ? "> Saved to iOS Files [OK]" : "> Save to Files cancelled.")
                    }
                case .uploadTikTok(let url):
                    TikTokUploadSheet(zernio: zernio, gemini: gemini, fileURL: url) { caption, scheduledFor, comment, duet, stitch in
                        activeSheet = nil
                        startZernioUpload(
                            fileURL: url,
                            caption: caption,
                            scheduledFor: scheduledFor,
                            allowComment: comment,
                            allowDuet: duet,
                            allowStitch: stitch
                        )
                    }
                }
            }
        }
    }

    private func lineColor(for line: String) -> Color {
        if line.contains("[OK]") || line.contains("[SYNC]") || line.contains("[OQM OK]") || line.contains("[UPLOAD OK]") || line.contains("READY") { return .green }
        if line.contains("ERROR") || line.contains("Failed") { return .red }
        if line.contains("WARN") { return .yellow }
        if line.contains("Engine:") || line.contains("Target:") || line.contains("OQM:") || line.contains("Zernio:") || line.contains("Input:") || line.contains("Output:") { return .cyan }
        return Color.white.opacity(0.85)
    }

    private func appendLog(_ text: String) {
        logs.append(text)
        if logs.count > 60 { logs.removeFirst(logs.count - 60) }
    }

    private func cleanupTempInput(_ url: URL?) {
        guard let url = url else { return }
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent.hasPrefix("in_") {
            try? FileManager.default.removeItem(at: parent)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func fileSizeMB(at url: URL) -> Double {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.doubleValue ?? 0
        return bytes / 1_000_000.0
    }

    private func handleImportedCopy(_ result: Result<URL, Error>?, source: String = "Files") {
        activeSheet = nil
        guard let result = result else {
            appendLog("> \(source) selection cancelled.")
            return
        }
        switch result {
        case .success(let copyURL):
            let oldIn = inputURL
            let oldOut = outputURL
            outputURL = nil
            outputIsOQM = false
            progress = 0
            if source == "Files" {
                appendLog("> Loading video from iOS Files...")
            }
            cleanupTempInput(oldIn)
            if let oldOut = oldOut { try? FileManager.default.removeItem(at: oldOut) }
            Task {
                await inspectAndSetInput(copyURL)
            }
        case .failure(let error):
            appendLog("> ERROR: \(error.localizedDescription)")
        }
    }

    private func inspectAndSetInput(_ url: URL) async {
        do {
            let meta = try await enhancer.inspectVideo(url: url)
            await MainActor.run {
                self.inputURL = url
                self.inputFileSizeMB = meta.fileSizeMB
                let mins = Int(meta.durationSec) / 60
                let secs = Int(meta.durationSec) % 60
                self.appendLog(String(format: "> Input: %@ (%.1f MB)", meta.fileName, meta.fileSizeMB))
                self.appendLog("> Video: \(meta.width)×\(meta.height) • \(mins)m\(String(format: "%02d", secs))s")
                self.statusTitle = "Ready to enhance"
            }
        } catch {
            await MainActor.run {
                self.appendLog("> ERROR: \(error.localizedDescription)")
            }
        }
    }

    private func timestampTag() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HHmmss"
        return fmt.string(from: Date())
    }

    private func startEnhance(url: URL) {
        let prevOut = outputURL
        let runOQM = true
        let activeCodec = OutputVideoCodec.saved
        let beforeMB = inputFileSizeMB > 0 ? inputFileSizeMB : fileSizeMB(at: url)

        isProcessing = true
        progress = 0
        currentFrame = 0
        totalFrames = 0
        outputURL = nil
        outputIsOQM = false
        statusTitle = "Enhancing video (Metal GPU)..."
        appendLog("> --------------------------------")
        appendLog("> Engine: Metal GPU • \(activeCodec.shortLabel)\(runOQM ? " + OQM" : "")")

        if let prevOut = prevOut { try? FileManager.default.removeItem(at: prevOut) }
        let stamp = timestampTag()
        let stageOut = FileManager.default.temporaryDirectory.appendingPathComponent("novedia_stage_\(stamp).mp4")
        let finalOut = FileManager.default.temporaryDirectory.appendingPathComponent("novedia_\(stamp).mp4")

        Task {
            do {
                try await enhancer.enhance(
                    inputURL: url,
                    outputURL: stageOut,
                    codec: activeCodec,
                    onProgress: { p, cur, tot in
                        Task { @MainActor in
                            self.progress = runOQM ? (p * 0.90) : p
                            self.currentFrame = cur
                            self.totalFrames = tot
                        }
                    },
                    onLog: { msg in Task { @MainActor in self.appendLog(msg) } }
                )

                if runOQM {
                    await MainActor.run {
                        self.statusTitle = "Applying anti-compression patch..."
                        self.progress = 0.93
                        self.appendLog("> OQM: Running Silent-Tail binary patch...")
                    }
                    do {
                        let report = try await Task.detached(priority: .userInitiated) {
                            try SilentTailPatcher.patch(inputURL: stageOut, outputURL: finalOut)
                        }.value
                        try? FileManager.default.removeItem(at: stageOut)
                        let afterMB = fileSizeMB(at: finalOut)
                        await MainActor.run {
                            self.outputURL = finalOut
                            self.outputIsOQM = true
                            self.progress = 1.0
                            self.isProcessing = false
                            self.statusTitle = "Done! Ready to upload or save."
                            self.appendLog(String(format: "> [OQM OK] +%d silent frames (~%.2fs)", report.tailFrames, report.tailDurationSec))
                            self.appendLog(String(format: "> Output: %@ (%.1f MB -> %.1f MB)", finalOut.lastPathComponent, beforeMB, afterMB))
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: finalOut)
                        try? FileManager.default.moveItem(at: stageOut, to: finalOut)
                        let fallbackURL = FileManager.default.fileExists(atPath: finalOut.path) ? finalOut : stageOut
                        let afterMB = fileSizeMB(at: fallbackURL)
                        await MainActor.run {
                            self.outputURL = fallbackURL
                            self.outputIsOQM = false
                            self.progress = 1.0
                            self.isProcessing = false
                            self.statusTitle = "Enhance complete (OQM skipped)."
                            self.appendLog("> WARN: \(error.localizedDescription)")
                            self.appendLog(String(format: "> Output: %@ (%.1f MB -> %.1f MB)", fallbackURL.lastPathComponent, beforeMB, afterMB))
                        }
                    }
                } else {
                    try? FileManager.default.removeItem(at: finalOut)
                    try? FileManager.default.moveItem(at: stageOut, to: finalOut)
                    let readyURL = FileManager.default.fileExists(atPath: finalOut.path) ? finalOut : stageOut
                    let afterMB = fileSizeMB(at: readyURL)
                    await MainActor.run {
                        self.outputURL = readyURL
                        self.outputIsOQM = false
                        self.progress = 1.0
                        self.isProcessing = false
                        self.statusTitle = "Done! Ready to save."
                        self.appendLog(String(format: "> Output [OK]: %@ (%.1f MB -> %.1f MB)", readyURL.lastPathComponent, beforeMB, afterMB))
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: stageOut)
                try? FileManager.default.removeItem(at: finalOut)
                await MainActor.run {
                    self.isProcessing = false
                    self.statusTitle = "Process stopped"
                    self.appendLog("> ERROR: \(error.localizedDescription)")
                }
            }
        }
    }

    private func startZernioUpload(
        fileURL: URL,
        caption: String,
        scheduledFor: Date?,
        allowComment: Bool,
        allowDuet: Bool,
        allowStitch: Bool
    ) {
        guard let account = zernio.selectedAccount else {
            appendLog("> ERROR: No active TikTok account selected in Settings.")
            return
        }
        let apiKey = zernio.apiKey
        isUploading = true
        progress = 0.02
        statusTitle = "Uploading to TikTok via Zernio..."
        appendLog("> --------------------------------")
        var scheduleLabel: String? = nil
        if let date = scheduledFor {
            let df = DateFormatter()
            df.dateStyle = .medium
            df.timeStyle = .short
            scheduleLabel = df.string(from: date)
        }
        if let label = scheduleLabel {
            appendLog("> Zernio: Target \(account.handleLabel) • Schedule: \(label)")
        } else {
            appendLog("> Zernio: Target \(account.handleLabel)")
        }
        UIApplication.shared.isIdleTimerDisabled = true

        Task {
            defer {
                Task { @MainActor in
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.isUploading = false
                }
            }
            do {
                let res = try await ZernioUploader.uploadVideoToTikTok(
                    fileURL: fileURL,
                    apiKey: apiKey,
                    account: account,
                    caption: caption,
                    scheduledFor: scheduledFor,
                    allowComment: allowComment,
                    allowDuet: allowDuet,
                    allowStitch: allowStitch,
                    onProgress: { p in
                        Task { @MainActor in self.progress = p }
                    },
                    onLog: { msg in
                        Task { @MainActor in self.appendLog(msg) }
                    }
                )
                await MainActor.run {
                    self.progress = 1.0
                    if let label = scheduleLabel {
                        self.statusTitle = "Upload complete!"
                        self.appendLog("> Zernio: Scheduled for \(label) • Post ID \(res.postID) [OK]")
                    } else {
                        self.statusTitle = "Published to TikTok!"
                        self.appendLog("> Zernio: Published • Post ID \(res.postID) [OK]")
                    }
                    if let url = res.postURL, !url.isEmpty {
                        self.appendLog("> URL: \(url)")
                    }
                }
            } catch {
                await MainActor.run {
                    self.statusTitle = "TikTok upload failed"
                    self.appendLog("> ERROR: \(error.localizedDescription)")
                }
            }
        }
    }

    private func saveToPhotos(url: URL) {
        appendLog("> Saving to Photos...")
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in appendLog("> ERROR: Photos access denied.") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                Task { @MainActor in
                    appendLog(success ? "> Saved to Photos [OK]" : "> ERROR: \(error?.localizedDescription ?? "Save failed")")
                }
            }
        }
    }
}

private struct TikTokUploadSheet: View {
    @ObservedObject var zernio: ZernioStore
    @ObservedObject var gemini: GeminiStore
    let fileURL: URL
    let onSubmit: (String, Date?, Bool, Bool, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var caption = ""
    @State private var isGeneratingCaption = false
    @State private var captionError: String?
    @State private var captionInfo: String?
    @State private var isScheduled = false
    @State private var scheduledDate = Date().addingTimeInterval(3600)
    @State private var allowComment = true
    @State private var allowDuet = true
    @State private var allowStitch = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Target TikTok Account") {
                    if zernio.accounts.count > 1 {
                        Picker("Account", selection: Binding(
                            get: { zernio.selectedAccount?.id ?? "" },
                            set: { zernio.selectAccount($0) }
                        )) {
                            ForEach(zernio.accounts) { acc in
                                Text(acc.handleLabel).tag(acc.id)
                            }
                        }
                    } else if let acc = zernio.selectedAccount {
                        HStack {
                            Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(.green)
                            Text(acc.handleLabel).font(.headline)
                            Spacer()
                            Text("ACTIVE").font(.caption2.monospaced().bold()).foregroundStyle(.green)
                        }
                    }
                    Text("File: \(fileURL.lastPathComponent)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }

                Section("Video Caption") {
                    TextEditor(text: $caption)
                        .frame(minHeight: 85)
                    Text("Optional • Up to 2,200 characters (hashtags supported).")
                        .font(.caption2).foregroundStyle(.secondary)

                    if gemini.isConfigured {
                        Button {
                            generateAutoCaption()
                        } label: {
                            HStack(spacing: 8) {
                                if isGeneratingCaption {
                                    ProgressView().controlSize(.small)
                                    Text("Generating caption & hashtags...")
                                } else {
                                    Image(systemName: "sparkles")
                                    Text(
                                        caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            ? "Auto Caption & 5 Hashtags (Gemini)"
                                            : "Regenerate Caption & 5 Hashtags"
                                    )
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.cyan)
                            .frame(maxWidth: .infinity)
                        }
                        .disabled(isGeneratingCaption)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "key.fill")
                                .foregroundStyle(.secondary)
                            Text("Add Gemini API Key in Settings to enable Auto Caption.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let info = captionInfo {
                        Text(info)
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }

                    if let err = captionError {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }

                Section("Publish Schedule") {
                    Picker("Timing", selection: $isScheduled) {
                        Text("Post Now").tag(false)
                        Text("Schedule").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if isScheduled {
                        DatePicker(
                            "Schedule Time",
                            selection: $scheduledDate,
                            in: Date()...,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        Text("Uploaded to Zernio now and auto-published at the chosen time.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Publishes immediately after upload finishes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("TikTok Interactions") {
                    Toggle("Allow Comments", isOn: $allowComment)
                    Toggle("Allow Duet", isOn: $allowDuet)
                    Toggle("Allow Stitch", isOn: $allowStitch)
                }

                Section {
                    Button {
                        onSubmit(caption, isScheduled ? scheduledDate : nil, allowComment, allowDuet, allowStitch)
                        dismiss()
                    } label: {
                        Label(isScheduled ? "Schedule TikTok Post" : "Post Now to TikTok", systemImage: isScheduled ? "calendar.badge.clock" : "paperplane.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .tint(.pink)
                    .disabled(zernio.selectedAccount == nil)
                } footer: {
                    Text("Uploaded directly from temporary storage (tmp) to keep the OQM patch header intact.")
                }
            }
            .navigationTitle("Upload to TikTok")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func generateAutoCaption() {
        guard gemini.isConfigured else { return }
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
        isGeneratingCaption = true
        captionError = nil
        captionInfo = nil
        let key = gemini.apiKey
        let model = gemini.selectedModel
        let url = fileURL
        Task {
            do {
                let result = try await GeminiCaptioner.generateCaption(
                    for: url,
                    apiKey: key,
                    model: model
                )
                await MainActor.run {
                    caption = result.formattedText
                    captionInfo = "Generated from \(result.frameCount) frames (\(result.modelUsed))"
                    isGeneratingCaption = false
                }
            } catch {
                await MainActor.run {
                    captionError = error.localizedDescription
                    isGeneratingCaption = false
                }
            }
        }
    }
}
