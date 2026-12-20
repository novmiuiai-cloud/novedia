import SwiftUI

struct SettingsView: View {
    @ObservedObject var zernio: ZernioStore
    @State private var keyInput: String = ""
    @State private var showKey = false
    @State private var isChecking = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Kartu Identitas Aplikasi
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14)
                                .fill(Color.cyan.opacity(0.14))
                                .frame(width: 56, height: 56)
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.cyan.opacity(0.35), lineWidth: 1))
                            Image(systemName: "sparkles.tv.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(.cyan)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("NOVEDIA").font(.headline.bold())
                                Text("V4.4 • OQM + ZERNIO")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(Color.cyan.opacity(0.18)).foregroundStyle(.cyan).clipShape(Capsule())
                            }
                            Text("Native iOS Video Enhancer • Metal, ANE & OQM")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("Build \(appVersion) • iOS 16+")
                                .font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.45))
                        }
                        Spacer()
                    }
                    .padding(16)
                    .background(Color(red: 0.06, green: 0.07, blue: 0.10))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.10), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    // Box 1: Integrasi Zernio API (BYOK Keychain Lokal)
                    SettingsBox(title: "ZERNIO API • DIRECT UPLOAD TIKTOK", systemImage: "paperplane.fill", accent: .pink) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Group {
                                    if showKey {
                                        TextField("Tempel API Key Zernio (sk_...)", text: $keyInput)
                                    } else {
                                        SecureField("Tempel API Key Zernio (sk_...)", text: $keyInput)
                                    }
                                }
                                .font(.system(size: 13, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .background(Color.black.opacity(0.45))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.12), lineWidth: 1))
                                .clipShape(RoundedRectangle(cornerRadius: 10))

                                Button { showKey.toggle() } label: {
                                    Image(systemName: showKey ? "eye.slash.fill" : "eye.fill")
                                        .font(.system(size: 15))
                                        .frame(width: 40, height: 40)
                                        .background(Color.white.opacity(0.08))
                                        .foregroundStyle(.white.opacity(0.8))
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }

                            HStack(spacing: 10) {
                                Button { saveAndVerifyKey() } label: {
                                    HStack(spacing: 6) {
                                        if isChecking {
                                            ProgressView().tint(.black).scaleEffect(0.85)
                                        } else {
                                            Image(systemName: "checkmark.shield.fill")
                                        }
                                        Text(isChecking ? "Memeriksa..." : "Simpan & Cek Akun")
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                                    .background(Color.pink).foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                .disabled(isChecking || keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                if zernio.hasAPIKey {
                                    Button(role: .destructive) {
                                        zernio.clearAll()
                                        keyInput = ""
                                        statusIsError = false
                                        statusMessage = "API Key dihapus dari Keychain perangkat ini."
                                    } label: {
                                        Image(systemName: "trash.fill")
                                            .font(.subheadline.weight(.semibold))
                                            .frame(width: 44, height: 40)
                                            .background(Color.red.opacity(0.18))
                                            .foregroundStyle(.red)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                    }
                                    .disabled(isChecking)
                                }
                            }

                            if let statusMessage {
                                Text(statusMessage)
                                    .font(.caption)
                                    .foregroundStyle(statusIsError ? .red : .green)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            if !zernio.accounts.isEmpty {
                                SettingsDivider()
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("AKUN TIKTOK TUJUAN (\(zernio.accounts.count))")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.secondary)

                                    ForEach(zernio.accounts) { acc in
                                        let isSelected = zernio.selectedAccount?.id == acc.id
                                        Button { zernio.selectAccount(acc.id) } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(isSelected ? .green : .secondary)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(acc.handleLabel)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(.white)
                                                    if !acc.displayName.isEmpty && acc.displayName != acc.username {
                                                        Text(acc.displayName)
                                                            .font(.caption2)
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }
                                                Spacer()
                                                Text(acc.isActive ? "AKTIF" : "RECONNECT")
                                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background((acc.isActive ? Color.green : Color.orange).opacity(0.18))
                                                    .foregroundStyle(acc.isActive ? .green : .orange)
                                                    .clipShape(Capsule())
                                            }
                                            .padding(10)
                                            .background(Color.white.opacity(isSelected ? 0.08 : 0.03))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .stroke(isSelected ? Color.green.opacity(0.45) : Color.white.opacity(0.06), lineWidth: 1)
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                        }
                                    }
                                }
                            }

                            Text("BYOK Lokal: API Key disimpan terenkripsi di Keychain iPhone ini saja, tidak tertanam di file .ipa sehingga aman bila aplikasi dipakai orang lain.")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.45))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                    }

                    // Box 2: Pengembang & Kontributor
                    SettingsBox(title: "PENGEMBANG & KONTRIBUTOR", systemImage: "person.2.fill", accent: .cyan) {
                        ContributorRow(
                            icon: "person.crop.circle.fill", tint: .cyan, name: "novmiui", badge: "CREATOR",
                            role: "Penggagas konsep, perancang alur kerja, pengujian perangkat, dan pengembang utama Novedia."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "sparkles", tint: .mint, name: "Gemini AI", badge: "COLLABORATOR",
                            role: "Kolaborator arsitektur teknis, porting Swift/Metal, dan optimasi pipeline render, OQM & Zernio."
                        )
                    }

                    // Box 3: Teknologi & Open Source
                    SettingsBox(title: "TEKNOLOGI & OPEN SOURCE", systemImage: "shippingbox.fill", accent: .green) {
                        ContributorRow(
                            icon: "waveform.badge.plus", tint: .teal, name: "Open Quality Method (OQM)", badge: "MIT",
                            role: "Naveen Gunawardana & kontributor OQM — arsitektur Silent-Tail MP4 (tanpa ProRes MPL-2.0) yang diporting murni ke Swift."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "doc.text.magnifyingglass", tint: .indigo, name: "Silent-Tail Reference (buwryme)", badge: "MIT",
                            role: "miles (buwryme/tiktok-lossless-upload, commit 348c179f) — referensi struktur biner atom MP4 Silent-Tail."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "paperplane.circle.fill", tint: .pink, name: "Zernio API", badge: "UPLOAD",
                            role: "Infrastruktur presigned upload & direct publishing TikTok (BYOK API Key lokal per perangkat)."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "wand.and.stars", tint: .green, name: "Real-ESRGAN (Xintao Wang)", badge: "BSD-3",
                            role: "Model super-resolution AI yang dikonversi ke CoreML FP16 untuk Apple Neural Engine."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "square.stack.3d.up.fill", tint: .blue, name: "Apple Native Frameworks", badge: "iOS SDK",
                            role: "SwiftUI, AVFoundation, Core Image, Metal GPU, CoreML, Vision, Security Keychain, dan Core Text."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "hammer.fill", tint: .orange, name: "XcodeGen & GitHub Actions", badge: "CI/CD",
                            role: "Otomasi proyek Xcode dan kompilasi cloud paket aplikasi iOS (.ipa)."
                        )
                    }

                    // Box 4: Lisensi & Kepatuhan
                    SettingsBox(title: "LISENSI & KEPATUHAN", systemImage: "checkmark.seal.fill", accent: .yellow) {
                        ContributorRow(
                            icon: "doc.plaintext.fill", tint: .yellow, name: "MIT License & Atribusi Bersih", badge: "OPEN",
                            role: "Modul OQM Silent-Tail mematuhi lisensi MIT secara penuh dengan file LICENSE dan atribusi resmi di repositori."
                        )
                    }

                    Text("Novedia • Dirancang khusus untuk performa optimal iOS")
                        .font(.caption2).foregroundStyle(.white.opacity(0.35))
                        .padding(.top, 4).padding(.bottom, 12)
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Pengaturan")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if keyInput.isEmpty && !zernio.apiKey.isEmpty {
                    keyInput = zernio.apiKey
                }
            }
        }
    }

    private func saveAndVerifyKey() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        zernio.saveAPIKey(trimmed)
        isChecking = true
        statusMessage = nil
        statusIsError = false

        Task {
            do {
                let fetched = try await ZernioUploader.fetchTikTokAccounts(apiKey: trimmed)
                await MainActor.run {
                    zernio.updateAccounts(fetched)
                    isChecking = false
                    if fetched.isEmpty {
                        statusIsError = true
                        statusMessage = "API Key valid, tetapi belum ada akun TikTok terhubung di dashboard Zernio."
                    } else {
                        statusIsError = false
                        statusMessage = "Terhubung! Ditemukan \(fetched.count) akun TikTok (\(zernio.selectedAccount?.handleLabel ?? ""))."
                    }
                }
            } catch {
                await MainActor.run {
                    isChecking = false
                    statusIsError = true
                    statusMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct SettingsBox<Content: View>: View {
    let title: String
    let systemImage: String
    let accent: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).font(.caption.bold()).foregroundStyle(accent)
                Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1.2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            SettingsDivider()
            VStack(spacing: 0) { content() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.06, green: 0.07, blue: 0.10))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.09), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct ContributorRow: View {
    let icon: String
    let tint: Color
    let name: String
    let badge: String
    let role: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.15)).frame(width: 36, height: 36)
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
            }
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(tint.opacity(0.18)).foregroundStyle(tint).clipShape(Capsule())
                }
                Text(role).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }
}
