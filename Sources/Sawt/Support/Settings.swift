import Foundation
import Security

/// User settings (R7). Stored in UserDefaults; the API key is in the Keychain.
final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    private enum Key {
        static let microphoneUID = "microphoneUID"
        static let contextEnabled = "contextEnabled"
        static let delay = "delay"
        static let languages = "languages"
        static let noiseReduction = "noiseReduction"
        static let debugLog = "debugLog"
        static let onboardingShown = "onboardingShown"
    }

    init() {
        defaults.register(defaults: [
            Key.contextEnabled: true,
            // Higher delay waits a little longer before emitting text and is more
            // accurate; even the highest levels are quick enough for dictation.
            Key.delay: "high",
            Key.languages: "",
            Key.noiseReduction: "far_field",
            Key.debugLog: false,
        ])
    }

    /// UID of the selected input device; nil = system default.
    var microphoneUID: String? {
        get { defaults.string(forKey: Key.microphoneUID) }
        set { defaults.set(newValue, forKey: Key.microphoneUID) }
    }
    var contextEnabled: Bool {
        get { defaults.bool(forKey: Key.contextEnabled) }
        set { defaults.set(newValue, forKey: Key.contextEnabled) }
    }
    /// minimal | low | medium | high | xhigh
    var delay: String {
        get { defaults.string(forKey: Key.delay) ?? "high" }
        set { defaults.set(newValue, forKey: Key.delay) }
    }
    /// Comma-separated language codes, e.g. "en, de". Empty = not sent.
    var languagesText: String {
        get { defaults.string(forKey: Key.languages) ?? "" }
        set { defaults.set(newValue, forKey: Key.languages) }
    }
    #if DEBUG
    /// Self-test overrides that are not saved.
    var testLanguages: [String]?
    #endif

    var languages: [String] {
        #if DEBUG
        if let testLanguages { return testLanguages }
        #endif
        return languagesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// "off" | "near_field" | "far_field"
    var noiseReduction: String {
        get { defaults.string(forKey: Key.noiseReduction) ?? "far_field" }
        set { defaults.set(newValue, forKey: Key.noiseReduction) }
    }
    var debugLog: Bool {
        get { defaults.bool(forKey: Key.debugLog) }
        set { defaults.set(newValue, forKey: Key.debugLog) }
    }
    var onboardingShown: Bool {
        get { defaults.bool(forKey: Key.onboardingShown) }
        set { defaults.set(newValue, forKey: Key.onboardingShown) }
    }

    // MARK: - API key (Keychain)

    private static let keychainService = "io.github.angelol.sawt.openai-api-key"
    /// Keychain service used before the bundle ID changed; migrated on first read.
    private static let legacyKeychainService = "app.sawt.openai-api-key"

    /// The key from the Keychain. When it's empty, falls back to the
    /// OPENAI_API_KEY environment variable (for development runs from a terminal).
    #if DEBUG
    /// Self-test override that is not saved.
    var testAPIKey: String?
    #endif

    var apiKey: String? {
        #if DEBUG
        if let k = testAPIKey { return k }
        #endif
        if let k = Self.readKeychain(), !k.isEmpty { return k }
        if let k = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !k.isEmpty { return k }
        return nil
    }

    var hasKeychainKey: Bool { !(Self.readKeychain() ?? "").isEmpty }

    /// Moves a key saved under the old Keychain service name to the current one.
    func migrateKeychain() {
        guard Self.readKeychain() == nil, let old = Self.readKeychain(service: Self.legacyKeychainService) else { return }
        guard setAPIKey(old) else { return }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: Self.legacyKeychainService] as CFDictionary)
    }

    @discardableResult
    func setAPIKey(_ key: String) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.keychainService]
        SecItemDelete(query as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var add = query
        add[kSecValueData as String] = trimmed.data(using: .utf8)
        // Takes effect with the Data Protection Keychain; on non-provisioned macOS
        // builds the file-based login Keychain enforces its own lock state and ACL.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess {
            Log.info("could not save API key to Keychain (status \(status))")
            return false
        }
        return true
    }

    private static func readKeychain(service: String = keychainService) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
