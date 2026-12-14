import Foundation
import Observation
import Speech
import Translation

/// The languages this Mac can actually do on-device: what can be recognized, and what each can be translated into.
@Observable
@MainActor
final class LanguageCatalog {
    enum Status: Equatable {
        case installed      // ready
        case download       // downloads on first use
        case modelOnly      // Apple can't translate this pair; the local model does it alone
    }

    struct Option: Identifiable, Hashable {
        let id: String
        let name: String
        let status: Status
    }

    private(set) var sources: [Option] = []
    private(set) var targets: [Option] = []
    private(set) var targetsSource = ""

    /// Speech languages (from SpeechTranscriber), installed ones marked.
    func loadSources() async {
        let supported = await SpeechTranscriber.supportedLocales
        let installed = Set(await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) })
        sources = supported
            .map { $0.identifier(.bcp47) }
            .filter { !$0.hasPrefix("mul") }   // "multiple languages" isn't a language you can pick
            .map { Option(id: $0, name: LanguagePair.displayName($0), status: installed.contains($0) ? .installed : .download) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Translation targets for `source`: every language Apple Translation knows (without regional duplicates),
    /// marked by whether Apple can translate this pair.
    func loadTargets(for source: String) async {
        let availability = LanguageAvailability()
        let sourceLanguage = Locale.Language(identifier: source)
        let sourceCode = LanguagePair.code(source)
        var options: [Option] = []
        // One entry per language (the plain one if there is one, e.g. "ar-SA" when only that exists),
        // plus Traditional Chinese.
        let all = await availability.supportedLanguages.map(\.minimalIdentifier)
        let ids = all.filter { id in
            id == "zh-TW" || !id.contains("-")
                || (!all.contains(LanguagePair.code(id)) && all.first { LanguagePair.code($0) == LanguagePair.code(id) } == id)
        }
        for id in ids {
            let language = Locale.Language(identifier: id)
            guard LanguagePair.code(id) != sourceCode || (sourceCode == "zh" && id != Self.chineseVariant(source)) else { continue }
            let status: Status
            switch await availability.status(from: sourceLanguage, to: language) {
            case .installed: status = .installed
            case .supported: status = .download
            default: status = .modelOnly
            }
            let name = id == "zh-TW" ? Locale.current.localizedString(forIdentifier: "zh-Hant") ?? id
                     : id == "zh" ? Locale.current.localizedString(forIdentifier: "zh-Hans") ?? id
                     : LanguagePair.displayName(id, regional: false)
            options.append(Option(id: id, name: name, status: status))
        }
        targets = options.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        targetsSource = source
    }

    private static func chineseVariant(_ source: String) -> String {
        ["zh-TW", "zh-HK"].contains(source) ? "zh-TW" : "zh"
    }

    func source(_ id: String) -> Option? { sources.first { $0.id == id } }
    func target(_ id: String) -> Option? { targets.first { $0.id == id } }

    /// A speech locale for `language`, used by the swap button: "en" → "en-US", "ja" → "ja-JP".
    func speechLocale(for language: String) -> String? {
        let code = LanguagePair.code(language)
        let candidates = sources.filter { LanguagePair.code($0.id) == code }
        if language == "zh-TW" { return candidates.first { $0.id == "zh-TW" }?.id }
        let preferred = ["en": "en-US", "ja": "ja-JP", "zh": "zh-CN", "ko": "ko-KR", "es": "es-ES", "fr": "fr-FR",
                         "de": "de-DE", "it": "it-IT", "pt": "pt-BR", "hi": "hi-IN"][code]
        return candidates.first { $0.id == preferred }?.id ?? candidates.first?.id
    }

    /// The translation-target id for a speech locale's language, used by the swap button: "ja-JP" → "ja".
    func targetID(forSpeechLocale source: String) -> String {
        let code = LanguagePair.code(source)
        if code == "zh" { return Self.chineseVariant(source) }
        return code
    }
}
