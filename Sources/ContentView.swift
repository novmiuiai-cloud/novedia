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
    @State private var isProcessing = false
    @State private var progress: Double = 0
    @State private var statusText = "Pilih video dari galeri untuk mulai."
    @State private var enhancer = VideoEnhancer()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.cyan)
                    Text("Novedia")
                        .font(.largeTitle.bold())
                    Text("Mode Cepat (GPU Metal) • Maks 1080p")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 16)

                PhotosPicker(selection: $selectedItem, matching: .videos) {
                    Label(inputURL == nil ? "Pilih Video dari Galeri" : "Ganti Video", systemImage: "photo.on.rectangle.angled")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.cyan.opacity(0.18))
                        .foregroundStyle(.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .disabled(isProcessing)
                .onChange(of: selectedItem) { newItem in
                    guard let newItem else { return }
                    statusText = "Menyiapkan video..."
                    outputURL = nil
                    progress = 0
                    Task {
                        if let movie = try? await newItem.loadTransferable(type: MovieFile.self) {
                            await MainActor.run {
                                inputURL = movie.url
                                statusText = "Video siap diproses."
                            }
                        } else {
                            await MainActor.run {
                                statusText = "Gagal memuat video."
                            }
                        }
                    }
                }

                if isProcessing {
                    VStack(spacing: 10) {
                        ProgressView(value: progress)
                            .tint(.cyan)
                        Text("\(Int(progress * 100))% — Memproses di GPU Metal...")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("Batalkan", role: .destructive) {
                            enhancer.cancel()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                } else if let inputURL {
                    Button {
                        startEnhance(url: inputURL)
                    } label: {
                        Label("Jernihkan Video (GPU Cepat)", systemImage: "wand.and.stars")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.cyan)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }

                if let outputURL, !isProcessing {
                    Button {
                        saveToPhotos(url: outputURL)
                    } label: {
                        Label("Simpan Hasil ke Galeri", systemImage: "square.and.arrow.down")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.green)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }

                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                Spacer()
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func startEnhance(url: URL) {
        isProcessing = true
        progress = 0
        outputURL = nil
        statusText = "Memulai pemrosesan GPU..."

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("novedia_out_\(UUID().uuidString).mp4")

        Task {
            do {
                try await enhancer.enhanceFastGPU(inputURL: url, outputURL: outURL) { p in
                    Task { @MainActor in
                        self.progress = p
                    }
                }
                await MainActor.run {
                    self.outputURL = outURL
                    self.isProcessing = false
                    self.statusText = "✅ Selesai! Ketuk tombol hijau untuk simpan ke Galeri."
                }
            } catch {
                await MainActor.run {
                    self.isProcessing = false
                    self.statusText = "⚠️ \(error.localizedDescription)"
                }
            }
        }
    }

    private func saveToPhotos(url: URL) {
        statusText = "Menyimpan ke Galeri..."
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in statusText = "Izin Galeri ditolak." }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                Task { @MainActor in
                    if success {
                        statusText = "✅ Video berhasil disimpan ke Galeri Photos!"
                    } else {
                        statusText = "⚠️ Gagal simpan: \(error?.localizedDescription ?? "Unknown")"
                    }
                }
            }
        }
    }
}
