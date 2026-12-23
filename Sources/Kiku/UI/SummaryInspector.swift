import AppKit
import SwiftUI

/// The selected session's summary: updated by the local model every minute while recording, and written in full after Stop.
struct SummaryInspector: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        if let session = engine.library.selected {
            VStack(alignment: .leading, spacing: 0) {
                header(session)
                Divider()
                ScrollView {
                    content(session)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Summary").font(.headline)
                    Text("Written by the local model").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                notice("Record a conversation and its summary appears here.", systemImage: "text.alignleft")
                    .padding(16)
                Spacer()
            }
        }
    }

    private func header(_ session: Session) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Summary").font(.headline)
                Text(status(session)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if engine.summarizingID == session.id {
                ProgressView().controlSize(.small)
            }
            Menu {
                Button("Regenerate") { engine.regenerateSummary(session.id) }
                    .disabled(session.sentences.isEmpty || engine.summarizingID == session.id)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shownText(session) ?? "", forType: .string)
                }
                .disabled(shownText(session) == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func content(_ session: Session) -> some View {
        let summarizing = engine.summarizingID == session.id
        if summarizing && !engine.summaryDraft.isEmpty {
            MarkdownText(engine.summaryDraft)
        } else if let text = shownText(session) {
            MarkdownText(text)
        } else if let error = engine.summaryError[session.id] {
            notice(error, systemImage: "exclamationmark.triangle")
        } else if session.sentences.isEmpty {
            notice(engine.library.recordingSessionID == session.id
                   ? waitingText
                   : "Nothing to summarize yet. Record a conversation and the summary appears here.",
                   systemImage: "text.alignleft")
        } else if !engine.llmEnabled || engine.llmState != .ready {
            modelNotice
        } else {
            notice(engine.library.recordingSessionID == session.id
                   ? waitingText : "Waiting to write the summary…",
                   systemImage: "hourglass")
        }
    }

    @ViewBuilder
    private var modelNotice: some View {
        switch engine.llmState {
        case .starting:
            notice("The local model is loading. The summary is written as soon as it's ready.", systemImage: "hourglass")
        case .notInstalled:
            VStack(alignment: .leading, spacing: 10) {
                notice("Summaries are written by the local model, which isn't downloaded yet.", systemImage: "cpu")
                Button("Download the Local Model…") { engine.installer.showSheet = true }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                notice(message, systemImage: "exclamationmark.triangle")
                Button("Restart the local model") { engine.restartLLM() }
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                notice("Summaries are written by the local model, which is turned off.", systemImage: "cpu")
                Button("Turn on the local model") { engine.llmEnabled = true }
            }
        }
    }

    private func notice(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .foregroundStyle(.secondary)
            .font(.callout)
    }

    /// The running summary until the full one replaces it.
    private func shownText(_ session: Session) -> String? { session.notes?.summary ?? session.summary?.text }

    private var waitingText: String {
        engine.liveNotesEnabled ? "The summary appears after the first minute and is updated every minute."
                                : "The summary is written when this recording stops."
    }

    private func status(_ session: Session) -> String {
        if engine.summarizingID == session.id { return "Writing…" }
        let recording = engine.library.recordingSessionID == session.id
        if recording, engine.liveNotesEnabled, engine.llmState == .ready {
            if engine.liveNotesFailed { return "The last update failed · trying again within a minute" }
            if session.notes?.summary != nil, let updated = session.notes?.updatedAt {
                return "Live · updated \(updated.formatted(date: .omitted, time: .shortened))"
            }
        }
        guard let summary = session.summary else { return "Written by the local model" }
        let ago = summary.updatedAt.formatted(.relative(presentation: .named))
        var text = "Updated \(ago) · covers \(summary.recordingCount) recording\(summary.recordingCount == 1 ? "" : "s")"
        if recording { text += engine.liveNotesEnabled ? " · updates every minute" : " · updates when you stop" }
        else if session.summaryOwed { text += " · update pending" }
        return text
    }
}

/// Renders the summary's markdown: ## headings, - bullets, and inline **bold** / *italic*.
struct MarkdownText: View {
    let markdown: String
    init(_ markdown: String) { self.markdown = markdown }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text):
                    Text(inline(text)).font(.subheadline.weight(.semibold)).padding(.top, 8)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                    }
                case .paragraph(let text):
                    Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .font(.callout)
        .lineSpacing(2)
    }

    private enum Block { case heading(String), bullet(String), paragraph(String) }

    private var blocks: [Block] {
        markdown.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return nil }
            if line.hasPrefix("#") { return .heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                return .bullet(String(line.dropFirst(2)))
            }
            return .paragraph(line)
        }
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
