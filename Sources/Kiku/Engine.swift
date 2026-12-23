import AVFoundation
import Foundation
import Observation
import Translation

/// Connects audio capture → speech-to-text → sentence building → translation → the session library,
/// keeps live notes (summary and open questions) while recording, and writes the full summary after a recording stops.
@Observable
@MainActor
final class Engine {
    static let shared = Engine()

    let library = SessionLibrary()
    /// Downloads the local model from inside the app.
    let installer = ModelInstaller()

    // MARK: Settings (persisted)

    /// What is spoken and what it's translated into. Changes only while not recording.
    var languagePair: LanguagePair {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(languagePair), forKey: "languagePair")
            if languagePair != oldValue { Task { await refreshLanguagePair() } }
        }
    }
    let languages = LanguageCatalog()
    /// The last few pairs used for recording, newest first (for the language menu's "Recent" section).
    private(set) var recentPairs: [LanguagePair] = {
        guard let data = UserDefaults.standard.data(forKey: "recentLanguagePairs") else { return [] }
        return (try? JSONDecoder().decode([LanguagePair].self, from: data)) ?? []
    }()

    var source: InputSource {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(source), forKey: "source") }
    }
    var llmEnabled: Bool {
        didSet {
            UserDefaults.standard.set(llmEnabled, forKey: "llmEnabled")
            llmEnabled ? startLLM() : stopLLM()
        }
    }
    var model: String {
        didSet { UserDefaults.standard.set(model, forKey: "llmModel") }
    }
    var glossary: String {
        didSet { UserDefaults.standard.set(glossary, forKey: "glossary") }
    }

    /// Raise or lower the microphone by itself, or by `micGainDB`. Both can change while recording.
    var micGainAutomatic: Bool {
        didSet { UserDefaults.standard.set(micGainAutomatic, forKey: "micGainAutomatic"); applyMicGain() }
    }
    var micGainDB: Double {
        didSet { UserDefaults.standard.set(micGainDB, forKey: "micGainDB"); applyMicGain() }
    }
    /// Update the summary and the questions every minute while recording.
    var liveNotesEnabled: Bool {
        didSet { UserDefaults.standard.set(liveNotesEnabled, forKey: "liveNotesEnabled") }
    }

    // MARK: State

    private(set) var isRunning = false
    private(set) var isStarting = false
    private(set) var status = ""
    var errorMessage: String?
    private(set) var level: Float = 0
    /// The gain on the microphone right now (nil when not recording one).
    private(set) var currentMicGainDB: Float?
    private(set) var llmState: LLMServer.State = .off
    /// Apple Translation for the current pair: installed, needs a download, or not offered (the local model only).
    private(set) var translationStatus: LanguageCatalog.Status = .installed
    private(set) var recordingStartedAt: Date?
    /// The session being summarized right now, and its summary so far.
    private(set) var summarizingID: UUID?
    private(set) var summaryDraft = ""
    private(set) var summaryError: [UUID: String] = [:]
    var showSummary = true
    var showQuestions = true
    /// The session whose live notes are being updated right now, and whether the last update failed.
    private(set) var updatingNotesID: UUID?
    private(set) var liveNotesFailed = false
    /// For `--demo-session`: play this file instead of capturing audio, then stop.
    var demoFile: URL?
    /// Set to ask SwiftUI to download the current pair's translation pack.
    var translationDownload: TranslationSession.Configuration?

    private(set) var apps: [AudioApp] = []
    private(set) var micDevices: [InputDevice] = []

    // MARK: Pipeline parts

    private var capture: AudioCapture?
    private var transcriber: Transcriber?
    private var builder = SentenceBuilder()
    private var recordingPair = LanguagePair.default
    // Separate sessions so the live line and finished phrases never wait on each other.
    private var quick = QuickTranslator(pair: .default)
    private var quickLive = QuickTranslator(pair: .default)
    private let server = LLMServer()
    private var eventsTask: Task<Void, Never>?
    private var eventsContinuation: AsyncStream<TranscriptEvent>.Continuation?
    private var sessionStart = Date()
    private var currentRecordingID = UUID()

    private var pendingVolatile: String?
    private var lastVolatileTranslated = ""
    private var volatileTask: Task<Void, Never>?

    private var summaryQueue: [UUID] = []
    private var summaryTask: Task<Void, Never>?

    private var micGain: MicGain?
    private var notesTimer: Task<Void, Never>?
    private var notesTask: Task<Void, Never>?

    private var llmQueue: [UUID] = []
    private var llmWorker: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "source"), let saved = try? JSONDecoder().decode(InputSource.self, from: data) {
            source = saved
        } else {
            source = .system(appBundleID: nil)
        }
        if let data = defaults.data(forKey: "languagePair"), let saved = try? JSONDecoder().decode(LanguagePair.self, from: data),
           !saved.isSameLanguage {
            languagePair = saved
        } else {
            languagePair = .default
        }
        llmEnabled = defaults.object(forKey: "llmEnabled") as? Bool ?? true
        model = defaults.string(forKey: "llmModel") ?? AppPaths.defaultModel
        glossary = defaults.string(forKey: "glossary") ?? ""
        micGainAutomatic = defaults.object(forKey: "micGainAutomatic") as? Bool ?? true
        micGainDB = defaults.double(forKey: "micGainDB")
        liveNotesEnabled = defaults.object(forKey: "liveNotesEnabled") as? Bool ?? true
    }

    // MARK: App lifecycle

    func launch() {
        library.load()
        if library.selectedID == nil { library.selectedID = library.sessions.first?.id }
        refreshDevices()
        if llmEnabled { startLLM() }
        installer.onFinished = { [weak self] in
            guard let self else { return }
            if self.llmEnabled { self.restartLLM() } else { self.llmEnabled = true }
        }
        // First launch from the DMG: offer the model download once (it's optional).
        if llmEnabled, !LLMServer.isInstalled(model: model), !UserDefaults.standard.bool(forKey: "modelSetupDismissed") {
            installer.showSheet = true
        }
        Task {
            await languages.loadSources()
            await refreshLanguagePair()
            if translationStatus == .download { requestTranslationDownload() }
        }
    }

    func shutdown() {
        installer.cancel()
        capture?.stop()
        if isRunning { library.endRecording() }
        library.saveNow()
        server.stop()
    }

    func translationDownloadFinished() async {
        translationDownload = nil
        await refreshLanguagePair()
    }

    /// Re-reads what's available for the current pair (after a change or a download).
    func refreshLanguagePair() async {
        let pair = languagePair
        await languages.loadTargets(for: pair.source)
        switch await QuickTranslator.status(pair) {
        case .installed: translationStatus = .installed
        case .supported: translationStatus = .download
        default: translationStatus = .modelOnly
        }
    }

    /// Asks macOS to download the current pair's Apple translation pack (it shows its own sheet).
    func requestTranslationDownload() {
        translationDownload = .init(source: languagePair.sourceLanguage, target: languagePair.targetLanguage)
    }

    /// Picks a new "from" language; keeps the "to" language if it still works, otherwise English (or the first one).
    func setSourceLanguage(_ source: String) async {
        guard !isRunning, !isStarting else { return }
        var pair = languagePair
        pair.source = source
        await languages.loadTargets(for: source)
        if pair.isSameLanguage || languages.target(pair.target) == nil {
            pair.target = pair.sourceCode == "en" ? (languages.target("ja") != nil ? "ja" : languages.targets.first?.id ?? "en")
                                                  : (languages.target("en") != nil ? "en" : languages.targets.first?.id ?? "en")
        }
        languagePair = pair
    }

    func setTargetLanguage(_ target: String) {
        guard !isRunning, !isStarting else { return }
        languagePair.target = target
    }

    /// The swap button: only possible when the "to" language can also be recognized.
    var swapTarget: LanguagePair? {
        guard let speech = languages.speechLocale(for: languagePair.target) else { return nil }
        return LanguagePair(source: speech, target: languages.targetID(forSpeechLocale: languagePair.source))
    }

    func swapLanguages() {
        guard !isRunning, !isStarting, let swapped = swapTarget else { return }
        languagePair = swapped
    }

    func refreshDevices() {
        apps = AudioApp.all()
        micDevices = InputDevice.all()
    }

    // MARK: LLM

    func startLLM() {
        server.start(model: model) { [weak self] state in
            self?.llmState = state
            if state == .ready { self?.queueOwedSummaries() }
        }
        llmState = server.state
    }

    func stopLLM() {
        server.stop()
        llmState = .off
    }

    /// Downloads the current model (and Python + mlx-lm if needed), with progress in the setup sheet.
    func downloadModel() {
        installer.showSheet = true
        installer.start(model: model)
    }

    /// Stops the server and deletes the model, Python and mlx-lm. Sessions stay.
    func removeModel() {
        stopLLM()
        installer.removeAll()
        if llmEnabled { startLLM() }   // reports "not installed"
    }

    func restartLLM() {
        stopLLM()
        if llmEnabled { startLLM() }
    }

    // MARK: Session

    func toggle() {
        if isRunning { Task { await stop() } } else { Task { await start(in: library.selectedID) } }
    }

    /// Records into a new session.
    func startInNewSession() {
        guard !isRunning, !isStarting else { return }
        let id = library.newSession()
        Task { await start(in: id) }
    }

    var sourceName: String {
        if demoFile != nil { return "Test file" }
        switch source {
        case .system(nil): return "All system audio"
        case .system(let id?): return apps.first { $0.id == id }?.name ?? "App audio"
        case .mic(nil): return "Default microphone"
        case .mic(let uid?): return micDevices.first { $0.id == uid }?.name ?? "Microphone"
        }
    }

    /// Records into `sessionID` (continuing it), or into a new session if nil.
    func start(in sessionID: UUID?) async {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        errorMessage = nil
        defer { isStarting = false; status = "" }

        if demoFile == nil, source.isMic, !(await MicCapture.requestPermission()) {
            errorMessage = "Microphone access is off. Allow it in System Settings → Privacy & Security → Microphone."
            return
        }

        // Live translation comes first: a summary in progress waits until this recording stops.
        summaryTask?.cancel()
        if let running = summarizingID {
            if !summaryQueue.contains(running) { summaryQueue.insert(running, at: 0) }
        }
        let target = sessionID.flatMap { library.session($0) } != nil ? sessionID! : library.newSession()
        library.selectedID = target
        let pair = languagePair
        recordingPair = pair
        recentPairs = Array(([pair] + recentPairs.filter { $0 != pair }).prefix(4))
        UserDefaults.standard.set(try? JSONEncoder().encode(recentPairs), forKey: "recentLanguagePairs")
        builder = SentenceBuilder(language: pair.source)
        quick = QuickTranslator(pair: pair)
        quickLive = QuickTranslator(pair: pair)
        let languageName = LanguagePair.displayName(pair.source, regional: false)

        // 1. Speech-to-text.
        status = await Transcriber.assetsInstalled(pair.sourceLocale) ? "Starting…" : "Downloading the \(languageName) speech model…"
        let transcriber = Transcriber(locale: pair.sourceLocale)
        let (events, continuation) = AsyncStream<TranscriptEvent>.makeStream()
        do {
            try await transcriber.start { continuation.yield($0) }
        } catch {
            errorMessage = "Couldn't start \(languageName) speech recognition: \(error.localizedDescription)"
            return
        }
        self.transcriber = transcriber
        eventsContinuation = continuation
        eventsTask = Task { [weak self] in
            for await event in events { self?.handle(event) }
        }

        // The first Apple translation in a session takes about a second; get it out of the way now.
        Task {
            _ = await quick.translate("OK")
            _ = await quickLive.translate("OK")
        }
        await refreshLanguagePair()
        if translationStatus == .download { requestTranslationDownload() }

        // 2. Audio.
        let capture: AudioCapture
        if let demoFile {
            let speed = UserDefaults.standard.double(forKey: "demoSpeed")
            capture = FilePlayback(url: demoFile, speed: speed > 0 ? speed : 3) {
                Task { @MainActor in await Engine.shared.stop() }
            }
        } else {
            switch source {
            case .system(let app): capture = SystemAudioTap(appBundleID: app)
            case .mic(let uid): capture = MicCapture(deviceUID: uid)
            }
        }
        let toSpeech = PCMConverter(target: .speech16k)
        let speechQueue = DispatchQueue(label: "Kiku.speech", qos: .userInitiated)
        let meter = LevelMeter()
        let gain = source.isMic ? MicGain(settings: micGainSettings) : nil
        sessionStart = Date()
        guard let recordingID = library.beginRecording(in: target, sourceName: sourceName, pair: pair) else { return }
        currentRecordingID = recordingID
        do {
            try capture.start { buffer in
                guard let mono = toSpeech.convert(buffer) else { return }
                let silenceLevel = gain?.process(mono) ?? Transcriber.silenceLevel
                let level = meter.add(mono.rmsLevel)
                speechQueue.async { transcriber.feed(mono, silenceLevel: silenceLevel) }
                if let level {
                    let gainDB = gain?.gainDB
                    Task { @MainActor in
                        guard Engine.shared.isRunning else { return }
                        Engine.shared.level = level
                        if Engine.shared.currentMicGainDB != gainDB { Engine.shared.currentMicGainDB = gainDB }
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            await transcriber.stop()
            self.transcriber = nil
            continuation.finish()
            eventsContinuation = nil
            library.endRecording()
            return
        }
        self.capture = capture
        micGain = gain
        // The settings may have changed while the recording was starting.
        applyMicGain()
        recordingStartedAt = sessionStart
        isRunning = true
        startLiveNotes()
    }

    private var micGainSettings: MicGain.Settings { .init(automatic: micGainAutomatic, manualDB: Float(micGainDB)) }

    private func applyMicGain() { micGain?.settings = micGainSettings }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        notesTimer?.cancel()
        notesTimer = nil
        capture?.stop()
        capture = nil
        micGain = nil
        // Let the last phrase finish and come through before closing the event stream.
        await transcriber?.stop()
        transcriber = nil
        eventsContinuation?.finish()
        eventsContinuation = nil
        await eventsTask?.value
        eventsTask = nil
        level = 0
        currentMicGainDB = nil
        recordingStartedAt = nil
        let sessionID = library.recordingSessionID
        library.endRecording()
        if let sessionID { queueSummary(sessionID) }
        if demoFile != nil { NSLog("Kiku: demo recording finished") }
    }

    // MARK: Events

    private func handle(_ event: TranscriptEvent) {
        switch event {
        case let .volatile(text, _, _):
            guard !text.isEmpty else { library.live = LiveLine(); return }
            library.live.original = text
            translateVolatile(text)

        case let .final(text, start, end):
            library.live = LiveLine()
            pendingVolatile = nil
            guard !text.isEmpty else { return }
            let speechEnd = sessionStart.addingTimeInterval(end)
            for action in builder.ingest(text: text, start: start, end: end) {
                apply(action, speechEnd: speechEnd)
            }
        }
    }

    /// Puts a sentence-builder result on screen and starts its translations.
    private func apply(_ action: SentenceBuilder.Action, speechEnd: Date) {
        let now = Date()
        switch action {
        case let .newLine(id, kind, text, start, end):
            var line = Utterance(id: id, recordingID: currentRecordingID, kind: kind, original: text,
                                 start: start, end: end, wallTime: now)
            line.textLatency = max(0, now.timeIntervalSince(speechEnd))
            if kind == .interjection { line.quickTranslation = builder.knownTranslation(text, target: recordingPair.target) }
            library.append(line)
            if kind == .interjection, line.quickTranslation != nil { return }   // known reaction: done
            translateQuick(id, text, speechEnd: speechEnd)
            if kind == .sentence, llmEnabled, llmState == .ready { enqueueLLM(id) }

        case let .extendLine(id, text, end):
            // A cut-off sentence continued: show the whole sentence and translate it again.
            library.update(id) {
                $0.original = text
                $0.end = end
                $0.llmTranslation = nil
            }
            translateQuick(id, text, speechEnd: speechEnd)
            if llmEnabled, llmState == .ready { enqueueLLM(id) }
        }
    }

    private func translateQuick(_ id: UUID, _ text: String, speechEnd: Date) {
        Task {
            let translated = await quick.translate(text)
            // Ignore it if the line has grown since.
            guard library.utterance(id)?.original == text else { return }
            library.update(id) {
                $0.quickTranslation = translated
                $0.quickLatency = max(0, Date().timeIntervalSince(speechEnd))
            }
        }
    }

    /// Translates the in-progress phrase at most ~4 times a second, always the newest text.
    private func translateVolatile(_ text: String) {
        pendingVolatile = text
        guard volatileTask == nil else { return }
        volatileTask = Task {
            while let next = pendingVolatile, next != lastVolatileTranslated {
                pendingVolatile = nil
                let translated = await quickLive.translate(next)
                lastVolatileTranslated = next
                if let translated, !library.live.original.isEmpty { library.live.translation = translated }
                try? await Task.sleep(for: .milliseconds(250))
            }
            volatileTask = nil
        }
    }

    private func enqueueLLM(_ id: UUID) {
        if llmQueue.contains(id) { return }   // already waiting; it reads the newest text when its turn comes
        llmQueue.append(id)
        library.update(id) { $0.refining = true }
        guard llmWorker == nil else { return }
        llmWorker = Task {
            while !llmQueue.isEmpty {
                // If people talk faster than the LLM keeps up, skip the oldest lines (they keep the quick translation).
                while llmQueue.count > 3 {
                    let skipped = llmQueue.removeFirst()
                    library.update(skipped) { $0.refining = false }
                }
                let id = llmQueue.removeFirst()
                guard let utterance = library.utterance(id) else { continue }
                let translator = LLMTranslator(model: server.model, pair: recordingPair)
                let speechEnd = sessionStart.addingTimeInterval(utterance.end)
                do {
                    let translated = try await translator.translate(
                        original: utterance.original,
                        context: library.context(before: id, limit: 6),
                        glossary: glossary,
                        onPartial: { _ in })
                    // The sentence may have grown while we waited; then a newer request is queued.
                    guard library.utterance(id)?.original == utterance.original else { continue }
                    library.update(id) {
                        $0.llmTranslation = translated.isEmpty ? nil : translated
                        $0.refining = false
                        $0.llmLatency = max(0, Date().timeIntervalSince(speechEnd))
                    }
                } catch {
                    NSLog("Kiku: LLM translation failed: \(error)")
                    library.update(id) { $0.refining = false }
                }
            }
            llmWorker = nil
        }
    }

    // MARK: Live notes

    /// Checks the conversation once a minute until the recording stops.
    private func startLiveNotes() {
        let custom = UserDefaults.standard.double(forKey: "liveNotesInterval")   // seconds; for tests
        let interval = custom > 0 ? custom : 60
        liveNotesFailed = false
        notesTimer?.cancel()
        notesTimer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                checkConversation()
            }
        }
    }

    private func checkConversation() {
        guard notesTask == nil, isRunning, liveNotesEnabled, llmEnabled, llmState == .ready,
              let id = library.recordingSessionID else { return }
        notesTask = Task {
            do {
                try await catchUpNotes(id, live: true)
                liveNotesFailed = false
            } catch {
                // Nothing is lost: the next check starts from the same line.
                NSLog("Kiku: live notes failed: \(error)")
                liveNotesFailed = true
            }
            notesTask = nil
        }
    }

    /// Brings a session's questions, and while recording (`live`) its summary, up to its newest line.
    private func catchUpNotes(_ id: UUID, live: Bool) async throws {
        updatingNotesID = id
        defer { updatingNotesID = nil }
        while let session = library.session(id), let notes = session.notes {
            // The batch: sentences after the last covered line.
            var end = notes.coveredLines
            var batch: [Utterance] = []
            var characters = 0
            var isFull = false
            for line in session.lines.dropFirst(notes.coveredLines) {
                // The newest sentence may still be growing; leave it for the next check.
                if live, isRunning, line.id == session.sentences.last?.id, Date().timeIntervalSince(line.wallTime) < 10 { break }
                if characters > 0, characters + line.original.count > LiveNotesWriter.batchCharacters { isFull = true; break }
                if line.kind == .sentence {
                    batch.append(line)
                    characters += line.original.count
                }
                end += 1
            }
            guard !batch.isEmpty else { return }
            let new = batch.map(\.original)
            let started = Date()
            let before = session.lines.prefix(notes.coveredLines).filter { $0.kind == .sentence }.map(\.original)
            let earlier = Array(before.suffix(LiveNotesWriter.questionContext))
            let writer = LiveNotesWriter(model: server.model, pair: session.pair)

            // Questions first: they're quick, and an answer should show up as soon as it's found.
            // The latest answers are looked at again too: plans change ("the 15th" → "no, the 20th").
            for question in notes.open.suffix(LiveNotesWriter.maxOpenQuestions) + notes.recentlyAnswered {
                let answer = try await writer.answer(to: question.text, known: question.answer, in: new, earlier: earlier)
                try Task.checkCancellation()
                guard let answer else { continue }
                library.updateNotes(id) { notes in
                    guard let i = notes.questions.firstIndex(where: { $0.id == question.id }) else { return }
                    notes.questions[i].answer = answer.text
                    notes.questions[i].answeredAt = Date()
                }
            }
            let current = library.session(id)?.notes ?? notes
            let found = try await writer.newQuestions(listed: current.questions.map(\.text),
                                                      earlier: Array(before.suffix(LiveNotesWriter.summaryContext)), new: new,
                                                      summary: current.summary ?? session.summary?.text)
            try Task.checkCancellation()
            library.updateNotes(id) { notes in
                notes.questions += found.map { q in
                    ListenerQuestion(text: q.text, askedAt: batch[q.line].wallTime, answer: q.answer,
                                     answeredAt: q.answer == nil ? nil : Date(), askedInLine: q.wasAsked ? batch[q.line].id : nil)
                }
            }
            // After Stop the full summary comes next, so only the questions need the last lines.
            var summary: String?
            if live {
                summary = try await writer.updateSummary(previous: current.summary ?? session.summary?.text,
                                                         earlier: Array(before.suffix(LiveNotesWriter.summaryContext)), new: new)
                try Task.checkCancellation()
            }
            library.updateNotes(id) { notes in
                notes.coveredLines = end
                notes.updatedAt = Date()
                if let summary, !summary.isEmpty { notes.summary = summary }
            }
            NSLog("Kiku: live notes for \(new.count) lines took \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
            // What was said during this check waits for the next one, a minute later. Only a backlog goes on.
            guard isFull else { return }
        }
    }

    /// After Stop: looks for the answers to the questions still open in the whole conversation. While recording,
    /// only the lines around a question and those after it are searched, so this is for longer conversations.
    private func searchOpenQuestions(_ id: UUID) async throws {
        guard let session = library.session(id), let open = session.notes?.open, !open.isEmpty,
              session.sentences.count > LiveNotesWriter.summaryContext else { return }
        updatingNotesID = id
        defer { updatingNotesID = nil }
        let writer = LiveNotesWriter(model: server.model, pair: session.pair)
        for question in open.suffix(LiveNotesWriter.maxSearchedQuestions) {
            let lines = session.sentences.filter { $0.id != question.askedInLine }.map(\.original)
            let answer = try await writer.search(for: question.text, in: lines)
            try Task.checkCancellation()
            guard let answer else { continue }
            library.updateNotes(id) { notes in
                guard let i = notes.questions.firstIndex(where: { $0.id == question.id }) else { return }
                notes.questions[i].answer = answer
                notes.questions[i].answeredAt = Date()
            }
        }
    }

    func dismissQuestion(_ questionID: UUID, in sessionID: UUID) {
        library.updateNotes(sessionID) { notes in
            guard let i = notes.questions.firstIndex(where: { $0.id == questionID }) else { return }
            notes.questions[i].dismissed = true
        }
    }

    // MARK: Summaries

    /// Asks for a summary of `id` once nothing is recording and the LLM is ready.
    func queueSummary(_ id: UUID) {
        guard library.session(id)?.summaryOwed == true || library.session(id)?.summary == nil else { return }
        if !summaryQueue.contains(id) { summaryQueue.append(id) }
        runSummaries()
    }

    /// Writes the summary again from scratch.
    func regenerateSummary(_ id: UUID) {
        if !summaryQueue.contains(id) { summaryQueue.append(id) }
        forceFull.insert(id)
        runSummaries()
    }

    private var forceFull: Set<UUID> = []

    /// Sessions with recordings their summary doesn't cover yet (for example from before the LLM was on).
    func queueOwedSummaries() {
        for session in library.sessions where session.summaryOwed && session.id != library.recordingSessionID {
            if !summaryQueue.contains(session.id) { summaryQueue.append(session.id) }
        }
        runSummaries()
    }

    func summaryIsQueued(_ id: UUID) -> Bool { summaryQueue.contains(id) }

    private func runSummaries() {
        guard summaryTask == nil, !isRunning, !isStarting, llmEnabled, llmState == .ready else { return }
        guard !summaryQueue.isEmpty else { return }
        let id = summaryQueue.removeFirst()
        guard let session = library.session(id), session.sentences.count > 0 else { runSummaries(); return }

        // The whole session if it fits in one request; otherwise the old summary plus what's new.
        let full = forceFull.remove(id) != nil || session.summary == nil
            || Summarizer.chunks(session.lines).count == 1
        let covered = full ? 0 : (session.summary?.recordingCount ?? 0)
        let newRecordings = Set(session.recordings.dropFirst(covered).map(\.id))
        let lines = full ? session.lines : session.lines.filter { newRecordings.contains($0.recordingID) }
        let previous = full ? nil : session.summary?.text
        let recordingCount = session.finishedRecordings

        summarizingID = id
        summaryDraft = ""
        summaryError[id] = nil
        let summarizer = Summarizer(model: server.model, pair: session.pair)
        summaryTask = Task {
            // Let a check that was running at Stop finish, then settle the questions with the last lines.
            await notesTask?.value
            if liveNotesEnabled, !Task.isCancelled {
                do { try await catchUpNotes(id, live: false) } catch { NSLog("Kiku: last questions check failed: \(error)") }
            }
            let started = Date()
            do {
                try Task.checkCancellation()
                let result = try await summarizer.summarize(lines: lines, previous: previous) { text in
                    Task { @MainActor in
                        if Engine.shared.summarizingID == id { Engine.shared.summaryDraft = text }
                    }
                }
                try Task.checkCancellation()
                library.setSummary(id, text: result.text, title: result.title, recordingCount: recordingCount)
                library.saveNow()
                NSLog("Kiku: summary of \(lines.count) lines took \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
            } catch is CancellationError {
                // A recording started; it's queued again.
            } catch {
                if !Task.isCancelled { summaryError[id] = "Couldn't write the summary: \(error.localizedDescription)" }
            }
            // The summary is on screen; now there's time for the questions it didn't settle.
            if liveNotesEnabled, !Task.isCancelled {
                summarizingID = nil
                do { try await searchOpenQuestions(id) } catch { NSLog("Kiku: search for answers failed: \(error)") }
            }
            summarizingID = nil
            summaryDraft = ""
            summaryTask = nil
            runSummaries()
        }
    }
}

/// Averages audio levels and reports one value about every 100 ms. Audio thread only.
final class LevelMeter {
    private var sum: Float = 0
    private var count = 0

    func add(_ rms: Float) -> Float? {
        sum += rms
        count += 1
        guard count >= 6 else { return nil }
        let value = min(1, (sum / Float(count)) * 4)
        sum = 0
        count = 0
        return value
    }
}
