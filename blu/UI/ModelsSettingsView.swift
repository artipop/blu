import SwiftUI

/// Settings ▸ Models: the command parsing model and the voice model, from the providers' lists (D40).
struct ModelsSettingsView: View {
    @Environment(ModelCatalog.self) private var catalog

    var body: some View {
        Form {
            Section {
                ModelPicker(role: .commands, title: "Command parsing")
                Text("Works out what you said and who it's for. Only models that answer by a JSON schema are listed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ModelPicker(role: .voice, title: "Voice")
                Text("Runs the spoken conversation: GPT-Live, or Gemini Live once its key is in the voice settings. Takes effect the next time you turn the voice on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ConversationChoiceSection()
            Section {
                HStack {
                    status
                    Spacer()
                    if catalog.isRefreshing { ProgressView().controlSize(.small) }
                    Button("Refresh") { Task { await catalog.refresh() } }
                        .disabled(catalog.isRefreshing)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { catalog.refreshIfStale() }
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let fetchedAt = catalog.fetchedAt {
                Text("The list is from \(fetchedAt.formatted(date: .abbreviated, time: .shortened))")
            } else {
                Text("The list hasn't loaded yet, so the built-in models are used")
            }
            if let error = catalog.lastError {
                Text(error).foregroundStyle(.red)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// Which agent conversation a phrase goes to: the parser's word, or a decision model with probabilities (D46).
/// On is `concurrent`, the mode the evals favor (no added latency); `afterParse` stays for evals.
private struct ConversationChoiceSection: View {
    @AppStorage(ConversationChoiceSettings.modeKey) private var mode = ConversationChooserMode.parser.rawValue
    @AppStorage(ConversationChoiceSettings.askMarginKey) private var askMargin = ConversationChoiceSettings.defaultAskMargin

    var body: some View {
        Section {
            Toggle("Choose the conversation with a decision model", isOn: Binding(
                get: { mode != ConversationChooserMode.parser.rawValue },
                set: { mode = ($0 ? ConversationChooserMode.concurrent : .parser).rawValue }))
            if mode != ConversationChooserMode.parser.rawValue {
                ModelPicker(role: .decisions, title: "Decision model")
                LabeledContent("Ask when closer than") {
                    HStack {
                        Slider(value: $askMargin, in: 0...0.8, step: 0.05)
                        Text(askMargin, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
            Text("Which agent conversation a phrase continues, or whether it starts a new one. Off: the command parser decides. On: a decision model does, giving each conversation a probability; when the two likeliest are closer than the threshold, blu asks you. Experimental: needs the OpenAI Decisions API for your key.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ModelPicker: View {
    @Environment(ModelCatalog.self) private var catalog
    let role: ModelRole
    let title: LocalizedStringKey

    var body: some View {
        let saved = catalog.saved(role) ?? ""
        let models = catalog.available(role)
        VStack(alignment: .leading, spacing: 4) {
            Picker(title, selection: Binding(get: { saved }, set: { catalog.pick($0, for: role) })) {
                Text("Automatic (\(catalog.automatic(role) ?? "—"))").tag("")
                Divider()
                ForEach(models) { model in
                    Text(label(model)).tag(model.id)
                }
                // A pick that is no longer listed stays visible, so it can be seen and changed.
                if !saved.isEmpty, !models.contains(where: { $0.id == saved }) {
                    Text("\(saved) (not available)").tag(saved)
                }
            }
            if !saved.isEmpty, let effective = catalog.resolved(role), effective != saved {
                Text("\(saved) is not available, \(effective) is used instead.")
                    .font(.caption).foregroundStyle(.orange)
            } else if let shutdown = catalog.info(saved)?.shutdown {
                Text("\(saved) is deprecated and will be turned off on \(shutdown.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func label(_ model: ModelInfo) -> String {
        guard let shutdown = model.shutdown else { return model.id }
        return String(localized: "\(model.id) (deprecated, until \(shutdown.formatted(date: .numeric, time: .omitted)))")
    }
}
