import Foundation

/// What is spoken (a speech-recognition locale, e.g. "ja-JP") and what to translate it into (e.g. "en").
struct LanguagePair: Codable, Hashable, Sendable {
    var source: String
    var target: String

    static let `default` = LanguagePair(source: "ja-JP", target: "en")

    var sourceLocale: Locale { Locale(identifier: source) }
    var sourceLanguage: Locale.Language { Locale.Language(identifier: source) }
    var targetLanguage: Locale.Language { Locale.Language(identifier: target) }
    var sourceCode: String { Self.code(source) }
    var targetCode: String { Self.code(target) }

    /// English names, for the LLM prompts: "Japanese", "Traditional Chinese", "Cantonese".
    var sourceName: String { Self.promptName(source) }
    var targetName: String { Self.promptName(target) }

    /// "JA → EN"
    var shortLabel: String { "\(sourceCode.uppercased()) → \(targetCode.uppercased())" }
    /// "Japanese → English", in the user's language.
    var displayLabel: String { "\(Self.displayName(source, regional: false)) → \(Self.displayName(target, regional: false))" }

    static func code(_ id: String) -> String { Locale.Language(identifier: id).languageCode?.identifier ?? id }

    static func promptName(_ id: String) -> String {
        let language = Locale.Language(identifier: id)
        let english = Locale(identifier: "en")
        switch language.languageCode?.identifier {
        case "zh":
            let traditional = language.script?.identifier == "Hant"
                || ["TW", "HK", "MO"].contains(language.region?.identifier ?? "")
            return traditional ? "Traditional Chinese" : "Simplified Chinese"
        case "yue": return "Cantonese"
        case let code?: return english.localizedString(forLanguageCode: code) ?? id
        case nil: return id
        }
    }

    /// Name in the user's own language. With `regional`, the region too: "English (United Kingdom)".
    static func displayName(_ id: String, regional: Bool = true) -> String {
        let language = Locale.Language(identifier: id)
        if language.languageCode?.identifier == "zh" || language.languageCode?.identifier == "yue" {
            // "Chinese (Traditional)" reads better than "Chinese (Taiwan)" for a translation target.
            return Locale.current.localizedString(forIdentifier: id) ?? id
        }
        if regional { return Locale.current.localizedString(forIdentifier: id) ?? id }
        let code = language.languageCode?.identifier ?? id
        return Locale.current.localizedString(forLanguageCode: code) ?? id
    }

    /// True when the two sides are the same language (not allowed).
    var isSameLanguage: Bool { sourceCode == targetCode }
}
