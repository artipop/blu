import SwiftUI

/// Settings ▸ Prompts (D38): the rules of command parsing and of the voice, editable; the built-in text is one
/// button away. Edits are stored in the database and synced between Macs.
struct PromptsSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var kind: PromptKind = .commands
    @State private var draft = ""
    @State private var state: PromptLibrary.State?
    @State private var showsBuiltIn = false
    @State private var confirmsReset = false
    @State private var error: String?

    private var isDirty: Bool { draft != state?.text }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $kind) {
                ForEach(PromptKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(kind.summary).font(.callout).foregroundStyle(.secondary)
            statusLine

            if showsBuiltIn {
                HSplitView {
                    editor
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Стандартный").font(.caption).foregroundStyle(.secondary)
                        ScrollView {
                            Text(model.prompts.builtInText(kind))
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(minWidth: 280)
                }
            } else {
                editor
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }

            HStack {
                Toggle("Показать стандартный", isOn: $showsBuiltIn).toggleStyle(.checkbox)
                Spacer()
                if state?.isCustom == true {
                    Button("Сбросить к стандартному…") { confirmsReset = true }
                }
                Button("Отменить правки") { draft = state?.text ?? "" }
                    .disabled(!isDirty)
                Button("Сохранить") { perform { try model.prompts.save(kind, text: draft) } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!isDirty)
            }
            Text("Пишите правила по-английски: модели лучше их понимают, а отвечают всё равно на языке пользователя. "
                 + "Контекст (проекты, разговоры, события) приложение добавляет само.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: showsBuiltIn ? 960 : 640, height: 560)
        .onAppear(perform: reload)
        .onChange(of: kind) { reload() }
        .confirmationDialog("Сбросить «\(kind.title)» к стандартному тексту?", isPresented: $confirmsReset) {
            Button("Сбросить", role: .destructive) { perform { try model.prompts.reset(kind) } }
        } message: {
            Text("Ваша версия удалится на всех Маках.")
        }
    }

    private var editor: some View {
        TextEditor(text: $draft)
            .font(.system(.callout, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            .frame(minWidth: 320)
    }

    @ViewBuilder private var statusLine: some View {
        if state?.needsReview == true {
            HStack {
                Label("В новой версии стандартный текст изменился, и автоматически совместить его с вашим не вышло. "
                      + "Ваша версия работает как была.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Spacer()
                Button("Оставить мою") { perform { try model.prompts.keepOwnVersion(kind) } }
                Button("Взять стандартный") { perform { try model.prompts.reset(kind) } }
            }
            .font(.callout)
        } else if state?.isCustom == true {
            HStack(spacing: 6) {
                Label("Изменён", systemImage: "pencil.circle.fill").foregroundStyle(.blue)
                if let date = state?.updatedAt {
                    Text(date, format: .dateTime.day().month().hour().minute()).foregroundStyle(.secondary)
                }
                if model.promptUpdates[kind] == .merged {
                    Text("· изменения новой версии добавлены в вашу").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        } else {
            Label("Стандартный", systemImage: "checkmark.circle").foregroundStyle(.secondary).font(.callout)
        }
    }

    private func reload() {
        let current = model.prompts.state(kind)
        state = current
        draft = current.text
        error = nil
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            reload()
        } catch {
            self.error = "Не удалось сохранить: \(error.localizedDescription)"
        }
    }
}
