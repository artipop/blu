import SwiftUI

/// One floating blob: the shared blob shader in transparent mode plus a name/state label.
/// Purely visual: mouse handling lives in `BlobHostView`.
struct FloatingBlobView: View {
    @Environment(AppModel.self) private var model
    @Environment(FloatingBlobsController.self) private var floating
    let projectId: UUID

    var body: some View {
        let geometry = floating.geometry(projectId)
        let size = geometry.size
        ZStack(alignment: .topLeading) {
            if floating.style == .flock, let flock = floating.flock(projectId), let project = model.project(projectId) {
                let time = floating.time
                Canvas { context, _ in
                    _ = time
                    let (tint, amount) = floating.flockTint(model.blobState(projectId))
                    flock.draw(in: &context, color: project.color.rgb, tint: tint, tintAmount: amount,
                               glow: 1 - flock.spread)
                }
            } else if let values = floating.values[projectId] {
                Rectangle()
                    .fill(.black)
                    .colorEffect(ShaderLibrary.blobField(
                        .float2(size),
                        .float(Float(floating.time)),
                        .float(1),
                        .float(1), // transparent: no background, premultiplied alpha
                        .floatArray(values)))
            }
            if let project = model.project(projectId) {
                satellites(project)
                label(project)
                    .frame(width: geometry.labelRect.width, height: geometry.labelRect.height)
                    .offset(x: geometry.labelRect.minX, y: geometry.labelRect.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// One small moon per conversation at work when several run in parallel (D34): white ring — working,
    /// amber — waiting for approval, dim — queued.
    @ViewBuilder
    private func satellites(_ project: Project) -> some View {
        let busy = model.orchestrator.conversations(for: project.id).filter(\.hasWork)
        if busy.count > 1 {
            let home = floating.geometry(project.id).home
            ForEach(Array(busy.prefix(6).enumerated()), id: \.element.id) { index, conversation in
                let angle = (-40.0 + Double(index) * 30.0) * .pi / 180
                let status = conversation.active?.status
                let ring: Color = switch status {
                case .needsApproval: Color(red: 1, green: 0.78, blue: 0.3)
                case .running: .white
                default: .white.opacity(0.25)
                }
                let pulse = status == .running ? 0.75 + 0.25 * sin(floating.time * 3 + Double(index)) : 1
                Circle()
                    .fill(project.color.swiftUIColor.opacity(status == nil ? 0.45 : 0.95))
                    .overlay(Circle().strokeBorder(ring, lineWidth: 2))
                    .frame(width: 14, height: 14)
                    .opacity(pulse)
                    .shadow(color: project.color.swiftUIColor.opacity(0.7), radius: 4)
                    .position(x: home.center.x + (home.radius + 16) * cos(angle),
                              y: home.center.y + (home.radius + 16) * sin(angle))
            }
        }
    }

    private func label(_ project: Project) -> some View {
        let state = model.blobState(project.id)
        let isTalking = model.directLine?.projectId == project.id
        return VStack(spacing: 1) {
            HStack(spacing: 4) {
                if isTalking { DirectLineMark() }
                Text(project.name)
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            Text(state.displayName)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundStyle(captionColor(state))
        }
        .lineLimit(1)
        .padding(.horizontal, 11)
        .padding(.vertical, 4)
        .background(.black.opacity(0.42), in: Capsule())
        .overlay(Capsule().strokeBorder(isTalking ? project.color.swiftUIColor : .white.opacity(0.12),
                                        lineWidth: isTalking ? 2 : 1))
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .fixedSize()
    }

    private func captionColor(_ state: BlobState) -> Color {
        switch state {
        case .needsApproval: Color(red: 1, green: 0.78, blue: 0.3)
        case .error: Color(red: 1, green: 0.5, blue: 0.47)
        case .resultReady: .white
        case .working, .addressed, .acknowledging: .white.opacity(0.8)
        case .idle: .white.opacity(0.6)
        }
    }
}

/// By the name of the blob the user is talking to directly (D50).
struct DirectLineMark: View {
    var body: some View {
        Image(systemName: "waveform")
            .accessibilityLabel("Direct conversation")
    }
}

/// Spotlight-like floating command field with the last few conversation lines.
struct FloatingCommandBar: View {
    @Environment(AppModel.self) private var model
    @Environment(FloatingBlobsController.self) private var floating
    var onClose: () -> Void
    /// Reports the bar's natural height so the window can match it.
    var onHeight: (CGFloat) -> Void = { _ in }
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VoiceToggleButton(size: 20)
                    .frame(width: 26)
                TextField("Blue, make …", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .regular))
                    .focused($focused)
                    .onSubmit(submit)
                Button(action: onClose) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.4))
                    .help("Close (Esc)")
            }
            VoiceCaption()
            let lines = model.conversation.suffix(3)
            if !lines.isEmpty {
                Divider().overlay(.white.opacity(0.1))
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lines) { line in
                        lineView(line)
                    }
                }
                .font(.system(size: 13))
            }
        }
        .padding(16)
        .background(VisualEffectBackground(material: .hudWindow)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.14)))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .onAppear { focused = true }
        .onChange(of: floating.commandBarShowCount) {
            focused = false
            DispatchQueue.main.async { focused = true }
        }
    }

    @ViewBuilder
    private func lineView(_ line: ConversationLine) -> some View {
        switch line.speaker {
        case .user:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("You").fontWeight(.semibold).foregroundStyle(.white.opacity(0.45))
                Text(line.text).foregroundStyle(.white.opacity(0.95))
            }
        case .system:
            Text(line.text).italic().foregroundStyle(.white.opacity(0.6))
        case .project(let id):
            let project = model.project(id)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(project?.color.swiftUIColor ?? .gray).frame(width: 8, height: 8)
                Text(project?.name ?? String(localized: "Project")).fontWeight(.semibold)
                    .foregroundStyle(project?.color.swiftUIColor ?? .gray)
                Text(line.text).foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    private func submit() {
        let command = text
        text = ""
        model.submitCommand(command)
    }
}

/// Menu bar extra: floating mode toggle, command bar, main window, quit.
struct FloatingMenu: View {
    @Environment(FloatingBlobsController.self) private var floating
    @Environment(LiveVoiceSession.self) private var voice
    @Environment(VoiceControls.self) private var voiceControls
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var floating = floating
        let voiceKey = voiceControls.hotKeyTitle.map { " (\($0))" } ?? ""
        Button((voice.state.isActive ? String(localized: "Turn voice off") : String(localized: "Turn voice on")) + voiceKey) {
            voiceControls.toggle()
        }
        Text(VoiceStatusPill.describe(voice.state, reason: voice.unavailableReason))
        Divider()
        Toggle("Floating blobs", isOn: $floating.isEnabled)
        Picker("Blob style", selection: $floating.style) {
            ForEach(BlobStyle.allCases) { Text($0.displayName).tag($0) }
        }
        let shortcut = floating.hotKeyTitle.map { " (\($0))" } ?? ""
        Button((floating.isCommandBarVisible ? String(localized: "Hide the command bar") : String(localized: "Command bar")) + shortcut) {
            floating.toggleCommandBar()
        }
        .disabled(!floating.isEnabled)
        Button("New blob") { floating.createBlob() }
        Button("Main window") { floating.showMainWindow(fallback: { openWindow(id: "main") }) }
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }
}
