import SwiftUI

/// Main space: living blobs, conversation strip and command field, expanded result panel.
struct SpaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(FloatingBlobsController.self) private var floating
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var animator = BlobAnimator()
    @State private var editing: EditorTarget?
    @State private var pendingDelete: Project?
    @State private var showSettings = false
    @State private var contentSize: CGSize = .zero
    /// The same size, readable from the position provider closure.
    @State private var canvasSize = SizeBox()
    @State private var topInset: CGFloat = 0

    private let stripHeight: CGFloat = 230

    var body: some View {
        ZStack {
            BlobCanvas(insets: EdgeInsets(top: 60, leading: 40, bottom: stripHeight + 30, trailing: 40),
                       onEdit: { editing = .edit($0) },
                       onDelete: { pendingDelete = $0 },
                       animator: animator)

            VStack(spacing: 0) {
                if let error = model.storageError {
                    StorageBanner(text: error)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if model.projects.isEmpty {
                    emptyState
                }
                Spacer(minLength: 0)
                ConversationStrip()
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
            }

            // In floating mode the result opens in its own floating panel next to the blob.
            if !floating.isEnabled, let id = model.expandedProjectId, model.project(id) != nil {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { model.collapse() }
                    .transition(.opacity)
                ResultPanel(projectId: id, onEdit: { editing = .edit($0) })
                    .padding(.horizontal, 48)
                    .padding(.vertical, 28)
                    .frame(maxWidth: 920)
                    .transition(.scale(scale: 0.08, anchor: anchor(for: id)).combined(with: .opacity))
                    .zIndex(1)
            }
        }
        .onAppear {
            let animator = animator, size = canvasSize
            model.canvasPositions = { [weak animator] in
                guard let animator, size.value.width > 0, size.value.height > 0 else { return [:] }
                return animator.frames.mapValues { CGPoint(x: $0.center.x / size.value.width, y: $0.center.y / size.value.height) }
            }
        }
        .onDisappear { model.canvasPositions = nil }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { topInset = $0.top }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0; canvasSize.value = $0 }
        .animation(panelAnimation, value: model.expandedProjectId)
        .animation(.easeInOut(duration: 0.25), value: model.storageError)
        .toolbar { toolbarContent }
        .sheet(item: $editing) { target in
            ProjectEditor(target: target)
        }
        .confirmationDialog("Delete the project “\(pendingDelete?.name ?? "")”?",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { project in
            Button("Delete", role: .destructive) { model.delete(project.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The project and its blob will be gone. Files in the project folder are not touched.")
        }
    }

    private var panelAnimation: Animation {
        (model.reduceMotion || systemReduceMotion) ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.82)
    }

    /// Anchor of the zoom transition: where the blob is right now, relative to the panel's frame.
    /// Blob frames are in full-window coordinates (the canvas ignores the safe area).
    private func anchor(for id: UUID) -> UnitPoint {
        guard let frame = animator.frames[id], contentSize.width > 0, contentSize.height > 0 else { return .center }
        let panelWidth = min(contentSize.width - 96, 920)
        let panelHeight = contentSize.height - 56
        guard panelWidth > 0, panelHeight > 0 else { return .center }
        let originX = (contentSize.width - panelWidth) / 2
        let originY = topInset + 28
        return UnitPoint(x: (frame.center.x - originX) / panelWidth, y: (frame.center.y - originY) / panelHeight)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("No projects yet")
                .font(.title3.weight(.semibold))
            Button("Add a project") { editing = .create }
                .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white.opacity(0.8))
        .padding(.top, 160)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            HStack(spacing: 4) {
                VoiceToggleButton(size: 15)
                VoiceStatusPill(state: model.voice.state, reason: model.voice.unavailableReason)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            SyncStatusLabel(status: model.syncStatus)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { editing = .create } label: { Label("Add a project", systemImage: "plus") }
                .help("Add a project")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { showSettings.toggle() } label: { Label("Settings", systemImage: "slider.horizontal.3") }
                .help("Settings")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) { SettingsPopover() }
        }
    }
}

/// Which project the editor sheet works on.
enum EditorTarget: Identifiable {
    case create
    case edit(Project)

    var id: String {
        switch self {
        case .create: "new"
        case .edit(let project): project.id.uuidString
        }
    }
}

private struct StorageBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 0.55, green: 0.16, blue: 0.14).opacity(0.85), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
    }
}

struct SettingsPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(FloatingBlobsController.self) private var floating
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage(ACPSettings.v2Key) private var usesACPv2 = false

    var body: some View {
        @Bindable var model = model
        @Bindable var floating = floating
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.headline)
            Toggle("Reduce motion", isOn: $model.reduceMotion)
            if systemReduceMotion {
                Text("Turned on in the system Accessibility settings")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Sounds", isOn: $model.soundsEnabled)
            Toggle("Floating blobs", isOn: $floating.isEnabled)
                .help("Every blob is its own transparent window above all apps. Command bar: \(floating.hotKeyTitle ?? "⌥Space")")
            Picker("Blob style", selection: $floating.style) {
                ForEach(BlobStyle.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Liquid is one body; murmuration is a flock of hundreds of birds. Either way the blob scatters around the result's preview")
            Toggle("ACP v2 (preview)", isOn: $usesACPv2)
            Text("Talk to the agents in the next version of their protocol when they support it. Takes effect when the agent has no running tasks.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
        .padding(16)
        .frame(width: 300)
    }
}

/// A size that closures can read after the view has changed.
final class SizeBox {
    var value: CGSize = .zero
}
