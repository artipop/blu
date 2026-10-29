import SwiftUI

/// Last lines of the conversation, clarification chips and the command field.
struct ConversationStrip: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let lines = model.conversation.suffix(6)
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { offset, line in
                        ConversationLineView(line: line)
                            .opacity(0.45 + 0.55 * Double(offset + 1) / Double(lines.count))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeOut(duration: 0.2), value: model.conversation.last?.id)
            }

            if let clarification = model.clarification {
                clarificationChips(clarification)
            }

            HStack(spacing: 10) {
                Image(systemName: "text.bubble")
                    .foregroundStyle(.white.opacity(0.5))
                TextField("Синий, сделай …", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit(submit)
                    .accessibilityLabel("Команда")
                if !text.isEmpty {
                    Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.85))
                        .help("Отправить")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(focused ? 0.25 : 0.1)))
        }
        .padding(14)
        .background(.ultraThinMaterial.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
        .onAppear { focused = true }
    }

    private func submit() {
        let command = text
        text = ""
        model.submitCommand(command)
    }

    private func clarificationChips(_ clarification: PendingClarification) -> some View {
        HStack(spacing: 8) {
            Text("Кого из них?")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.6))
            ForEach(clarification.candidates, id: \.self) { id in
                if let project = model.project(id) {
                    Button { model.resolveClarification(with: id) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(project.color.swiftUIColor).frame(width: 9, height: 9)
                            Text(project.name)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(project.color.swiftUIColor.opacity(0.22), in: Capsule())
                        .overlay(Capsule().strokeBorder(project.color.swiftUIColor.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
            Button { model.dismissClarification() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.5))
                .help("Отменить вопрос")
        }
    }
}

private struct ConversationLineView: View {
    @Environment(AppModel.self) private var model
    let line: ConversationLine

    var body: some View {
        switch line.speaker {
        case .user:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Вы").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                Text(line.text).foregroundStyle(.white.opacity(0.95))
            }
            .font(.system(size: 13))
        case .system:
            Text(line.text)
                .font(.system(size: 13).italic())
                .foregroundStyle(.white.opacity(0.55))
        case .project(let id):
            let project = model.project(id)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle()
                    .fill(project?.color.swiftUIColor ?? .gray)
                    .frame(width: 8, height: 8)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                Text(project?.name ?? "Проект")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(project?.color.swiftUIColor ?? .gray)
                Text(line.text).foregroundStyle(.white.opacity(0.85))
            }
            .font(.system(size: 13))
        }
    }
}

extension BlobColor {
    var swiftUIColor: Color {
        let c = rgb
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

/// Honest voice status: shows that voice is off and why.
struct VoiceStatusPill: View {
    let state: VoiceState
    let reason: String?

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(dotColor).frame(width: 7, height: 7)
            Text(text).lineLimit(1)
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .help(reason ?? text)
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        var result = "Голос: \(Self.name(state))"
        if let reason { result += " — " + Self.shortReason(reason) }
        return result
    }

    /// "Голосовой провайдер не подключён (Этап 3)" → "провайдер не подключён (Этап 3)".
    private static func shortReason(_ reason: String) -> String {
        let trimmed = reason.hasPrefix("Голосовой ") ? String(reason.dropFirst("Голосовой ".count)) : reason
        guard let first = trimmed.first else { return trimmed }
        return first.lowercased() + trimmed.dropFirst()
    }

    static func name(_ state: VoiceState) -> String {
        switch state {
        case .off: "выключен"
        case .connecting: "подключение"
        case .listening: "слушает"
        case .speaking: "говорит"
        case .interrupted: "прерван"
        case .reconnecting: "переподключение"
        case .error: "ошибка"
        }
    }

    private var dotColor: Color {
        switch state {
        case .listening, .speaking: .green
        case .connecting, .reconnecting, .interrupted: .yellow
        case .error: .red
        case .off: .gray
        }
    }
}

struct SyncStatusLabel: View {
    let status: CloudSync.Status

    var body: some View {
        Label(title, systemImage: icon)
            .labelStyle(.titleAndIcon)
            .font(.callout)
            .foregroundStyle(.secondary)
            .help(detail)
    }

    private var title: String {
        switch status {
        case .disabled: "Синк выключен"
        case .running: "Синк iCloud"
        case .failed: "Ошибка синка"
        }
    }

    private var icon: String {
        switch status {
        case .disabled: "icloud.slash"
        case .running: "icloud"
        case .failed: "exclamationmark.icloud"
        }
    }

    private var detail: String {
        switch status {
        case .disabled(let reason): "Синхронизация выключена: \(reason)"
        case .running: "Проекты синхронизируются через iCloud"
        case .failed(let message): "Синхронизация не запустилась: \(message)"
        }
    }
}
