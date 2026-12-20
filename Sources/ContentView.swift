import SwiftUI
import PhotosUI
import Photos
import UniformTypeIdentifiers

struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("novedia_in_\(UUID().uuidString).mp4")
            try FileManager.default.copyItem(at: received.file, to: tempURL)
            return Self(url: tempURL)
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            EnhanceHomeView()
                .tabItem {
                    Label("Enhance", systemImage: "sparkles.tv.fill")
                }

            SettingsView()
                .tabItem {
                    Label("Pengaturan", systemImage: "gearshape.fill")
                }
        }
        .tint(.cyan)
    }
}

private struct EnhanceHomeView: View {
    @State private var selectedItem: PhotosPickerItem?
    @State private var inputURL: URL?
    @State private var outputURL: URL?
    @State private var selectedMode: EnhancementMode = .aiRepair
    @State private var isProcessing = false
    @State private var progress: Double = 0
    @State private var currentFrame = 0
    @State private var totalFrames = 0
    @State private var statusTitle = "Siap memproses video"
    @State private var logs: [String] = [
        "> Novedia Engine v4.2 • ANE + HEVC",
        "> Mode: GPU Metal + AI Detail Restoration",
        "> Limit: 1080p • < 100 MB • Audio Sync",
        "> Menunggu video dari galeri..."
    ]
    @State private var enhancer = VideoEnhancer()

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                // Header
                VStack(spacing: 6) {
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.cyan)
                    Text("NOVEDIA")
                        .font(.title.bold())
                    Text("NOVEDIA ENGINE V4.2 • MAXIMAL")
                        .font(.caption2.monospaced())
                        .tracking(1.5)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                // Picker Mode
                Picker("Mode", selection: $selectedMode) {
                    ForEach(EnhancementMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isProcessing)

                // Tombol Pilih Video
                PhotosPicker(selection: $selectedItem, matching: .videos) {
                    Label(inputURL == nil ? "Pilih Video dari Galeri" : "Ganti Video", systemImage: "photo.on.rectangle.angled")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.cyan.opacity(0.16))
                        .foregroundStyle(.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .disabled(isProcessing)
                .onChange(of: selectedItem) { newItem in
                    guard let newItem else { return }
                    let oldInput = inputURL
                    let oldOutput = outputURL
                    outputURL = nil
                    progress = 0
                    statusTitle = "Memindai video..."
                    appendLog("> Memuat file dari Photos...")
                    Task {
                        if let movie = try? await newItem.loadTransferable(type: MovieFile.self) {
                            if let oldInput { try? FileManager.default.removeItem(at: oldInput) }
                            if let oldOutput { try? FileManager.default.removeItem(at: oldOutput) }
                            let meta = try? await enhancer.inspectVideo(url: movie.url)
                            await MainActor.run {
                                inputURL = movie.url
                                statusTitle = "Video siap dioptimalkan"
                                if let meta {
                                    let mins = Int(meta.durationSec) / 60
                                    let secs = Int(meta.durationSec) % 60
                                    appendLog(String(format: "> File: %@ (%.1f MB)", meta.fileName, meta.fileSizeMB))
                                    appendLog("> Scan: \(meta.width)×\(meta.height) • \(mins)m\(String(format: "%02d", secs))s • READY")
                                } else {
                                    appendLog("> Video siap diproses [OK]")
                                }
                            }
                        } else {
                            await MainActor.run {
                                statusTitle = "Gagal memuat video"
                                appendLog("> ERROR: Gagal membaca file video.")
                            }
                        }
                    }
                }

                // Panel Progres Besar
                if isProcessing {
                    VStack(spacing: 10) {
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 46, weight: .heavy, design: .rounded))
                            .foregroundStyle(.green)
                            .monospacedDigit()

                        Text(statusTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        ProgressView(value: progress)
                            .tint(.green)
                            .scaleEffect(x: 1, y: 1.8, anchor: .center)
                            .padding(.vertical, 4)

                        Text(selectedMode == .aiRepair ? "AI REPAIR ENGINE • FRAME \(currentFrame)/\(totalFrames)" : "GPU METAL ENGINE • FRAME \(currentFrame)/\(totalFrames)")
                            .font(.caption2.monospaced())
                            .tracking(1.2)
                            .foregroundStyle(.secondary)

                        Button("Batalkan", role: .destructive) {
                            enhancer.cancel()
                            appendLog("> Membatalkan proses...")
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                } else {
                    if let inputURL {
                        Button {
                            startEnhance(url: inputURL)
                        } label: {
                            Label(
                                selectedMode == .aiRepair ? "Jernihkan (AI Repair)" : "Jernihkan (Cepat GPU)",
                                systemImage: selectedMode == .aiRepair ? "sparkles" : "bolt.fill"
                            )
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(selectedMode == .aiRepair ? Color.green : Color.cyan)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                    }

                    if let outputURL {
                        Button {
                            saveToPhotos(url: outputURL)
                        } label: {
                            Label("Simpan Hasil ke Galeri", systemImage: "square.and.arrow.down")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color.blue)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }

                // Kolom Terminal Info Proses di bagian bawah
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
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(last, anchor: .bottom)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.04, green: 0.05, blue: 0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func lineColor(for line: String) -> Color {
        if line.contains("[OK]") || line.contains("[ANE OK]") || line.contains("[SYNC]") || line.contains("READY") {
            return .green
        } else if line.contains("ERROR") || line.contains("Gagal") {
            return .red
        } else if line.contains("Engine:") || line.contains("Target:") {
            return .cyan
        }
        return Color.white.opacity(0.85)
    }

    private func appendLog(_ text: String) {
        logs.append(text)
        if logs.count > 60 {
            logs.removeFirst(logs.count - 60)
        }
    }

    private func startEnhance(url: URL) {
        let prevOut = outputURL
        isProcessing = true
        progress = 0
        currentFrame = 0
        totalFrames = 0
        outputURL = nil
        statusTitle = selectedMode == .aiRepair ? "Mengoptimalkan detail (AI Repair)..." : "Memproses di GPU Metal..."
        appendLog("> --------------------------------")
        appendLog("> Memulai mode: \(selectedMode.rawValue)")

        if let prevOut {
            try? FileManager.default.removeItem(at: prevOut)
        }

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("novedia_out_\(UUID().uuidString).mp4")

        Task {
            do {
                try await enhancer.enhance(
                    inputURL: url,
                    outputURL: outURL,
                    mode: selectedMode,
                    onProgress: { p, cur, tot in
                        Task { @MainActor in
                            self.progress = p
                            self.currentFrame = cur
                            self.totalFrames = tot
                        }
                    },
                    onLog: { msg in
                        Task { @MainActor in
                            self.appendLog(msg)
                        }
                    }
                )
                await MainActor.run {
                    self.outputURL = outURL
                    self.isProcessing = false
                    self.statusTitle = "Selesai! Siap disimpan ke Galeri."
                }
            } catch {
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
                    if success {
                        appendLog("> Tersimpan ke Galeri Photos [OK]")
                    } else {
                        appendLog("> ERROR: \(error?.localizedDescription ?? "Gagal simpan")")
                    }
                }
            }
        }
    }
}
