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
    @State private var selectedItem: PhotosPickerItem?
    @State private var inputURL: URL?
    @State private var outputURL: URL?
    @State private var selectedMode: EnhancementMode = .aiRepair
    @State private var isProcessing = false
    @State private var progress: Double = 0
    @State private var currentFrame = 0
    @State private var totalFrames = 0
    @State private var statusTitle = "Siap memproses video"

    // State LUT & Preview 1 Frame
    @State private var savedLUTs: [SavedLUT] = []
    @State private var selectedLUT: SavedLUT?
    @State private var activeParsedLUT: ParsedLUT?
    @State private var isLUTEnabled = false
    @State private var lutIntensity: Double = 0.85
    @State private var showLUTImporter = false
    @State private var previewBaseCGImage: CGImage?
    @State private var previewUIImage: UIImage?

    @State private var logs: [String] = [
        "> Novedia Engine v5.0 • ANE + HEVC + LUT",
        "> Mode: GPU Metal + CoreML AI + 3D LUT (.cube)",
        "> Limit: 1080p • < 100 MB • Audio Sync",
        "> Menunggu video dari galeri..."
    ]
    @State private var enhancer = VideoEnhancer()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    // Header
                    VStack(spacing: 4) {
                        Image(systemName: "sparkles.tv.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(.cyan)
                        Text("NOVEDIA")
                            .font(.title.bold())
                            .tracking(2.0)
                        Text("NOVEDIA ENGINE V5 • MAXIMAL")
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
                            .padding(.vertical, 13)
                            .background(Color.cyan.opacity(0.16))
                            .foregroundStyle(.cyan)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(isProcessing)
                    .onChange(of: selectedItem) { newItem in
                        guard let newItem else { return }
                        outputURL = nil
                        progress = 0
                        statusTitle = "Memindai video..."
                        appendLog("> Memuat file dari Photos...")
                        Task {
                            if let movie = try? await newItem.loadTransferable(type: MovieFile.self) {
                                let meta = try? await enhancer.inspectVideo(url: movie.url)
                                let frame = await enhancer.extractPreviewFrame(url: movie.url)
                                await MainActor.run {
                                    inputURL = movie.url
                                    previewBaseCGImage = frame
                                    updatePreview()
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

                    // Panel Terpadu: Preview 1 Frame + Color Grading LUT (.cube)
                    VStack(alignment: .leading, spacing: 12) {
                        // Baris Kontrol LUT ON/OFF + Upload .cube
                        HStack(spacing: 8) {
                            Label("Color Grading LUT", systemImage: "paintpalette.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)

                            Spacer()

                            Button {
                                if !isLUTEnabled && selectedLUT == nil, let first = savedLUTs.first {
                                    selectLUT(first)
                                } else {
                                    isLUTEnabled.toggle()
                                    updatePreview()
                                }
                            } label: {
                                Text(isLUTEnabled ? "LUT ON" : "LUT OFF")
                                    .font(.caption.bold().monospaced())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isLUTEnabled ? Color.green : Color.white.opacity(0.12))
                                    .foregroundStyle(isLUTEnabled ? .black : .secondary)
                                    .clipShape(Capsule())
                            }
                            .disabled(isProcessing)

                            Button {
                                showLUTImporter = true
                            } label: {
                                Label(".cube", systemImage: "plus")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.cyan.opacity(0.2))
                                    .foregroundStyle(.cyan)
                                    .clipShape(Capsule())
                            }
                            .disabled(isProcessing)
                        }

                        // Preview 1 Frame Real-Time
                        ZStack(alignment: .topLeading) {
                            if let previewUIImage {
                                Image(uiImage: previewUIImage)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                                    .frame(maxHeight: 230)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            } else {
                                VStack(spacing: 6) {
                                    Image(systemName: "film")
                                        .font(.title2)
                                        .foregroundStyle(.secondary)
                                    Text("Pilih video untuk preview LUT")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 110)
                                .background(Color.black.opacity(0.35))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            }

                            if previewUIImage != nil {
                                let badgeText = (isLUTEnabled && activeParsedLUT != nil)
                                    ? "LUT ON • \(activeParsedLUT!.name) \(Int((lutIntensity * 100).rounded()))%"
                                    : "ORIGINAL • LUT OFF"
                                Text(badgeText)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.black.opacity(0.68))
                                    .foregroundStyle((isLUTEnabled && activeParsedLUT != nil) ? .green : .white)
                                    .clipShape(Capsule())
                                    .padding(8)
                            }
                        }

                        // Daftar Nama LUT Tersimpan Berjejer Rapi
                        if savedLUTs.isEmpty {
                            Text("Belum ada LUT tersimpan. Ketuk + .cube untuk impor dari Files.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(savedLUTs) { lut in
                                        let isSelected = (selectedLUT == lut && isLUTEnabled)
                                        Button {
                                            selectLUT(lut)
                                        } label: {
                                            Text(lut.name)
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 8)
                                                .background(isSelected ? Color.cyan : Color.white.opacity(0.09))
                                                .foregroundStyle(isSelected ? .black : .white)
                                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                        }
                                        .disabled(isProcessing)
                                        .contextMenu {
                                            Button(role: .destructive) {
                                                removeLUT(lut)
                                            } label: {
                                                Label("Hapus LUT", systemImage: "trash")
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Slider Intensitas LUT
                        if isLUTEnabled && activeParsedLUT != nil {
                            VStack(spacing: 4) {
                                HStack {
                                    Text("Intensitas LUT")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Int((lutIntensity * 100).rounded()))%")
                                        .font(.caption.bold().monospacedDigit())
                                        .foregroundStyle(.cyan)
                                }
                                Slider(value: $lutIntensity, in: 0...1)
                                    .tint(.cyan)
                                    .disabled(isProcessing)
                                    .onChange(of: lutIntensity) { _ in
                                        updatePreview()
                                    }
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    // Panel Progres / Tombol Aksi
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
                                let lutSuffix = (isLUTEnabled && activeParsedLUT != nil) ? " + LUT" : ""
                                Label(
                                    (selectedMode == .aiRepair ? "Jernihkan (AI Repair)" : "Jernihkan (Cepat GPU)") + lutSuffix,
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

                    // Kolom Terminal Info Proses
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
                    .frame(maxWidth: .infinity)
                    .frame(height: 175)
                    .background(Color(red: 0.04, green: 0.05, blue: 0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .padding()
            }
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                savedLUTs = LUTManager.listSavedLUTs()
            }
            .fileImporter(
                isPresented: $showLUTImporter,
                allowedContentTypes: [.cubeLUT, .data, .plainText],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    var lastImported: SavedLUT?
                    for url in urls {
                        do {
                            let saved = try LUTManager.importLUT(from: url)
                            lastImported = saved
                            appendLog("> LUT tersimpan: \(saved.name) [OK]")
                        } catch {
                            appendLog("> ERROR LUT (\(url.lastPathComponent)): \(error.localizedDescription)")
                        }
                    }
                    savedLUTs = LUTManager.listSavedLUTs()
                    if let lastImported {
                        selectLUT(lastImported)
                    }
                case .failure(let error):
                    appendLog("> ERROR impor LUT: \(error.localizedDescription)")
                }
            }
        }
    }

    private func selectLUT(_ lut: SavedLUT) {
        do {
            let parsed = try LUTManager.parseCube(url: lut.url)
            selectedLUT = lut
            activeParsedLUT = parsed
            isLUTEnabled = true
            updatePreview()
            appendLog("> LUT aktif: \(lut.name) (\(parsed.dimension)³)")
        } catch {
            appendLog("> ERROR LUT: \(error.localizedDescription)")
        }
    }

    private func removeLUT(_ lut: SavedLUT) {
        LUTManager.deleteLUT(lut)
        if selectedLUT == lut {
            selectedLUT = nil
            activeParsedLUT = nil
            isLUTEnabled = false
            updatePreview()
        }
        savedLUTs = LUTManager.listSavedLUTs()
        appendLog("> LUT dihapus: \(lut.name)")
    }

    private func updatePreview() {
        guard let base = previewBaseCGImage else {
            previewUIImage = nil
            return
        }
        previewUIImage = enhancer.renderPreview(
            baseCGImage: base,
            lut: activeParsedLUT,
            isLUTEnabled: isLUTEnabled,
            intensity: lutIntensity
        )
    }

    private func lineColor(for line: String) -> Color {
        if line.contains("[OK]") || line.contains("[ANE OK]") || line.contains("[SYNC]") || line.contains("READY") || line.contains("[ON]") {
            return .green
        } else if line.contains("ERROR") || line.contains("Gagal") {
            return .red
        } else if line.contains("Engine:") || line.contains("Target:") || line.contains("LUT") {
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
        isProcessing = true
        progress = 0
        currentFrame = 0
        totalFrames = 0
        outputURL = nil
        statusTitle = selectedMode == .aiRepair ? "Mengoptimalkan detail (AI Repair)..." : "Memproses di GPU Metal..."
        appendLog("> --------------------------------")
        appendLog("> Memulai mode: \(selectedMode.rawValue)")

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("novedia_out_\(UUID().uuidString).mp4")
        let lutToApply = isLUTEnabled ? activeParsedLUT : nil
        let intensityToApply = isLUTEnabled ? lutIntensity : 0.0

        Task {
            do {
                try await enhancer.enhance(
                    inputURL: url,
                    outputURL: outURL,
                    mode: selectedMode,
                    lut: lutToApply,
                    lutIntensity: intensityToApply,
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
