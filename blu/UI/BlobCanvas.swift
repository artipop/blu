import SwiftUI

private struct BlobSlot: Identifiable {
    var project: Project
    var frame: BlobFrame
    var id: UUID { project.id }
}

/// The whole blob space: one TimelineView, one shader for every blob, invisible hit areas on top.
struct BlobCanvas: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    /// Insets of the area blobs live in (toolbar on top, conversation strip at the bottom).
    var insets: EdgeInsets
    var onEdit: (Project) -> Void
    var onDelete: (Project) -> Void
    let animator: BlobAnimator

    @State private var hovered: UUID?

    private var reduceMotion: Bool { model.reduceMotion || systemReduceMotion }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let area = CGRect(x: insets.leading, y: insets.top,
                              width: max(size.width - insets.leading - insets.trailing, 1),
                              height: max(size.height - insets.top - insets.bottom, 1))
            TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 / 20 : nil)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                let projects = model.projects.sorted { $0.sortIndex < $1.sortIndex }
                let inputs = projects.map {
                    BlobInput(id: $0.id, color: $0.color, state: model.blobState($0.id),
                              addressedAt: model.addressedAt[$0.id])
                }
                let values = animator.update(time: time, now: context.date, area: area, blobs: inputs,
                                             reduceMotion: reduceMotion, hovered: hovered)
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(.black)
                        .colorEffect(ShaderLibrary.blobField(
                            .float2(size),
                            .float(Float(time.truncatingRemainder(dividingBy: 10_000))),
                            .float(reduceMotion ? 0 : 1),
                            .float(0), // opaque background
                            .floatArray(values)))
                        .allowsHitTesting(false)

                    // Frames are part of the data so the overlays are re-evaluated every frame.
                    ForEach(projects.compactMap { p in animator.frames[p.id].map { BlobSlot(project: p, frame: $0) } }) { slot in
                        blobOverlay(slot.project, frame: slot.frame)
                    }
                }
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func blobOverlay(_ project: Project, frame: BlobFrame) -> some View {
        let state = model.blobState(project.id)
        let hasTask = model.orchestrator.latestTask(for: project.id) != nil
        Circle()
            .fill(Color.white.opacity(0.001))
            .frame(width: frame.radius * 2.1, height: frame.radius * 2.1)
            .contentShape(Circle())
            .onHover { inside in
                if inside { hovered = project.id } else if hovered == project.id { hovered = nil }
            }
            .onTapGesture { model.open(project.id) }
            .contextMenu { menu(for: project) }
            .help("\(project.name) — \(state.displayName)")
            .accessibilityElement()
            .accessibilityLabel("\(project.name), \(project.color.displayName.lowercased()), \(state.displayName)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.open(project.id) }
            .position(frame.center)

        VStack(spacing: 3) {
            HStack(spacing: 4) {
                if model.directLine?.projectId == project.id { DirectLineMark() }
                Text(project.name)
            }
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.92))
            HStack(spacing: 4) {
                Text(state.displayName)
                if project.agentKind == .mock, hasTask || state != .idle {
                    Text("· test mode").foregroundStyle(.white.opacity(0.38))
                }
            }
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(captionColor(state))
        }
        .fixedSize()
        .shadow(color: .black.opacity(0.6), radius: 4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .position(x: frame.center.x, y: frame.center.y + frame.radius * 1.22 + 22)
    }

    @ViewBuilder
    private func menu(for project: Project) -> some View {
        Button("Open") { model.open(project.id) }
        Button("Edit") { onEdit(project) }
        Button("Cancel the task") { model.orchestrator.cancel(projectId: project.id) }
            .disabled(model.orchestrator.activeTask(for: project.id) == nil
                      && !model.orchestrator.tasks(for: project.id).contains { $0.status == .queued })
        Divider()
        Button("Terminal (stage 5)") {}
            .disabled(true)
        Divider()
        Button("Delete…", role: .destructive) { onDelete(project) }
    }

    private func captionColor(_ state: BlobState) -> Color {
        switch state {
        case .needsApproval: Color(red: 1, green: 0.78, blue: 0.3)
        case .error: Color(red: 1, green: 0.45, blue: 0.42)
        case .resultReady: .white
        case .working, .addressed, .acknowledging: .white.opacity(0.75)
        case .idle: .white.opacity(0.45)
        }
    }
}
