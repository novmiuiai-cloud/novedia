import SwiftUI

struct SettingsView: View {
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
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14)
                                        .stroke(Color.cyan.opacity(0.35), lineWidth: 1)
                                )
                            Image(systemName: "sparkles.tv.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(.cyan)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("NOVEDIA")
                                    .font(.headline.bold())
                                Text("ENGINE V4.3 • OQM")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.cyan.opacity(0.18))
                                    .foregroundStyle(.cyan)
                                    .clipShape(Capsule())
                            }
                            Text("Native iOS Video Enhancer • Metal, ANE & OQM")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Build \(appVersion) • iOS 16+")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.45))
                        }

                        Spacer()
                    }
                    .padding(16)
                    .background(Color(red: 0.06, green: 0.07, blue: 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    // Box 1: Pengembang & Kontributor
                    SettingsBox(title: "PENGEMBANG & KONTRIBUTOR", systemImage: "person.2.fill", accent: .cyan) {
                        ContributorRow(
                            icon: "person.crop.circle.fill",
                            tint: .cyan,
                            name: "novmiui",
                            badge: "CREATOR",
                            role: "Penggagas konsep, perancang alur kerja, pengujian perangkat, dan pengembang utama Novedia."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "sparkles",
                            tint: .mint,
                            name: "Gemini AI",
                            badge: "COLLABORATOR",
                            role: "Kolaborator arsitektur teknis, porting Swift/Metal, dan optimasi pipeline render & OQM."
                        )
                    }

                    // Box 2: Teknologi & Open Source
                    SettingsBox(title: "TEKNOLOGI & OPEN SOURCE", systemImage: "shippingbox.fill", accent: .green) {
                        ContributorRow(
                            icon: "waveform.badge.plus",
                            tint: .teal,
                            name: "Open Quality Method (OQM)",
                            badge: "MIT",
                            role: "Naveen Gunawardana & kontributor OQM — arsitektur Silent-Tail MP4 (tanpa ProRes MPL-2.0) yang diporting murni ke Swift."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "doc.text.magnifyingglass",
                            tint: .indigo,
                            name: "Silent-Tail Reference (buwryme)",
                            badge: "MIT",
                            role: "miles (buwryme/tiktok-lossless-upload, commit 348c179f) — referensi struktur biner atom MP4 Silent-Tail."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "wand.and.stars",
                            tint: .green,
                            name: "Real-ESRGAN (Xintao Wang)",
                            badge: "BSD-3",
                            role: "Model super-resolution AI yang dikonversi ke CoreML FP16 untuk Apple Neural Engine."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "square.stack.3d.up.fill",
                            tint: .blue,
                            name: "Apple Native Frameworks",
                            badge: "iOS SDK",
                            role: "SwiftUI, AVFoundation, Core Image, Metal GPU, CoreML, Vision, dan Core Text."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "cpu.fill",
                            tint: .purple,
                            name: "PyTorch & CoreMLTools",
                            badge: "PIPELINE",
                            role: "Konversi serta kuantisasi bobot model AI ke paket CoreML (.mlpackage)."
                        )
                        SettingsDivider()
                        ContributorRow(
                            icon: "hammer.fill",
                            tint: .orange,
                            name: "XcodeGen & GitHub Actions",
                            badge: "CI/CD",
                            role: "Otomasi proyek Xcode dan kompilasi cloud paket aplikasi iOS (.ipa)."
                        )
                    }

                    // Box 3: Lisensi & Kepatuhan
                    SettingsBox(title: "LISENSI & KEPATUHAN", systemImage: "checkmark.seal.fill", accent: .yellow) {
                        ContributorRow(
                            icon: "doc.plaintext.fill",
                            tint: .yellow,
                            name: "MIT License & Atribusi Bersih",
                            badge: "OPEN",
                            role: "Modul OQM Silent-Tail mematuhi lisensi MIT secara penuh dengan file LICENSE dan atribusi resmi di repositori."
                        )
                    }

                    // Box 4: Slot Modular Tahap 3 (Zernio API Key lokal)
                    SettingsBox(title: "PENGATURAN LANJUTAN", systemImage: "slider.horizontal.3", accent: .secondary) {
                        ContributorRow(
                            icon: "key.fill",
                            tint: .gray,
                            name: "Integrasi Zernio API (BYOK)",
                            badge: "TAHAP 3",
                            role: "Ruang khusus untuk API Key Zernio lokal per perangkat (Keychain iOS) dan pemilihan akun TikTok."
                        )
                    }

                    Text("Novedia • Dirancang khusus untuk performa optimal iOS")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Pengaturan")
            .navigationBarTitleDisplayMode(.inline)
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
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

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
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }
}
