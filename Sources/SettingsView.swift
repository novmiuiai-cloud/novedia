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
                                Text("ENGINE V4.2")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.cyan.opacity(0.18))
                                    .foregroundStyle(.cyan)
                                    .clipShape(Capsule())
                            }
                            Text("Native iOS Video Enhancer • Metal & ANE")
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
                    SettingsBox(
                        title: "PENGEMBANG & KONTRIBUTOR",
                        systemImage: "person.2.fill",
                        accent: .cyan
                    ) {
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
                            role: "Kolaborator arsitektur teknis, penulisan kode Swift/Metal, dan optimasi pipeline render."
                        )
                    }

                    // Box 2: Teknologi & Open Source
                    SettingsBox(
                        title: "TEKNOLOGI & OPEN SOURCE",
                        systemImage: "shippingbox.fill",
                        accent: .green
                    ) {
                        ContributorRow(
                            icon: "wand.and.stars",
                            tint: .green,
                            name: "Real-ESRGAN (Xintao Wang)",
                            badge: "AI MODEL",
                            role: "Model super-resolution AI (BSD-3-Clause) yang dikonversi ke CoreML FP16 untuk Apple Neural Engine."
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

                    // MARK: - Extensible Settings Slot (Siap diisi fitur pengaturan berikutnya)
                    SettingsBox(
                        title: "PENGATURAN LANJUTAN",
                        systemImage: "slider.horizontal.3",
                        accent: .secondary
                    ) {
                        ContributorRow(
                            icon: "wrench.and.screwdriver.fill",
                            tint: .gray,
                            name: "Konfigurasi Pipeline & Integrasi",
                            badge: "MODULAR",
                            role: "Ruang khusus untuk opsi pengaturan tambahan, metode ekspor, dan integrasi layanan pada pembaruan berikutnya."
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
                Image(systemName: systemImage)
                    .font(.caption.bold())
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            SettingsDivider()

            VStack(spacing: 0) {
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.06, green: 0.07, blue: 0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.09), lineWidth: 1)
        )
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
                RoundedRectangle(cornerRadius: 10)
                    .fill(tint.opacity(0.15))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.18))
                        .foregroundStyle(tint)
                        .clipShape(Capsule())
                }
                Text(role)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.07))
            .frame(height: 1)
    }
}
