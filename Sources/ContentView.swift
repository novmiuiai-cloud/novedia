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
    case importFile
    case exportFile(URL)
    var id: String {
        switch self {
        case .importFile: return "import"
        case .exportFile(let url): return "export-\(url.lastPathComponent)"
        }
    }
}

struct DocumentImportPicker: UIViewControllerRepresentable {
    let onPick: (Result<URL, Error>?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .audiovisualContent, .data]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (Result<URL, Error>?) -> Void
        init(onPick: @escaping (Result<URL, Error>?) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let picked = urls.first else { onPick(nil); return }
            let accessed = picked.startAccessingSecurityScopedResource()
            defer { if accessed { picked.stopAccessingSecurityScopedResource() } }
            let ext = picked.pathExtension.isEmpty ? "mp4" : picked.pathExtension
            let copyURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("novedia_in_\(UUID().uuidString).\(ext)")
            do {
                try? FileManager.default.removeItem(at: copyURL)
                try FileManager.default.copyItem(at: picked, to: copyURL)
                onPick(.success(copyURL))
            } catch {
                onPick(.failure(error))
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onPick(nil) }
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
    var body: some View {
        TabView {
            EnhanceHomeView()
                .tabItem { Label("Enhance", systemImage: "sparkles.tv.fill") }
            SettingsView()
                .tabItem { Label("Pengaturan", systemImage: "gearshape.fill") }
        }
        .tint(.cyan)
    }
}

private struct EnhanceHomeView: View {
    @State private var selectedItem: PhotosPickerItem?
    @State private var activeSheet: ActiveSheet?
    @State private var inputURL: URL?
    @State private var outputURL: URL?
    @State private var outputIsOQM = false
    @State private var selectedMode: EnhancementMode = .aiRepair
    @State private var enableOQM = true
    @State private var isProcessing = false
    @State private var progress: Double = 0
    @State private var currentFrame = 0
    @State private var totalFrames = 0
    @State private var statusTitle = "Siap memproses video"
    @State private var logs: [String] = [
        "> Novedia Engine v4.3 • ANE + HEVC + OQM",
        "> Mode: GPU Metal + AI Detail + Silent-Tail",
        "> Limit: 1080p • < 100 MB • Audio Sync",
        "> Menunggu video dari Galeri atau Files..."
    ]
    @State private var enhancer = VideoEnhancer()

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
                    Text("NOVEDIA ENGINE V4.3 • OQM")
                        .font(.caption2.monospaced()).tracking(1.5).foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                Picker("Mode", selection: $selectedMode) {
                    ForEach(EnhancementMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }
                .pickerStyle(.segmented)
                .disabled(isProcessing)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("OQM Silent-Tail").font(.subheadline.weight(.semibold))
                            Text("MIT")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.teal.opacity(0.22)).foregroundStyle(.teal).clipShape(Capsule())
                        }
                        Text("Patch biner anti-kompresi • simpan lewat Files")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $enableOQM).labelsHidden().tint(.teal)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .disabled(isProcessing)

                HStack(spacing: 10) {
                    PhotosPicker(selection: $selectedItem, matching: .videos) {
                        Label(inputURL == nil ? "Galeri" : "Ganti Galeri", systemImage: "photo.on.rectangle.angled")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(Color.cyan.opacity(0.16)).foregroundStyle(.cyan)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(isProcessing)

                    Button { activeSheet = .importFile } label: {
                        Label("Files", systemImage: "folder.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(Color.indigo.opacity(0.22)).foregroundStyle(.indigo)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(isProcessing)
                }
                .onChange(of: selectedItem) { newItem in
                    guard let newItem else { return }
                    loadFromPhotos(newItem)
                }


                if isProcessing {
                    VStack(spacing: 10) {
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                            .foregroundStyle(.green).monospacedDigit()
                        Text(statusTitle).font(.subheadline).foregroundStyle(.secondary)
                        ProgressView(value: progress).tint(.green)
                            .scaleEffect(x: 1, y: 1.8, anchor: .center).padding(.vertical, 4)
                        Text(selectedMode == .aiRepair ? "AI REPAIR ENGINE • FRAME \(currentFrame)/\(totalFrames)" : "GPU METAL ENGINE • FRAME \(currentFrame)/\(totalFrames)")
                            .font(.caption2.monospaced()).tracking(1.2).foregroundStyle(.secondary)
                        Button("Batalkan", role: .destructive) {
                            enhancer.cancel()
                            appendLog("> Membatalkan proses...")
                        }
                        .buttonStyle(.bordered).padding(.top, 2)
                    }
                    .padding().frame(maxWidth: .infinity)
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                } else {
                    if let inputURL {
                        Button { startEnhance(url: inputURL) } label: {
                            Label(
                                enableOQM
                                    ? (selectedMode == .aiRepair ? "Jernihkan + OQM (AI)" : "Jernihkan + OQM (GPU)")
                                    : (selectedMode == .aiRepair ? "Jernihkan (AI Repair)" : "Jernihkan (Cepat GPU)"),
                                systemImage: selectedMode == .aiRepair ? "sparkles" : "bolt.fill"
                            )
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(selectedMode == .aiRepair ? Color.green : Color.cyan)
                            .foregroundStyle(.black).clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                    }

                    if let outputURL {
                        if outputIsOQM {
                            VStack(spacing: 6) {
                                Button { activeSheet = .exportFile(outputURL) } label: {
                                    Label("Simpan ke Files (Aman OQM)", systemImage: "folder.badge.plus")
                                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                                        .background(Color.teal).foregroundStyle(.black)
                                        .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                                Text("Simpan lewat Files agar header OQM utuh (anti durasi 0:00 di Galeri iOS).")
                                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                        } else {
                            HStack(spacing: 10) {
                                Button { saveToPhotos(url: outputURL) } label: {
                                    Label("Simpan Galeri", systemImage: "square.and.arrow.down")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                                        .background(Color.blue).foregroundStyle(.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                                Button { activeSheet = .exportFile(outputURL) } label: {
                                    Label("Simpan Files", systemImage: "folder.badge.plus")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                                        .background(Color.teal.opacity(0.22)).foregroundStyle(.teal)
                                        .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                            }
                        }
                    }
                }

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
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.10), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .importFile:
                    DocumentImportPicker { handleImportedCopy($0) }
                case .exportFile(let url):
                    DocumentExportPicker(url: url) { saved in
                        activeSheet = nil
                        appendLog(saved ? "> Tersimpan ke Files iOS [OK]" : "> Simpan ke Files dibatalkan.")
                    }
                }
            }
        }
    }

    private func lineColor(for line: String) -> Color {
        if line.contains("[OK]") || line.contains("[ANE OK]") || line.contains("[SYNC]") || line.contains("[OQM OK]") || line.contains("READY") { return .green }
        if line.contains("ERROR") || line.contains("Gagal") { return .red }
        if line.contains("WARN") { return .yellow }
        if line.contains("Engine:") || line.contains("Target:") || line.contains("OQM:") { return .cyan }
        return Color.white.opacity(0.85)
    }

    private func appendLog(_ text: String) {
        logs.append(text)
        if logs.count > 60 { logs.removeFirst(logs.count - 60) }
    }

    private func loadFromPhotos(_ item: PhotosPickerItem) {
        let oldIn = inputURL, oldOut = outputURL
        outputURL = nil; outputIsOQM = false; progress = 0
        statusTitle = "Memindai video..."
        appendLog("> Memuat file dari Photos...")
        Task {
            if let movie = try? await item.loadTransferable(type: MovieFile.self) {
                if let oldIn { try? FileManager.default.removeItem(at: oldIn) }
                if let oldOut { try? FileManager.default.removeItem(at: oldOut) }
                await inspectAndSetInput(movie.url)
            } else {
                await MainActor.run {
                    statusTitle = "Gagal memuat video"
                    appendLog("> ERROR: Gagal membaca file video.")
                }
            }
        }
    }

    private func handleImportedCopy(_ result: Result<URL, Error>?) {
        activeSheet = nil
        guard let result else {
            appendLog("> Pilih file dari Files dibatalkan.")
            return
        }
        switch result {
        case .success(let copyURL):
            let oldIn = inputURL, oldOut = outputURL
            outputURL = nil; outputIsOQM = false; progress = 0
            statusTitle = "Memindai video..."
            appendLog("> Memuat file dari Files iOS...")
            Task {
                if let oldIn { try? FileManager.default.removeItem(at: oldIn) }
                if let oldOut { try? FileManager.default.removeItem(at: oldOut) }
                await inspectAndSetInput(copyURL)
            }
        case .failure(let error):
            statusTitle = "Gagal memuat dari Files"
            appendLog("> ERROR: \(error.localizedDescription)")
        }
    }

    private func inspectAndSetInput(_ url: URL) async {
        do {
            let meta = try await enhancer.inspectVideo(url: url)
            await MainActor.run {
                inputURL = url
                statusTitle = "Video siap dioptimalkan"
                let mins = Int(meta.durationSec) / 60, secs = Int(meta.durationSec) % 60
                appendLog(String(format: "> File: %@ (%.1f MB)", meta.fileName, meta.fileSizeMB))
                appendLog("> Scan: \(meta.width)×\(meta.height) • \(mins)m\(String(format: "%02d", secs))s • READY")
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            await MainActor.run {
                inputURL = nil
                statusTitle = "File tidak valid"
                appendLog("> ERROR: \(error.localizedDescription)")
            }
        }
    }

    private func timestampTag() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        return fmt.string(from: Date())
    }

    private func startEnhance(url: URL) {
        let prevOut = outputURL, runOQM = enableOQM
        isProcessing = true; progress = 0; currentFrame = 0; totalFrames = 0
        outputURL = nil; outputIsOQM = false
        statusTitle = selectedMode == .aiRepair ? "Mengoptimalkan detail (AI Repair)..." : "Memproses di GPU Metal..."
        appendLog("> --------------------------------")
        appendLog("> Memulai mode: \(selectedMode.rawValue)\(runOQM ? " + OQM" : "")")
        if let prevOut { try? FileManager.default.removeItem(at: prevOut) }

        let stamp = timestampTag()
        let rawOut = FileManager.default.temporaryDirectory.appendingPathComponent(runOQM ? "novedia_raw_\(stamp).mp4" : "Novedia_\(stamp).mp4")
        let oqmOut = FileManager.default.temporaryDirectory.appendingPathComponent("Novedia_OQM_\(stamp).mp4")

        Task {
            do {
                try await enhancer.enhance(
                    inputURL: url,
                    outputURL: rawOut,
                    mode: selectedMode,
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
                        self.statusTitle = "Menerapkan patch OQM Silent-Tail..."
                        self.progress = 0.93
                        self.appendLog("> OQM: Memulai binary patch Silent-Tail...")
                    }
                    do {
                        let report = try await Task.detached(priority: .userInitiated) {
                            try SilentTailPatcher.patch(inputURL: rawOut, outputURL: oqmOut)
                        }.value
                        try? FileManager.default.removeItem(at: rawOut)
                        await MainActor.run {
                            self.outputURL = oqmOut
                            self.outputIsOQM = true
                            self.progress = 1.0
                            self.isProcessing = false
                            self.statusTitle = "Selesai! Simpan lewat Files agar OQM utuh."
                            self.appendLog(String(format: "> OQM: +%d frame hening (~%.2fs) • %.1f MB [OQM OK]", report.tailFrames, report.tailDurationSec, report.outputSizeMB))
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: oqmOut)
                        await MainActor.run {
                            self.outputURL = rawOut
                            self.outputIsOQM = false
                            self.progress = 1.0
                            self.isProcessing = false
                            self.statusTitle = "Enhance selesai (OQM dilewati)."
                            self.appendLog("> WARN: \(error.localizedDescription)")
                            self.appendLog("> File enhance biasa tetap tersedia.")
                        }
                    }
                } else {
                    await MainActor.run {
                        self.outputURL = rawOut
                        self.outputIsOQM = false
                        self.isProcessing = false
                        self.statusTitle = "Selesai! Siap disimpan."
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: rawOut)
                try? FileManager.default.removeItem(at: oqmOut)
                await MainActor.run {
                    self.isProcessing = false
                    self.statusTitle = "Proses terhenti"
                    self.appendLog("> ERROR: \(error.localizedDescription)")
                }
            }
        }
    }

    private func saveToPhotos(url: URL) {
        appendLog("> Menyimpan ke Galeri Photos...")
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in appendLog("> ERROR: Izin Galeri ditolak.") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                Task { @MainActor in
                    appendLog(success ? "> Tersimpan ke Galeri Photos [OK]" : "> ERROR: \(error?.localizedDescription ?? "Gagal simpan")")
                }
            }
        }
    }
}
