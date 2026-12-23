import AppKit
import SwiftUI

/// Questions that come to a listener's mind, and those people ask, noted by the local model while people talk.
/// A question moves down and gets its answer once the conversation answers it.
struct QuestionsPanel: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        let session = engine.library.selected
        VStack(alignment: .leading, spacing: 0) {
            header(session)
            Divider()
            ScrollView {
                content(session)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func header(_ session: Session?) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Questions").font(.headline)
                Text(status(session)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if let session, engine.updatingNotesID == session.id {
                ProgressView().controlSize(.small).help("Checking the conversation")
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session?.notes?.markdown() ?? "", forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy the questions and answers")
            .disabled(session?.notes?.markdown().isEmpty ?? true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func content(_ session: Session?) -> some View {
        let open = session?.notes?.open ?? [], answered = session?.notes?.answered ?? []
        if let session, !open.isEmpty || !answered.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if open.isEmpty {
                    Text("Nothing open: every question so far has an answer.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(open.reversed()) { QuestionRow(question: $0, sessionID: session.id) }
                if !answered.isEmpty {
                    Text("Answered").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(answered.sorted { ($0.answeredAt ?? $0.askedAt) > ($1.answeredAt ?? $1.askedAt) }) {
                        QuestionRow(question: $0, sessionID: session.id)
                    }
                }
            }
            .animation(.easeOut(duration: 0.2), value: session.notes?.questions)
        } else {
            Label(emptyText(session), systemImage: "questionmark.bubble")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func emptyText(_ session: Session?) -> String {
        if !engine.liveNotesEnabled { return "Live updates are off. Turn them on in Settings → Translation." }
        if !engine.llmEnabled || engine.llmState != .ready { return "Questions are found by the local model, which isn't running." }
        if let session, !session.lines.isEmpty, engine.library.recordingSessionID != session.id {
            return "No questions in this session."
        }
        return "Questions that come to mind while listening, and those people ask, appear here while you record. Each one shows whether it was answered."
    }

    private func status(_ session: Session?) -> String {
        guard let notes = session?.notes, notes.updatedAt != nil else { return "Checked every minute while recording" }
        return "\(notes.open.count) open · \(notes.answered.count) answered"
    }
}

private struct QuestionRow: View {
    @Environment(Engine.self) private var engine
    let question: ListenerQuestion
    let sessionID: UUID

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: question.isOpen ? "questionmark.circle" : "checkmark.circle.fill")
                .foregroundStyle(question.isOpen ? Color.orange : Color.green)
                .accessibilityLabel(question.isOpen ? "Open" : "Answered")
            VStack(alignment: .leading, spacing: 3) {
                Text(question.text)
                    .fontWeight(question.isOpen ? .medium : .regular)
                    .foregroundStyle(question.isOpen ? .primary : .secondary)
                if let answer = question.answer { Text(answer) }
                Label((question.askedInLine == nil ? "Came to mind at " : "Asked at ")
                      + question.askedAt.formatted(date: .omitted, time: .shortened),
                      systemImage: question.askedInLine == nil ? "lightbulb" : "person.wave.2")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { engine.dismissQuestion(question.id, in: sessionID) } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .help("Remove this question")
            .accessibilityLabel("Remove this question")
        }
        .font(.callout)
        .help(question.askedInLine == nil ? "A question a listener might have here; nobody asked it aloud" : "Someone asked this in the conversation")
    }
}
