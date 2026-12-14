import Foundation
import Translation

/// Fast on-device translation with Apple's Translation framework, for one language pair.
/// Used for the instant line while the LLM works on the better one.
@MainActor
final class QuickTranslator {
    let pair: LanguagePair
    private var session: TranslationSession?
    private var unavailable = false

    init(pair: LanguagePair) { self.pair = pair }

    static func status(_ pair: LanguagePair) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: pair.sourceLanguage, to: pair.targetLanguage)
    }

    static func isInstalled(_ pair: LanguagePair) async -> Bool { await status(pair) == .installed }

    func translate(_ text: String) async -> String? {
        guard !text.isEmpty, !unavailable else { return nil }
        if session == nil {
            guard await Self.isInstalled(pair) else { unavailable = true; return nil }
            session = TranslationSession(installedSource: pair.sourceLanguage, target: pair.targetLanguage)
        }
        do {
            return try await session?.translate(text).targetText
        } catch {
            NSLog("Kiku: quick translation failed: \(error)")
            return nil
        }
    }
}
