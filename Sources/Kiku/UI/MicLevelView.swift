import SwiftUI

/// Automatic or manual microphone level, for Settings and the toolbar. Works while recording.
struct MicLevelControls: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        Toggle("Adjust the level automatically", isOn: $engine.micGainAutomatic)
        LabeledContent("Level") {
            HStack {
                Slider(value: $engine.micGainDB,
                       in: Double(MicGain.manualRange.lowerBound)...Double(MicGain.manualRange.upperBound)) { Text("Microphone level") }
                    .labelsHidden()
                    .frame(minWidth: 150)
                Text(MicGain.label(Float(engine.micGainDB))).monospacedDigit().frame(width: 52, alignment: .trailing)
                Button("Reset") { engine.micGainDB = 0 }.disabled(engine.micGainDB == 0)
            }
        }
        .disabled(engine.micGainAutomatic)
        if engine.isRunning, let gain = engine.currentMicGainDB {
            LabeledContent("Now") {
                HStack {
                    LevelMeterView(level: engine.level).frame(width: 150, height: 6)
                    Text(MicGain.label(gain)).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                }
            }
        }
        Text(engine.micGainAutomatic
             ? "Quiet voices are raised and loud ones lowered; background noise is left alone."
             : "Raise it if quiet voices are missed. Lower it if the meter turns orange.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Toolbar button for the microphone level, shown when a microphone is the source.
struct MicLevelButton: View {
    private let isOpen = State(initialValue: false)

    var body: some View {
        Button { isOpen.wrappedValue.toggle() } label: { Label("Microphone Level", systemImage: "slider.horizontal.3") }
            .help("Microphone level: automatic or manual")
            .popover(isPresented: isOpen.projectedValue, arrowEdge: .bottom) {
                Form { Section("Microphone level") { MicLevelControls() } }
                    .formStyle(.grouped)
                    .frame(width: 400)
                    .fixedSize(horizontal: false, vertical: true)
            }
    }
}
