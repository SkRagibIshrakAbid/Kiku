import AVFoundation
import Foundation

/// `Kiku --transcribe-file <audio> [--no-translate]`: runs a recording through the same pipeline as
/// the app (speech-to-text → sentence builder → Apple Translation → the LLM if its server is running) and
/// prints the conversation lines. For checking quality and speed without the UI or audio permissions.
enum FileTest {
    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(text: String, start: Double, end: Double)] = []
        func add(_ text: String, _ start: Double, _ end: Double) { lock.withLock { items.append((text, start, end)) } }
        var all: [(text: String, start: Double, end: Double)] { lock.withLock { items } }
    }

    struct Line {
        let id: UUID
        let kind: LineKind
        var text: String
        let start: Double
        var end: Double
        var pieces = 1      // how many recognizer pieces were joined into it
    }

    static func run(path: String, pair: LanguagePair = .default, translate: Bool = true) async -> Int32 {
        let url = URL(fileURLWithPath: path)
        guard let file = try? AVAudioFile(forReading: url) else {
            print("Can't read \(path)"); return 1
        }
        print("Languages: \(pair.displayLabel) (\(pair.source) → \(pair.target))")
        if !(await Transcriber.assetsInstalled(pair.sourceLocale)) { print("Downloading the \(pair.source) speech model…") }
        let transcriber = Transcriber(locale: pair.sourceLocale)
        let collector = Collector()
        let t0 = Date()
        do {
            try await transcriber.start { event in
                if case let .final(text, start, end) = event, !text.isEmpty { collector.add(text, start, end) }
            }
        } catch {
            print("Speech recognition failed to start: \(error)"); return 1
        }
        print("Model load: \(String(format: "%.2f", Date().timeIntervalSince(t0)))s")

        let converter = PCMConverter(target: .speech16k)
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)   // 100 ms, like live audio
        let t1 = Date()
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
                  (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0 else { break }
            guard let mono = converter.convert(buffer) else { continue }
            transcriber.feed(mono)
        }
        await transcriber.stop()
        let duration = Double(file.length) / file.processingFormat.sampleRate
        print("Audio \(String(format: "%.1f", duration))s processed in \(String(format: "%.2f", Date().timeIntervalSince(t1)))s\n")

        if ProcessInfo.processInfo.environment["LT_RAW"] != nil {
            for p in collector.all { print(String(format: "RAW [%5.1f–%5.1f] ", p.start, p.end) + p.text) }
        }
        // Same sentence building as the app.
        let builder = SentenceBuilder(language: pair.source)
        var lines: [Line] = []
        for phrase in collector.all {
            for action in builder.ingest(text: phrase.text, start: phrase.start, end: phrase.end) {
                switch action {
                case let .newLine(id, kind, text, start, end):
                    lines.append(Line(id: id, kind: kind, text: text, start: start, end: end))
                case let .extendLine(id, text, end):
                    if let i = lines.firstIndex(where: { $0.id == id }) {
                        lines[i].text = text
                        lines[i].end = end
                        lines[i].pieces += 1
                    }
                }
            }
        }

        let llmUp = translate ? await isLLMServerUp() : false
        let model = UserDefaults.standard.string(forKey: "llmModel") ?? AppPaths.defaultModel
        let quick = await QuickTranslator(pair: pair)
        if translate { print("Apple Translation for this pair: \(await QuickTranslator.status(pair))") }
        var context: [ContextLine] = []
        var llmTimes: [Double] = []
        for line in lines {
            switch line.kind {
            case .interjection:
                var known = builder.knownTranslation(line.text, target: pair.target)
                if known == nil, translate { known = await quick.translate(line.text) }
                print("      ↳ \(line.text)\(translate ? "  · " + (known ?? "?") : "")")
            case .sentence:
                let joined = line.pieces > 1 ? "  [joined \(line.pieces) pieces]" : ""
                print("[\(String(format: "%5.1f–%5.1f", line.start, line.end))] \(line.text)\(joined)")
                guard translate else { continue }
                let tq = Date()
                let quickEN = await quick.translate(line.text) ?? "(no quick translation)"
                print("    Quick: \(quickEN)  (\(ms(Date().timeIntervalSince(tq))))")
                if llmUp {
                    let tl = Date()
                    let english = (try? await LLMTranslator(model: model, pair: pair).translate(
                        original: line.text, context: Array(context.suffix(6)), glossary: "",
                        onPartial: { _ in })) ?? "(LLM failed)"
                    let elapsed = Date().timeIntervalSince(tl)
                    llmTimes.append(elapsed)
                    print("    LLM:   \(english)  (\(ms(elapsed)))")
                    context.append(ContextLine(original: line.text, translation: english))
                }
            }
        }

        let sentences = lines.filter { $0.kind == .sentence }
        let sentenceEnds: Set<Character> = ["。", "？", "！", "?", "!"]
        let multi = sentences.filter { s in s.text.dropLast().contains { sentenceEnds.contains($0) } }.count
        print("""

        Summary: \(collector.all.count) recognizer phrases → \(sentences.count) sentence lines + \
        \(lines.count - sentences.count) interjections; \(sentences.filter { $0.pieces > 1 }.count) sentences joined \
        from cut-off pieces; \(multi) lines still holding more than one sentence; \
        \(sentences.filter { $0.text.count > builder.rules.maxLength }.count) over \(builder.rules.maxLength) characters.
        """)
        if !llmTimes.isEmpty {
            print("LLM average \(ms(llmTimes.reduce(0, +) / Double(llmTimes.count))) per sentence")
        } else if translate && !llmUp {
            print("(LLM server not running on port \(AppPaths.llmPort): LLM step skipped)")
        }
        return collector.all.isEmpty ? 2 : 0
    }

    private static func ms(_ seconds: Double) -> String { "\(Int(seconds * 1000)) ms" }

    private static func isLLMServerUp() async -> Bool {
        let url = LLMServer.baseURL.appending(path: "v1/models")
        guard let (_, response) = try? await URLSession.shared.data(from: url) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}
