import SwiftUI

struct SettingsView: View {
    @ObservedObject var zernio: ZernioStore
    @AppStorage(OutputVideoCodec.storageKey) private var selectedCodecRaw: String = OutputVideoCodec.h264AntiLag.rawValue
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
                                Text("V4.5 • OQM + ZERNIO")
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

                    // Box 0: Output Video Codec (1x Render VideoToolbox)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "film.stack.fill")
                            .foregroundColor(.cyan)
                        Text("Output Video Codec")
                            .font(.subheadline.bold())
                            .foregroundColor(.white)
                        Spacer()
                        Text(selectedCodec.shortLabel)
                            .font(.caption2.bold())
                            .foregroundColor(.cyan)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.cyan.opacity(0.16))
                            .cornerRadius(6)
                    }

                    VStack(spacing: 8) {
                        ForEach(OutputVideoCodec.allCases) { codec in
                            let isSelected = (selectedCodec == codec)
                            Button {
                                selectedCodecRaw = codec.rawValue
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 18))
                                        .foregroundColor(isSelected ? .cyan : .gray)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(codec.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.white)
                                        Text(codec.subtitle)
                                            .font(.caption2)
                                            .foregroundColor(.gray)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .background(isSelected ? Color.cyan.opacity(0.12) : Color.white.opacity(0.03))
                                .cornerRadius(10)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(isSelected ? Color.cyan.opacity(0.65) : Color.white.opacity(0.08), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .background(Color(white: 0.11))
                .cornerRadius(14)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )

                // Box 1: Integrasi Zernio API (BYOK Keychain Lokal)
                    SettingsBox(title: "ZERNIO API • TIKTOK DIRECT UPLOAD", systemImage: "paperplane.fill", accent: .pink) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Group {
                                    if showKey {
                                        TextField("Paste Zernio API Key (sk_...)", text: $keyInput)
                                    } else {
                                        SecureField("Paste Zernio API Key (sk_...)", text: $keyInput)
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
                                        Text(isChecking ? "Verifying..." : "Save & Verify")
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
                                        statusMessage = "API key removed from this device's Keychain."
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
                                    Text("CONNECTED TIKTOK ACCOUNTS (\(zernio.accounts.count))")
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
                                                Text(acc.isActive ? "ACTIVE" : "RECONNECT")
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

                            Text("Local BYOK: Your API key is encrypted in this iPhone's Keychain only and never bundled in the .ipa, keeping every user's account isolated.")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.45))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                    }

                    // Box 2: Pengembang & Kontributor
                    SettingsBox(title: "DEVELOPERS & CONTRIBUTORS", systemImage: "person.2.fill", accent: .cyan) {
                        ContributorRow(
                            icon: "person.crop.circle.fill", tint: .cyan, name: "novmiui", badge: "CREATOR",
                            role: "Creator, workflow architect, device tester, and lead developer of Novedia."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "sparkles", tint: .mint, name: "Gemini AI", badge: "COLLABORATOR",
                            role: "Technical architecture collaborator, Swift/Metal porting, and render, OQM & Zernio pipeline optimization."
                        )
                    }

                    // Box 3: Teknologi & Open Source
                    SettingsBox(title: "TECHNOLOGIES & OPEN SOURCE", systemImage: "shippingbox.fill", accent: .green) {
                        ContributorRow(
                            icon: "waveform.badge.plus", tint: .teal, name: "Open Quality Method (OQM)", badge: "MIT",
                            role: "Naveen Gunawardana & OQM contributors — MP4 Silent-Tail architecture (excluding MPL-2.0 ProRes) ported natively to Swift."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "doc.text.magnifyingglass", tint: .indigo, name: "Silent-Tail Reference (buwryme)", badge: "MIT",
                            role: "miles (buwryme/tiktok-lossless-upload, commit 348c179f) — binary MP4 Silent-Tail atom reference."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "paperplane.circle.fill", tint: .pink, name: "Zernio API", badge: "UPLOAD",
                            role: "Presigned upload & direct TikTok publishing infrastructure (local per-device BYOK API key)."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "wand.and.stars", tint: .green, name: "Real-ESRGAN (Xintao Wang)", badge: "BSD-3",
                            role: "AI super-resolution model converted to CoreML FP16 for the Apple Neural Engine."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "square.stack.3d.up.fill", tint: .blue, name: "Apple Native Frameworks", badge: "iOS SDK",
                            role: "SwiftUI, AVFoundation, Core Image, Metal GPU, CoreML, Vision, Security Keychain, and Core Text."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "hammer.fill", tint: .orange, name: "XcodeGen & GitHub Actions", badge: "CI/CD",
                            role: "Xcode project automation and cloud compilation of iOS app packages (.ipa)."
                        )
                    }

                    // Box 4: Lisensi & Kepatuhan
                    SettingsBox(title: "LICENSE & COMPLIANCE", systemImage: "checkmark.seal.fill", accent: .yellow) {
                        ContributorRow(
                            icon: "doc.plaintext.fill", tint: .yellow, name: "MIT License & Clean Attribution", badge: "OPEN",
                            role: "The OQM Silent-Tail module fully complies with the MIT License with an official LICENSE file and attribution in the repository."
                        )
                    }

                    Text("Novedia • Engineered for peak native iOS performance")
                        .font(.caption2).foregroundStyle(.white.opacity(0.35))
                        .padding(.top, 4).padding(.bottom, 12)
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if keyInput.isEmpty && !zernio.apiKey.isEmpty {
                    keyInput = zernio.apiKey
                }
            }
        }
    }

    private var selectedCodec: OutputVideoCodec {
        OutputVideoCodec(rawValue: selectedCodecRaw) ?? .h264AntiLag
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
                        statusMessage = "API key is valid, but no TikTok account is connected in your Zernio dashboard."
                    } else {
                        statusIsError = false
                        statusMessage = "Connected! Found \(fetched.count) TikTok account(s) (\(zernio.selectedAccount?.handleLabel ?? ""))."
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
