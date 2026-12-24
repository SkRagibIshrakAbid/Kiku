import AVFoundation
import Speech

enum TranscriptEvent: Sendable {
    /// In-progress text that may still change. Times are seconds since the session started.
    case volatile(text: String, start: Double, end: Double)
    /// Text that won't change any more.
    case final(text: String, start: Double, end: Double)
}

/// Streaming speech-to-text with Apple's on-device SpeechAnalyzer, in one locale.
final class Transcriber {
    let locale: Locale
    /// Japanese recognition keeps one phrase open through a whole conversation, so we end phrases ourselves at
    /// pauses. Other languages (tested: English) end phrases at pauses on their own, and forcing it there makes
    /// the recognizer drop the first words after each cut, so they're left alone.
    private let forcedSplits: Bool

    init(locale: Locale) {
        self.locale = locale
        forcedSplits = LanguagePair.code(locale.identifier) == "ja"
    }

    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var converter: PCMConverter?

    // Phrase splitting. SpeechAnalyzer alone can keep one "phrase" open for a whole conversation, so the
    // translation would only arrive at the very end. We close a phrase at a short pause, or after a long stretch.
    private static let sampleRate = 16_000.0
    static let silenceLevel: Float = 0.006       // RMS below this counts as silence
    private static let pauseToSplit = 0.45               // seconds of silence that end a phrase
    private static let maxPhrase = 9.0                   // seconds of talking before we split anyway
    private var samplesFed: Int64 = 0
    private var silentSamples: Int64 = 0
    private var speechSamples: Int64 = 0                 // speech since the last split
    private var phraseStart: Int64?                      // where the current phrase's speech began

    private static func makeModule(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale,
                          transcriptionOptions: [],
                          reportingOptions: [.volatileResults, .fastResults],
                          attributeOptions: [.audioTimeRange])
    }

    static func assetsInstalled(_ locale: Locale) async -> Bool {
        await AssetInventory.status(forModules: [makeModule(locale)]) == .installed
    }

    /// Locales Kiku reserved, oldest first, so the uninstaller can release them all.
    private static let reservedKey = "reservedSpeechLocales"
    private static var ourReservations: [String] {
        get { UserDefaults.standard.stringArray(forKey: reservedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: reservedKey) }
    }

    /// Reserves the locale (macOS keeps reserved models) and downloads its model if needed.
    /// macOS allows only a few reservations, so the oldest one we made is released when the limit is reached.
    static func installAssets(_ locale: Locale) async throws {
        let id = locale.identifier(.bcp47)
        let reserved = await AssetInventory.reservedLocales.map { $0.identifier(.bcp47) }
        if !reserved.contains(id) {
            if reserved.count >= AssetInventory.maximumReservedLocales,
               let oldest = ourReservations.first(where: { $0 != id && reserved.contains($0) }) {
                _ = await AssetInventory.release(reservedLocale: Locale(identifier: oldest))
                ourReservations.removeAll { $0 == oldest }
            }
            _ = try? await AssetInventory.reserve(locale: locale)
        }
        ourReservations = ourReservations.filter { $0 != id } + [id]
        let module = makeModule(locale)
        if await AssetInventory.status(forModules: [module]) == .installed { return }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }

    /// Lets macOS remove the speech models Kiku reserved when nothing else uses them.
    /// Returns the locales released.
    static func releaseAssets() async -> [String] {
        let ours = Set(ourReservations + ["ja-JP"])   // ja-JP: reserved by versions before language choice
        var released: [String] = []
        for locale in await AssetInventory.reservedLocales where ours.contains(locale.identifier(.bcp47)) {
            if await AssetInventory.release(reservedLocale: locale) { released.append(locale.identifier(.bcp47)) }
        }
        ourReservations = []
        return released
    }

    func start(onEvent: @escaping @Sendable (TranscriptEvent) -> Void) async throws {
        try await Self.installAssets(locale)
        let module = Self.makeModule(locale)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
            ?? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!
        converter = PCMConverter(target: format)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        self.continuation = continuation

        let analyzer = SpeechAnalyzer(modules: [module],
                                      options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        try await analyzer.prepareToAnalyze(in: format)

        resultsTask = Task.detached(priority: .userInitiated) {
            do {
                for try await result in module.results {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    let start = result.range.start.seconds
                    let end = CMTimeRangeGetEnd(result.range).seconds
                    if result.isFinal {
                        onEvent(.final(text: text, start: start, end: end))
                    } else {
                        onEvent(.volatile(text: text, start: start, end: end))
                    }
                }
            } catch {
                NSLog("Kiku: transcriber results ended: \(error)")
            }
        }
        try await analyzer.start(inputSequence: stream)
        samplesFed = 0; silentSamples = 0; speechSamples = 0; phraseStart = nil
        self.analyzer = analyzer
    }

    /// Feed 16 kHz mono Float32 audio. Call from one thread only.
    /// Audio quieter than `silenceLevel` counts as a pause.
    func feed(_ buffer: AVAudioPCMBuffer, silenceLevel: Float = Transcriber.silenceLevel) {
        guard let continuation, let analyzer, let converted = converter?.convert(buffer) else { return }
        continuation.yield(AnalyzerInput(buffer: converted))

        let frames = Int64(buffer.frameLength)
        samplesFed += frames
        if buffer.rmsLevel < silenceLevel {
            silentSamples += frames
        } else {
            silentSamples = 0
            speechSamples += frames
            if phraseStart == nil { phraseStart = samplesFed - frames }
        }
        guard forcedSplits, let start = phraseStart else { return }
        let paused = speechSamples > Int64(0.3 * Self.sampleRate) && silentSamples >= Int64(Self.pauseToSplit * Self.sampleRate)
        let tooLong = samplesFed - start > Int64(Self.maxPhrase * Self.sampleRate)
        if paused || tooLong {
            phraseStart = nil
            speechSamples = 0
            let through = CMTime(value: samplesFed, timescale: CMTimeScale(Self.sampleRate))
            Task { try? await analyzer.finalize(through: through) }
        }
    }

    func stop() async {
        continuation?.finish()
        continuation = nil
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        analyzer = nil
        resultsTask?.cancel()
        resultsTask = nil
    }
}
