import Foundation
import Security
import Combine

struct ZernioTikTokAccount: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let username: String
    let displayName: String
    let profileId: String?
    let isActive: Bool

    var handleLabel: String {
        let clean = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            return clean.hasPrefix("@") ? clean : "@\(clean)"
        }
        return displayName.isEmpty ? id : displayName
    }
}

enum ZernioTikTokPrivacy: String, CaseIterable, Identifiable, Sendable {
    case tiktokDraft = "Draft TikTok"
    case publicAll = "Public"
    case privateOnly = "Private"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .tiktokDraft: return "Masuk kotak Draft aplikasi TikTok (aman untuk semua akun)"
        case .publicAll: return "Langsung tayang ke semua orang (PUBLIC_TO_EVERYONE)"
        case .privateOnly: return "Hanya saya (SELF_ONLY • khusus akun non-Business)"
        }
    }
}

enum KeychainHelper {
    private static let service = "com.novmiui.novedia.zernio"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func read(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
final class ZernioStore: ObservableObject {
    private static let apiKeyAccount = "zernio_api_key"
    private static let accountsDefaultsKey = "novedia_zernio_tiktok_accounts"
    private static let selectedIDDefaultsKey = "novedia_zernio_selected_tiktok_id"

    @Published var apiKey: String = ""
    @Published var accounts: [ZernioTikTokAccount] = []
    @Published var selectedAccountID: String = ""

    init() {
        self.apiKey = KeychainHelper.read(account: Self.apiKeyAccount)
        if let raw = UserDefaults.standard.data(forKey: Self.accountsDefaultsKey),
           let decoded = try? JSONDecoder().decode([ZernioTikTokAccount].self, from: raw) {
            self.accounts = decoded
        }
        self.selectedAccountID = UserDefaults.standard.string(forKey: Self.selectedIDDefaultsKey) ?? ""
        ensureValidSelection()
    }

    var hasAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var selectedAccount: ZernioTikTokAccount? {
        accounts.first(where: { $0.id == selectedAccountID }) ?? accounts.first
    }

    func saveAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        if trimmed.isEmpty {
            KeychainHelper.delete(account: Self.apiKeyAccount)
            updateAccounts([])
        } else {
            KeychainHelper.save(trimmed, account: Self.apiKeyAccount)
        }
    }

    func clearAll() {
        apiKey = ""
        KeychainHelper.delete(account: Self.apiKeyAccount)
        updateAccounts([])
    }

    func updateAccounts(_ list: [ZernioTikTokAccount]) {
        accounts = list
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.accountsDefaultsKey)
        }
        ensureValidSelection()
    }

    func selectAccount(_ id: String) {
        selectedAccountID = id
        UserDefaults.standard.set(id, forKey: Self.selectedIDDefaultsKey)
    }

    private func ensureValidSelection() {
        if accounts.isEmpty {
            selectAccount("")
        } else if !accounts.contains(where: { $0.id == selectedAccountID }) {
            selectAccount(accounts[0].id)
        }
    }
}
