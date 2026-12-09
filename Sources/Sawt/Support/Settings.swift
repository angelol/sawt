import Foundation
import Security

/// User settings (R7). Stored in UserDefaults; the API key is in the Keychain.
final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    private enum Key {
        static let microphoneUID = "microphoneUID"
        static let contextEnabled = "contextEnabled"
        static let accurateOCR = "accurateOCR"
        static let delay = "delay"
        static let languages = "languages"
        static let noiseReduction = "noiseReduction"
        static let debugLog = "debugLog"
        static let onboardingShown = "onboardingShown"
    }

    init() {
        defaults.register(defaults: [
            Key.contextEnabled: true,
            // Fast recognition drops diacritics in names (Szczepański, Joaquín).
            Key.accurateOCR: true,
            Key.delay: "low",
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
    var accurateOCR: Bool {
        get { defaults.bool(forKey: Key.accurateOCR) }
        set { defaults.set(newValue, forKey: Key.accurateOCR) }
    }
    /// minimal | low | medium | high | xhigh
    var delay: String {
        get { defaults.string(forKey: Key.delay) ?? "low" }
        set { defaults.set(newValue, forKey: Key.delay) }
    }
    /// Comma-separated language codes, e.g. "en, de". Empty = not sent.
    var languagesText: String {
        get { defaults.string(forKey: Key.languages) ?? "" }
        set { defaults.set(newValue, forKey: Key.languages) }
    }
    /// Self-test overrides that are not saved.
    var testLanguages: [String]?

    var languages: [String] {
        if let testLanguages { return testLanguages }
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

    private static let keychainService = "app.sawt.openai-api-key"

    /// The key from the Keychain. When it's empty, falls back to the
    /// OPENAI_API_KEY environment variable (for development runs from a terminal).
    /// Self-test override that is not saved.
    var testAPIKey: String?

    var apiKey: String? {
        if let k = testAPIKey { return k }
        if let k = Self.readKeychain(), !k.isEmpty { return k }
        if let k = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !k.isEmpty { return k }
        return nil
    }

    var hasKeychainKey: Bool { !(Self.readKeychain() ?? "").isEmpty }

    func setAPIKey(_ key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: Self.keychainService]
        SecItemDelete(query as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = trimmed.data(using: .utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func readKeychain() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
