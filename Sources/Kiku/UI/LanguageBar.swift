import SwiftUI

/// "[Japanese ▾] ⇄ [English ▾]": what is spoken and what to translate it into, like a translator app.
struct LanguageBar: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        let pair = engine.languagePair
        let catalog = engine.languages
        HStack(spacing: 2) {
            Menu {
                let recent = engine.recentPairs.filter { $0 != pair }
                if !recent.isEmpty {
                    Section("Recent") {
                        ForEach(recent, id: \.self) { recentPair in
                            Button(recentPair.displayLabel) { engine.languagePair = recentPair }
                        }
                    }
                }
                Picker("Spoken language", selection: Binding(
                    get: { pair.source },
                    set: { id in Task { await engine.setSourceLanguage(id) } })) {
                    ForEach(catalog.sources) { option in
                        Text(label(option)).tag(option.id)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(LanguagePair.displayName(pair.source, regional: false))
            }
            .help("Spoken language: \(LanguagePair.displayName(pair.source))")
            .fixedSize()

            Button {
                engine.swapLanguages()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
            }
            .buttonStyle(.borderless)
            .disabled(engine.swapTarget == nil)
            .help(engine.swapTarget == nil
                  ? "\(LanguagePair.displayName(pair.target, regional: false)) can't be recognized as speech, so the languages can't be swapped"
                  : "Swap languages")

            Menu {
                Picker("Translate into", selection: Binding(
                    get: { pair.target },
                    set: { engine.setTargetLanguage($0) })) {
                    ForEach(catalog.targets) { option in
                        Text(label(option)).tag(option.id)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(catalog.target(pair.target)?.name ?? LanguagePair.displayName(pair.target, regional: false))
            }
            .help("Translate into: \(catalog.target(pair.target)?.name ?? pair.target)")
            .fixedSize()
        }
        .disabled(engine.isRunning || engine.isStarting)
        .task {
            if catalog.sources.isEmpty { await catalog.loadSources() }
            if catalog.targetsSource != pair.source { await catalog.loadTargets(for: pair.source) }
        }
    }

    private func label(_ option: LanguageCatalog.Option) -> String {
        switch option.status {
        case .installed: return option.name
        case .download: return "\(option.name)  ↓"
        case .modelOnly: return "\(option.name)  (local model only)"
        }
    }
}
