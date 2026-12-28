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
        let data = Data(token.utf8)
        let updated = SecItemUpdate(
            query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return true }
        if updated != errSecItemNotFound { delete() }
        var query = self.query
        query[kSecValueData as String] = data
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

    /// A trimmed http(s) URL with a host, or nil. Trailing slashes are ignored.
    static func validURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty,
            let components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            let host = components.host, !host.isEmpty,
            let url = components.url
        else { return nil }
        return url
    }

    /// Store `url` without a trailing slash so `/api/...` paths join cleanly.
    static func storedForm(_ url: URL) -> String {
        var stored = url.absoluteString
        while stored.hasSuffix("/") { stored.removeLast() }
        return stored
    }

    func setServerURL(_ text: String) -> Bool {
        guard let url = Self.validURL(text) else { return false }
        serverURL = Self.storedForm(url)
        defaults.set(serverURL, forKey: Self.serverKey)
        return true
    }

    /// Saves a non-empty token. Empty input removes the stored token.
    /// `hasToken` follows the Keychain, so a failed write is not reported as saved.
    @discardableResult
    func setToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            tokens.delete()
            hasToken = false
            return true
        }
        guard tokens.save(trimmed), tokens.load() == trimmed else {
            hasToken = !(tokens.load() ?? "").isEmpty
            return false
        }
        hasToken = true
        return true
    }

    /// Persist the Settings form. An empty token field keeps the token already saved.
    @discardableResult
    func apply(server: String, token: String) -> Bool {
        guard setServerURL(server) else { return false }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return setToken(trimmed)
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

/// Owns settings and the API client for the app lifetime, so grading always
/// reads the same store that Settings writes.
final class GraderSession: ObservableObject {
    let settings: AppSettings
    let api: APIClient

    init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        self.api = APIClient(config: { [settings] in settings.config })
    }
}
