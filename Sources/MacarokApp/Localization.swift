import Foundation
import SwiftUI

enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system = "system"
    case english = "en"
    case french = "fr"
    case german = "de"
    case italian = "it"
    case spanish = "es"
    case chinese = "zh-Hans"
    case japanese = "ja"

    var id: String { rawValue }

    static let supportedCodes: [String] = ["en", "fr", "de", "it", "es", "zh-Hans", "ja"]

    /// Displayed in its own language so any user can always locate their language.
    var displayName: String {
        switch self {
        case .system: return L10n.tr("System Default")
        case .english: return "English"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .italian: return "Italiano"
        case .spanish: return "Español"
        case .chinese: return "中文 (简体)"
        case .japanese: return "日本語"
        }
    }

    var resolvedCode: String {
        if self != .system { return rawValue }
        for preferred in Locale.preferredLanguages {
            let lower = preferred.lowercased()
            if lower.hasPrefix("fr") { return "fr" }
            if lower.hasPrefix("de") { return "de" }
            if lower.hasPrefix("it") { return "it" }
            if lower.hasPrefix("es") { return "es" }
            if lower.hasPrefix("zh") { return "zh-Hans" }
            if lower.hasPrefix("ja") { return "ja" }
            if lower.hasPrefix("en") { return "en" }
        }
        return "en"
    }

    var locale: Locale {
        self == .system ? Locale(identifier: resolvedCode) : Locale(identifier: rawValue)
    }
}

/// Fast runtime localization backed by the bundled `.lproj/Localizable.strings` catalogs
/// (`en`, `fr`, `de`, `it`, `es`, `zh-Hans`, `ja`), supporting instant live language switching.
enum L10n {
    private static let lock = NSLock()
    private static var _activeLanguage: AppLanguage = .system
    private static var cache: [String: [String: String]] = [:]

    static var activeLanguage: AppLanguage {
        lock.lock(); defer { lock.unlock() }
        return _activeLanguage
    }

    static func apply(_ language: AppLanguage, persistAppleLanguages: Bool = false) {
        lock.lock()
        _activeLanguage = language
        lock.unlock()

        if persistAppleLanguages {
            if language == .system {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
            }
        }
    }

    static func tr(_ key: String) -> String {
        let lang = activeLanguage
        return tr(key, language: lang)
    }

    static func tr(_ key: String, language: AppLanguage) -> String {
        let code = language.resolvedCode
        if let value = stringsTable(for: code)[key] {
            return value
        }
        if code != "en", let fallback = stringsTable(for: "en")[key] {
            return fallback
        }
        return key
    }

    static func stringsTable(for code: String) -> [String: String] {
        lock.lock()
        if let cached = cache[code] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let loaded = loadStringsTable(for: code)
        lock.lock()
        cache[code] = loaded
        lock.unlock()
        return loaded
    }

    private static func loadStringsTable(for code: String) -> [String: String] {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("\(code).lproj/Localizable.strings"))
        }
        // Development / `swift test` / `swift run` fallback relative to source tree.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(repoRoot.appendingPathComponent("Support/Localization/\(code).lproj/Localizable.strings"))

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let dict = NSDictionary(contentsOf: url) as? [String: String] {
                return dict
            }
        }
        return [:]
    }
}
