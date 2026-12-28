import Foundation
import Security

/// The device token lives in the Keychain, this device only.
struct TokenStore {
    var service = "com.mackuntu.mathtutor.grader"
    var account = "device-token"

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func load() -> String? {
        var query = self.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func save(_ token: String) -> Bool {
        delete()
        var query = self.query
        query[kSecValueData as String] = Data(token.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// Server URL (UserDefaults) and device token (Keychain).
final class AppSettings: ObservableObject {
    static let defaultServer = "https://mathtutor.mackuntu.com"
    private static let serverKey = "serverURL"

    @Published private(set) var serverURL: String
    @Published private(set) var hasToken: Bool

    private let defaults: UserDefaults
    private let tokens: TokenStore

    init(defaults: UserDefaults = .standard, tokens: TokenStore = TokenStore()) {
        self.defaults = defaults
        self.tokens = tokens
        serverURL = defaults.string(forKey: Self.serverKey) ?? Self.defaultServer
        hasToken = !(tokens.load() ?? "").isEmpty
    }

    /// A trimmed http(s) URL with a host, or nil.
    static func validURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http", url.host != nil
        else { return nil }
        return url
    }

    func setServerURL(_ text: String) -> Bool {
        guard let url = Self.validURL(text) else { return false }
        serverURL = url.absoluteString
        defaults.set(serverURL, forKey: Self.serverKey)
        return true
    }

    func setToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            tokens.delete()
        } else {
            tokens.save(trimmed)
        }
        hasToken = !trimmed.isEmpty
    }

    /// Save the server and token from a successful pairing, then refresh published state.
    @discardableResult
    func applyPairing(server: String, token: String) -> Bool {
        guard setServerURL(server) else { return false }
        setToken(token)
        return hasToken && config != nil
    }

    /// Drop the local token. Revoking on the server stays on the web device list.
    func disconnect() {
        setToken("")
    }

    /// Host shown in Settings and the Connected pill, e.g. mathtutor.mackuntu.com.
    var host: String {
        Self.validURL(serverURL)?.host ?? serverURL
    }

    var config: ServerConfig? {
        guard let url = Self.validURL(serverURL), let token = tokens.load(), !token.isEmpty
        else { return nil }
        return ServerConfig(baseURL: url, token: token)
    }
}
