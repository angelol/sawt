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
        if let k = try? Self.readKeychain(), !k.isEmpty { return k }
        if let k = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !k.isEmpty { return k }
        return nil
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            switch status {
            case errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable:
                return "Cannot access the login Keychain (\(status)). Check that it’s unlocked in Keychain Access and try again."
            default:
                let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Unknown error"
                return "Keychain error \(status). \(reason)"
            }
        }
    }

    static func keychainQuery(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    /// Only migrate a confirmed missing item. An unreadable item may still exist.
    func migrateKeychain() {
        do {
            guard try Self.readKeychain() == nil,
                  let old = try Self.readKeychain(service: Self.legacyKeychainService),
                  !old.isEmpty else { return }
            try Self.addKey(old, service: Self.keychainService)
            guard try Self.readKeychain() == old else { return }
            SecItemDelete(Self.keychainQuery(Self.legacyKeychainService) as CFDictionary)
        } catch {
            Log.info("Keychain migration skipped. \(error.localizedDescription)")
        }
    }

    private static func addKey(_ key: String, service: String) throws {
        var add = keychainQuery(service)
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func setAPIKey(_ key: String, service: String = keychainService) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KeychainError(status: errSecParam) }
        // Deleting first can lose the saved key if the replacement fails.
        let changes = [kSecValueData as String: Data(trimmed.utf8)]
        let status = SecItemUpdate(keychainQuery(service) as CFDictionary, changes as CFDictionary)
        switch status {
        case errSecSuccess: return
        case errSecItemNotFound: try addKey(trimmed, service: service)
        default: throw KeychainError(status: status)
        }
    }

    static func readKeychain(service: String = keychainService) throws -> String? {
        var query = keychainQuery(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return key
    }
}
