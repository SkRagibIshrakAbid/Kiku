import SwiftUI

/// One session's conversation: each recording under its own divider, the live line at the bottom.
struct ConversationView: View {
    @Environment(Engine.self) private var engine
    let session: Session
    let ui: WindowState

    var body: some View {
        let library = engine.library
        let isRecordingHere = library.recordingSessionID == session.id
        if session.lines.isEmpty && !(isRecordingHere && !library.live.original.isEmpty) {
            EmptySessionView(isRecording: isRecordingHere)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(session.recordings.enumerated()), id: \.element.id) { index, recording in
                            let lines = session.lines(of: recording.id)
                            if !lines.isEmpty || recording.endedAt == nil {
                                RecordingDivider(number: index + 1, recording: recording)
                                ForEach(lines) { line in
                                    switch line.kind {
                                    case .sentence: SentenceRow(line: line).id(line.id)
                                    case .interjection: InterjectionRow(line: line).id(line.id)
                                    }
                                }
                            }
                        }
                        if isRecordingHere && !library.live.original.isEmpty {
                            LiveRow(line: library.live)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.id) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.lines.count) { _, _ in
                    guard isRecordingHere else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: library.live.original) { _, _ in
                    if isRecordingHere { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
    }
}

private struct EmptySessionView: View {
    @Environment(Engine.self) private var engine
    let isRecording: Bool

    var body: some View {
        VStack(spacing: 18) {
            if isRecording {
                Image(systemName: "waveform")
                    .font(.system(size: 44))
                    .foregroundStyle(.red)
                    .symbolEffect(.variableColor.iterative)
                Text("Listening for \(LanguagePair.displayName(engine.languagePair.source, regional: false))…").font(.title3)
                Text("Captions and translations appear here as people talk.")
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    Task { await engine.start(in: engine.library.selectedID) }
                } label: {
                    Image(systemName: "record.circle")
                        .font(.system(size: 30, weight: .medium))
                        .frame(width: 76, height: 76)
                        .background(Circle().fill(Color.red.gradient))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(engine.isRunning || engine.isStarting)
                .help("Start recording (⌘R)")
                Text(engine.isStarting ? (engine.status.isEmpty ? "Starting…" : engine.status) : "Start recording")
                    .font(.title3)
                HStack(spacing: 6) {
                    Text("Translating")
                    LanguageBar().fixedSize()
                }
                .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text("Listening to")
                    SourceMenu().fixedSize()
                }
                .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text("Captions over other apps")
                    CaptionsButton().fixedSize()
                }
                .foregroundStyle(.secondary)
                Text("⌘R starts and stops · the summary is written when you stop")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

private struct RecordingDivider: View {
    let number: Int
    let recording: Recording

    var body: some View {
        HStack(spacing: 10) {
            line
            HStack(spacing: 5) {
                Image(systemName: recording.endedAt == nil ? "record.circle.fill" : "waveform")
                    .foregroundStyle(recording.endedAt == nil ? Color.red : Color.secondary)
                Text(label)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
            line
        }
        .padding(.top, number == 1 ? 0 : 14)
        .padding(.bottom, 4)
    }

    private var line: some View { Rectangle().fill(.quaternary).frame(height: 1) }

    private var label: String {
        var parts = ["Recording \(number)", recording.startedAt.formatted(date: .omitted, time: .shortened), recording.sourceName,
                     recording.pair.displayLabel]
        if recording.endedAt != nil { parts.append(shortDuration(recording.duration)) }
        return parts.joined(separator: " · ")
    }
}

struct SentenceRow: View {
    @Environment(Engine.self) private var engine
    @AppStorage("fontScale") private var fontScale = 1.0
    @AppStorage("showJapanese") private var showOriginal = true
    let line: Utterance

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if showOriginal {
                    Text(line.original)
                        .font(.system(size: 13 * fontScale))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                if line.refining {
                    ProgressView().controlSize(.mini).help("Refining the translation")
                }
                Text(line.wallTime, format: .dateTime.hour().minute().second())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(line.translation ?? "…")
                .font(.system(size: 16 * fontScale, weight: .medium))
                .foregroundStyle(line.isFinalTranslation || !engine.llmEnabled ? .primary : .secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A short reaction someone dropped in: small and separate so the main sentences stay whole.
struct InterjectionRow: View {
    @AppStorage("fontScale") private var fontScale = 1.0
    let line: Utterance

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right").foregroundStyle(.tertiary)
            Text(line.original).foregroundStyle(.secondary)
            if let translation = line.translation {
                Text("·").foregroundStyle(.tertiary)
                Text(translation).italic().foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12 * fontScale))
        .padding(.leading, 18)
        .textSelection(.enabled)
    }
}

struct LiveRow: View {
    @AppStorage("fontScale") private var fontScale = 1.0
    let line: LiveLine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "waveform").foregroundStyle(.red).symbolEffect(.variableColor.iterative)
                Text(line.original).font(.system(size: 13 * fontScale)).foregroundStyle(.secondary)
            }
            if !line.translation.isEmpty {
                Text(line.translation).font(.system(size: 16 * fontScale)).italic().foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .foregroundStyle(.quaternary))
    }
}
