import AppKit
import Carbon.HIToolbox
import Observation
import QuartzCore
import SwiftUI

/// "Floating blobs": every project is its own small transparent window floating above other apps.
///
/// One display link drives one `BlobAnimator` for all blob windows (shared clock). Every blob lives at the same
/// local home in its own window, so the animator's output is simply split per project. The same tick also
/// decides whether each window takes the mouse (only over the blob or its label), so clicks elsewhere go
/// through to the apps below.
@Observable
final class FloatingBlobsController: NSObject {
    /// Window, blob and label of a blob at its normal size.
    static let blobWindowSize = BlobGeometry(scale: 1).size
    static let blobHome = BlobGeometry(scale: 1).home
    static let enabledKey = "floatingBlobs"
    static let styleKey = "blobStyle"
    /// Birds in a flock at normal size (D37), growing with the blob's area up to `maxFlockSize` (the simulation
    /// runs on the main thread: ~6 ms a frame for 4000 birds in a debug build). Not all are in the cloud at once.
    static let flockSize = 1100
    static let maxFlockSize = 4000
    static func flockCount(scale: CGFloat) -> Int {
        min(Int((Double(flockSize) * Double(scale * scale)).rounded()), maxFlockSize)
    }
    static let scaleRange: ClosedRange<CGFloat> = 0.6...2.6

    /// Each blob's size, set by the user: scroll or pinch over the blob, or its menu (D37).
    private(set) var scales: [UUID: CGFloat] = [:]

    func geometry(_ id: UUID) -> BlobGeometry { BlobGeometry(scale: scale(id)) }

    private func scale(_ id: UUID) -> CGFloat { scales[id] ?? 1 }

    private func loadScale(_ id: UUID) {
        let saved = defaults.double(forKey: Self.scaleKey(id))
        if saved > 0 { scales[id] = min(max(CGFloat(saved), Self.scaleRange.lowerBound), Self.scaleRange.upperBound) }
    }

    private static func scaleKey(_ id: UUID) -> String { "floatingBlobScale.\(id.uuidString)" }

    /// Liquid body or a murmuration (D37).
    var style: BlobStyle {
        didSet { defaults.set(style.rawValue, forKey: Self.styleKey) }
    }

    /// The open stage: the blob scattered around a preview of its result (D37).
    private(set) var stage: BlobStage?

    var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { start() } else { stop() }
        }
    }

    /// Shader parameters for each blob this frame (BlobAnimator.stride floats each).
    private(set) var values: [UUID: [Float]] = [:]
    private(set) var time: Double = 0
    private(set) var isCommandBarVisible = false
    /// Bumped every time the command bar is shown so the field grabs focus again.
    private(set) var commandBarShowCount = 0
    /// The command bar shortcut that actually got registered ("⌥Space", or a fallback if it is taken).
    private(set) var hotKeyTitle: String?

    @ObservationIgnored let model: AppModel
    @ObservationIgnored let voiceControls: VoiceControls
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let animator = BlobAnimator()
    @ObservationIgnored private var panels: [UUID: FloatingPanel] = [:]
    @ObservationIgnored private var resultPanel: FloatingPanel?
    @ObservationIgnored private var resultProjectId: UUID?
    @ObservationIgnored private var commandBar: FloatingPanel?
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var lastTick = 0.0
    @ObservationIgnored private var dragging: UUID?
    @ObservationIgnored private var hovered: UUID?
    @ObservationIgnored private var hotKey: GlobalHotKey?
    @ObservationIgnored private var editorWindow: NSWindow?
    @ObservationIgnored private var flocks: [UUID: Flock] = [:]
    @ObservationIgnored private var stagePanel: FloatingPanel?
    @ObservationIgnored private var lastFrame: Double?
    /// "Scatter (demo)": the page to show instead of the project's own result.
    @ObservationIgnored private var demoTargets: [UUID: PreviewTarget] = [:]

    init(model: AppModel, voiceControls: VoiceControls, defaults: UserDefaults = .standard) {
        self.model = model
        self.voiceControls = voiceControls
        self.defaults = defaults
        // Floating mode is the default (D20). `-floatingBlobs NO` on the command line works too (argument domain).
        // The unit-test host never shows floating windows or grabs the hotkey.
        let underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.isEnabled = !underTests && (defaults.object(forKey: Self.enabledKey) as? Bool ?? true)
        self.style = defaults.string(forKey: Self.styleKey).flatMap(BlobStyle.init(rawValue:)) ?? .liquid
        super.init()
        if isEnabled {
            // Windows can't be created before NSApplication has finished launching.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled else { return }
                self.start()
            }
        }
    }

    /// Brings the main window forward; `fallback` opens a new one if it was closed.
    func showMainWindow(fallback: (() -> Void)? = nil) {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            fallback?()
        }
    }

    // MARK: Lifecycle

    /// Whether the main window should open at launch: only when blobs don't float.
    static func mainWindowAtLaunch(_ defaults: UserDefaults = .standard) -> Bool {
        !(defaults.object(forKey: enabledKey) as? Bool ?? true)
    }

    private func start() {
        guard displayLink == nil else { return }
        registerHotKey()
        model.floatingPositions = { [weak self] in self?.blobCenters() ?? [:] }
        model.onBlobCreated = { [weak self] id in self?.blobCreated(id) }
        syncPanels()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { PreviewWebView.prewarm() }
        // `-stageDemo YES` on the command line: every blob scatters in turn around the demo page (D37).
        if defaults.bool(forKey: "stageDemo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self else { return }
                self.runStageDemo(self.sortedProjects.map(\.id))
            }
        }
        let link = (NSScreen.main ?? NSScreen.screens.first)?.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
        model.floatingPositions = nil
        model.onBlobCreated = nil
        closeQuickSetup()
        closeResultPanel()
        finishStage()
        for panel in panels.values { panel.orderOut(nil) }
        panels = [:]
        flocks = [:]
        lastFrame = nil
        hideCommandBar()
        hotKey = nil
        hotKeyTitle = nil
        values = [:]
    }

    /// ⌥Space, or ⌃⌥Space if another app already owns it (Raycast, ChatGPT and others like ⌥Space).
    private func registerHotKey() {
        guard hotKey == nil else { return }
        let candidates: [(Int, String)] = [(optionKey, "⌥Space"), (controlKey | optionKey, "⌃⌥Space")]
        for (modifiers, title) in candidates {
            if let key = GlobalHotKey(modifiers: modifiers, onPress: { [weak self] in self?.toggleCommandBar() }) {
                hotKey = key
                hotKeyTitle = title
                return
            }
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = Date()
        let t = now.timeIntervalSinceReferenceDate
        let reduceMotion = model.reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion, t - lastTick < 1.0 / 20 { return }
        lastTick = t
        let dt = min(max(t - (lastFrame ?? t), 0), 0.1)
        lastFrame = t

        syncPanels()
        let projects = sortedProjects
        let inputs = projects.map {
            BlobInput(id: $0.id, color: $0.color, state: model.blobState($0.id), addressedAt: model.addressedAt[$0.id])
        }
        var homes: [UUID: BlobFrame] = [:]
        for project in projects { homes[project.id] = geometry(project.id).home }
        let flat = animator.update(time: t, now: now, area: CGRect(origin: .zero, size: Self.blobWindowSize),
                                   blobs: inputs, reduceMotion: reduceMotion, hovered: hovered,
                                   fixedHomes: homes)
        var next: [UUID: [Float]] = [:]
        let stride = BlobAnimator.stride
        for (index, project) in projects.prefix(BlobAnimator.maxBlobs).enumerated()
        where flat.count >= (index + 1) * stride {
            next[project.id] = Array(flat[index * stride ..< (index + 1) * stride])
        }
        values = next
        time = t.truncatingRemainder(dividingBy: 10_000)

        tickStage(dt: dt, reduceMotion: reduceMotion)
        if style == .flock || stage != nil { stepFlocks(projects, dt: dt, now: now, reduceMotion: reduceMotion) }
        updateMouse()
        syncResultPanel()
    }

    // MARK: Flocks (D37)

    func flock(_ id: UUID) -> Flock? { flocks[id] }

    private func makeFlock(_ id: UUID) -> Flock {
        if let flock = flocks[id] { return flock }
        let home = geometry(id).home
        let flock = Flock(count: Self.flockCount(scale: scale(id)), center: home.center, radius: Double(home.radius) * 0.8,
                          seed: BlobAnimator.seed(for: id))
        flocks[id] = flock
        return flock
    }

    private func stepFlocks(_ projects: [Project], dt: Double, now: Date, reduceMotion: Bool) {
        let alive = Set(projects.map(\.id))
        flocks = flocks.filter { alive.contains($0.key) }
        for project in projects.prefix(BlobAnimator.maxBlobs) {
            let flock = makeFlock(project.id)
            if stage?.projectId != project.id {
                // Follows the blob's size (the stage moves the flock into its own coordinates).
                let home = geometry(project.id).home
                flock.center = SIMD2(Double(home.center.x), Double(home.center.y))
                flock.radius = Double(home.radius) * 0.8
                flock.count = Self.flockCount(scale: scale(project.id))
            }
            let state = model.blobState(project.id)
            let energy: Double = switch state {
            case .working: 1
            case .addressed: 0.75
            case .acknowledging: 0.6
            case .needsApproval: 0.45
            case .resultReady, .error: 0.35
            case .idle: 0.22
            }
            var burst = 0.0
            if let addressed = model.addressedAt[project.id] {
                let age = now.timeIntervalSince(addressed)
                if age >= 0, age < 0.8 { burst = min(age / 0.07, 1) * pow(1 - age / 0.8, 2) }
            }
            flock.step(dt: dt, energy: energy, burst: burst, jitter: state == .error ? 0.25 : 0,
                       reduceMotion: reduceMotion)
        }
    }

    /// Birds of another color for states that need attention: amber — approval, red — error, white — result.
    func flockTint(_ state: BlobState) -> ((red: Double, green: Double, blue: Double)?, Double) {
        let pulse = 0.5 + 0.5 * sin(time * 3)
        return switch state {
        case .needsApproval: ((1, 0.78, 0.3), 0.2 + 0.25 * pulse)
        case .error: ((1, 0.35, 0.3), 0.45)
        case .resultReady: ((1, 1, 1), 0.1 + 0.15 * pulse)
        default: (nil, 0)
        }
    }

    private var sortedProjects: [Project] { model.projects.sorted { $0.sortIndex < $1.sortIndex } }

    // MARK: Blob windows

    private func syncPanels() {
        let projects = Array(sortedProjects.prefix(BlobAnimator.maxBlobs))
        let alive = Set(projects.map(\.id))
        for (id, panel) in panels where !alive.contains(id) {
            panel.orderOut(nil)
            panels[id] = nil
        }
        for (index, project) in projects.enumerated() where panels[project.id] == nil {
            loadScale(project.id)
            let panel = makeBlobPanel(project.id)
            panel.setFrameOrigin(savedOrigin(project.id) ?? defaultOrigin(index: index, count: projects.count))
            panel.orderFrontRegardless()
            panels[project.id] = panel
        }
    }

    private func makeBlobPanel(_ id: UUID) -> FloatingPanel {
        let size = geometry(id).size
        let panel = FloatingPanel(size: size)
        panel.ignoresMouseEvents = true
        let content = FloatingBlobView(projectId: id)
            .environment(model)
            .environment(self)
        let host = BlobHostView(content: content, size: size)
        host.onClick = { [weak self] in self?.toggleResult(id) }
        host.onDrag = { [weak self] active in self?.dragging = active ? id : nil }
        host.onMoved = { [weak self] origin in
            self?.defaults.set([origin.x, origin.y], forKey: Self.originKey(id))
            self?.positionResultPanel()
        }
        host.contextMenu = { [weak self] in self?.menu(for: id) }
        host.onResize = { [weak self] factor in
            guard let self else { return }
            self.setScale(self.scale(id) * factor, for: id)
        }
        host.onDropFolders = { [weak self] urls in
            guard let self else { return }
            for url in urls { self.model.addFolder(url, to: id) }
        }
        panel.contentView = host
        return panel
    }

    /// Takes the mouse only over the blob circle or its label; everything else passes through.
    private func updateMouse() {
        let mouse = NSEvent.mouseLocation
        var newHovered: UUID?
        for (id, panel) in panels where panel.isVisible {
            let frame = panel.frame
            let local = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
            let blob = animator.frames[id] ?? geometry(id).home
            let inside = hypot(local.x - blob.center.x, local.y - blob.center.y) < blob.radius * 1.08
                || geometry(id).labelRect.contains(local)
            if inside { newHovered = id }
            let ignore = !(inside || dragging == id)
            if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        }
        hovered = newHovered
    }

    /// Blob centers as fractions of their screen, from the left and from the top (AppKit is y up).
    private func blobCenters() -> [UUID: CGPoint] {
        var result: [UUID: CGPoint] = [:]
        for (id, panel) in panels where panel.isVisible || stage?.projectId == id {
            let home = animator.frames[id] ?? geometry(id).home
            let screen = (panel.screen ?? NSScreen.main)?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let x = panel.frame.minX + home.center.x, y = panel.frame.maxY - home.center.y
            result[id] = CGPoint(x: (x - screen.minX) / screen.width, y: (screen.maxY - y) / screen.height)
        }
        return result
    }

    private static func originKey(_ id: UUID) -> String { "floatingBlobOrigin2.\(id.uuidString)" }

    private func savedOrigin(_ id: UUID) -> CGPoint? {
        var point: CGPoint
        if let xy = defaults.array(forKey: Self.originKey(id)) as? [Double], xy.count == 2 {
            point = CGPoint(x: xy[0], y: xy[1])
        } else if let xy = defaults.array(forKey: "floatingBlobOrigin.\(id.uuidString)") as? [Double], xy.count == 2 {
            // Saved for the smaller 220×260 window with the blob at (110, 108): keep the blob where it was.
            point = CGPoint(x: xy[0] + 110 - Self.blobHome.center.x,
                            y: xy[1] + (260 - 108) - (Self.blobWindowSize.height - Self.blobHome.center.y))
        } else {
            return nil
        }
        // Ignore positions on a screen that is no longer attached.
        let rect = CGRect(origin: point, size: geometry(id).size)
        return NSScreen.screens.contains { $0.frame.intersects(rect) } ? point : nil
    }

    /// A loose arc along the right edge of the main screen, bulging towards the middle.
    private func defaultOrigin(index: Int, count: Int) -> CGPoint {
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Self.blobWindowSize
        let gaps = CGFloat(max(count - 1, 1))
        let step = min((screen.height - size.height) / gaps, size.height * 0.82)
        let firstMidY = screen.midY + step * CGFloat(count - 1) / 2
        let t = count <= 1 ? 0.5 : Double(index) / Double(count - 1)
        // Zig-zag between two columns so a label never sits under the next blob.
        let bulge = CGFloat(sin(t * .pi)) * 60 + (index.isMultiple(of: 2) ? 0 : 130)
        return CGPoint(x: screen.maxX - size.width - 10 - bulge,
                       y: firstMidY - step * CGFloat(index) - size.height / 2)
    }

    private func menu(for id: UUID) -> NSMenu {
        let menu = NSMenu()
        let orchestrator = model.orchestrator
        let cancellable = orchestrator.activeTask(for: id) != nil
            || orchestrator.tasks(for: id).contains { $0.status == .queued }
        menu.addItem(ClosureMenuItem("Open") { [weak self] in self?.model.open(id) })
        menu.addItem(ClosureMenuItem("Edit…") { [weak self] in
            guard let self, let project = self.model.project(id) else { return }
            self.showEditor(.edit(project))
        })
        menu.addItem(ClosureMenuItem("Cancel the task", enabled: cancellable) { [weak self] in
            self?.model.orchestrator.cancel(projectId: id)
        })
        menu.addItem(ClosureMenuItem("Delete…") { [weak self] in self?.confirmDelete(id) })
        menu.addItem(ClosureMenuItem("Scatter (demo)") { [weak self] in self?.showDemoStage(id) })
        menu.addItem(.separator())
        let current = scale(id)
        menu.addItem(ClosureMenuItem("Bigger", enabled: current < Self.scaleRange.upperBound) { [weak self] in
            self?.setScale(current * 1.25, for: id)
        })
        menu.addItem(ClosureMenuItem("Smaller", enabled: current > Self.scaleRange.lowerBound) { [weak self] in
            self?.setScale(current / 1.25, for: id)
        })
        menu.addItem(ClosureMenuItem("Normal size", enabled: abs(current - 1) > 0.01) { [weak self] in
            self?.setScale(1, for: id)
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("New blob") { [weak self] in self?.createBlob() })
        menu.addItem(ClosureMenuItem("Command bar") { [weak self] in self?.toggleCommandBar() })
        menu.addItem(ClosureMenuItem("Main window") { [weak self] in self?.showMainWindow() })
        menu.addItem(ClosureMenuItem("Hide floating blobs") { [weak self] in self?.isEnabled = false })
        menu.autoenablesItems = false
        return menu
    }

    private func confirmDelete(_ id: UUID) {
        guard let project = model.project(id) else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete “\(project.name)”?")
        alert.informativeText = String(localized: "The blob and its task history will be gone. Files in the project's folders are not touched.")
        alert.addButton(withTitle: String(localized: "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if quickSetupProjectId == id { closeQuickSetup() }
        model.delete(id)
    }

    // MARK: Size (D37)

    /// Resizes the blob's window around the blob, so it grows and shrinks in place.
    func setScale(_ value: CGFloat, for id: UUID) {
        let newScale = min(max(value, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
        let old = geometry(id)
        guard abs(newScale - old.scale) > 0.001 else { return }
        scales[id] = newScale
        defaults.set(Double(newScale), forKey: Self.scaleKey(id))
        let new = geometry(id)
        guard let panel = panels[id] else { return }
        let center = CGPoint(x: panel.frame.minX + old.home.center.x, y: panel.frame.maxY - old.home.center.y)
        let frame = NSRect(x: center.x - new.home.center.x, y: center.y + new.home.center.y - new.size.height,
                           width: new.size.width, height: new.size.height)
        panel.setFrame(frame, display: true)
        // Blob and birds stay where they are on screen; only their size eases to the new one.
        let delta = CGPoint(x: new.home.center.x - old.home.center.x, y: new.home.center.y - old.home.center.y)
        animator.translate(id, by: delta)
        if stage?.projectId != id { flocks[id]?.translate(by: delta) }
        defaults.set([frame.minX, frame.minY], forKey: Self.originKey(id))
    }

    // MARK: New blob (D31)

    @ObservationIgnored private var pendingOrigin: CGPoint?
    @ObservationIgnored private var quickSetup: FloatingPanel?
    @ObservationIgnored private var quickSetupProjectId: UUID?

    /// "New blob" from a menu: the blob appears under the mouse, next to blobs already there.
    func createBlob() {
        pendingOrigin = freeOrigin(near: NSEvent.mouseLocation)
        model.createBlob()
    }

    /// Any new blob (menu, text, voice): put it on screen and open its quick setup.
    private func blobCreated(_ id: UUID) {
        let origin = pendingOrigin ?? freeOrigin(near: NSEvent.mouseLocation)
        pendingOrigin = nil
        defaults.set([origin.x, origin.y], forKey: Self.originKey(id))
        syncPanels()
        showQuickSetup(id)
    }

    /// A blob-window origin around `point` that stays on screen and doesn't cover another blob.
    private func freeOrigin(near point: CGPoint) -> CGPoint {
        let size = Self.blobWindowSize
        let screen = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, screen.minX), screen.maxX - size.width),
                    y: min(max(p.y, screen.minY), screen.maxY - size.height))
        }
        let start = clamp(CGPoint(x: point.x - Self.blobHome.center.x, y: point.y - (size.height - Self.blobHome.center.y)))
        let taken = panels.values.map(\.frame)
        func free(_ p: CGPoint) -> Bool {
            let rect = CGRect(origin: p, size: size).insetBy(dx: 40, dy: 50)
            return !taken.contains { $0.insetBy(dx: 40, dy: 50).intersects(rect) }
        }
        // Spiral outwards in blob-sized steps.
        let steps: [(CGFloat, CGFloat)] = [(0, 0), (-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1),
                                           (-2, 0), (2, 0), (0, -2), (0, 2), (-2, -1), (2, -1), (-2, 1), (2, 1)]
        for (dx, dy) in steps {
            let p = clamp(CGPoint(x: start.x + dx * size.width * 0.8, y: start.y + dy * size.height * 0.8))
            if free(p) { return p }
        }
        return start
    }

    private func showQuickSetup(_ id: UUID) {
        closeQuickSetup()
        let panel = FloatingPanel(size: CGSize(width: 320, height: 200), allowsKey: true)
        panel.onCancel = { [weak self] in self?.closeQuickSetup() }
        let content = BlobQuickSetup(projectId: id,
                                     onMore: { [weak self] project in
                                         self?.closeQuickSetup()
                                         self?.showEditor(.edit(project))
                                     },
                                     onClose: { [weak self] in self?.closeQuickSetup() })
            .environment(model)
        let hosting = NSHostingView(rootView: content)
        let fitting = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: fitting)
        panel.setContentSize(fitting)
        panel.contentView = hosting
        quickSetup = panel
        quickSetupProjectId = id
        // Next to the blob: on its right if there is room, otherwise on its left.
        if let blob = panels[id] {
            let screen = (blob.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            var x = blob.frame.maxX - 20
            if x + fitting.width > screen.maxX { x = blob.frame.minX - fitting.width + 20 }
            let y = min(max(blob.frame.midY - fitting.height / 2, screen.minY), screen.maxY - fitting.height)
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            panel.center()
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            if let field = Self.firstTextField(in: panel.contentView) { panel.makeFirstResponder(field) }
        }
    }

    private func closeQuickSetup() {
        quickSetup?.orderOut(nil)
        quickSetup = nil
        quickSetupProjectId = nil
    }

    // MARK: Result panel

    private static let resultSize = CGSize(width: 560, height: 640)

    private func toggleResult(_ id: UUID) {
        if model.expandedProjectId == id { model.collapse() } else { model.open(id) }
    }

    /// Follows `model.expandedProjectId`, so "Lantern, show the result" opens it too.
    private func syncResultPanel() {
        let wanted = model.expandedProjectId.flatMap { model.project($0) != nil ? $0 : nil }
        guard wanted != resultProjectId else { return }
        closeResultPanel()
        guard let id = wanted else { return }
        resultProjectId = id
        if let target = previewTarget(for: id), openStage(id, target: target) { return }

        let panel = FloatingPanel(size: Self.resultSize, allowsKey: true)
        panel.onCancel = { [weak self] in self?.model.collapse() }
        let content = ResultPanel(projectId: id, onEdit: { [weak self] in self?.showEditor(.edit($0)) })
            .background(VisualEffectBackground().clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous)))
            .padding(12) // room for the colored shadow
            .environment(model)
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: Self.resultSize)
        panel.contentView = hosting
        resultPanel = panel
        positionResultPanel()
        panel.makeKeyAndOrderFront(nil)
    }

    private func closeResultPanel() {
        resultPanel?.orderOut(nil)
        resultPanel = nil
        resultProjectId = nil
        if let stage, stage.isOpening {
            // Fold back into the blob; `tickStage` removes the stage at the end.
            stage.isOpening = false
            stagePanel?.ignoresMouseEvents = true
        }
    }

    // MARK: Stage (D37)

    private func previewTarget(for id: UUID) -> PreviewTarget? {
        if let demo = demoTargets.removeValue(forKey: id) { return demo }
        guard let project = model.project(id) else { return nil }
        let orchestrator = model.orchestrator
        let artifacts = orchestrator.tasks(for: id).reversed().flatMap { (orchestrator.artifacts[$0.id] ?? []).reversed() }
        return PreviewTarget.find(project: project, artifacts: artifacts)
    }

    /// Scatters the blob around a page that builds itself, without a task.
    func showDemoStage(_ id: UUID) {
        guard let project = model.project(id),
              let page = DemoPreview.write(instruction: String(localized: "\(project.name): a new home page"), id: "stage-\(id.uuidString)")
        else { return }
        if model.expandedProjectId != nil { model.collapse() }
        syncResultPanel()
        finishStage()
        demoTargets[id] = PreviewTarget(url: page)
        model.open(id)
    }

    private func runStageDemo(_ ids: [UUID]) {
        guard isEnabled, let id = ids.first else { return }
        showDemoStage(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
            guard let self, self.model.expandedProjectId == id else { return }
            self.model.collapse()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.runStageDemo(Array(ids.dropFirst())) }
        }
    }

    /// The blob scatters into a big window around the preview. False if the blob is not on screen.
    private func openStage(_ id: UUID, target: PreviewTarget) -> Bool {
        if let stage, let panel = stagePanel, stage.projectId == id {
            stage.target = target
            stage.isOpening = true
            panel.ignoresMouseEvents = false
            panel.makeKeyAndOrderFront(nil)
            return true
        }
        finishStage()
        guard let blobPanel = panels[id], blobPanel.isVisible else { return false }
        let screen = (blobPanel.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: (min(1240, screen.width * 0.74)).rounded(), height: (min(860, screen.height * 0.82)).rounded())
        let home = animator.frames[id] ?? Self.blobHome
        let blobCenter = CGPoint(x: blobPanel.frame.minX + home.center.x, y: blobPanel.frame.maxY - home.center.y)
        let origin = CGPoint(x: min(max(blobCenter.x - size.width / 2, screen.minX), screen.maxX - size.width),
                             y: min(max(blobCenter.y - size.height / 2, screen.minY), screen.maxY - size.height))
        let frame = NSRect(origin: origin, size: size)
        // Stage coordinates (top-left) = blob window coordinates + offset.
        let offset = CGPoint(x: blobPanel.frame.minX - frame.minX, y: frame.maxY - blobPanel.frame.maxY)

        let stage = BlobStage(projectId: id, size: size, target: target,
                              blob: BlobFrame(center: CGPoint(x: home.center.x + offset.x, y: home.center.y + offset.y),
                                              radius: home.radius),
                              offset: offset)
        let flock = makeFlock(id)
        flock.translate(by: offset)
        flock.frame = stage.contentRect.insetBy(dx: -4, dy: -4)
        stage.flock = flock

        let panel = FloatingPanel(size: size, allowsKey: true)
        panel.onCancel = { [weak self] in self?.model.collapse() }
        let content = BlobStageView(stage: stage, onEdit: { [weak self] in self?.showEditor(.edit($0)) })
            .environment(model)
            .environment(self)
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.setFrame(frame, display: false)
        self.stage = stage
        stagePanel = panel
        panel.makeKeyAndOrderFront(nil)
        blobPanel.orderOut(nil)
        return true
    }

    private func tickStage(dt: Double, reduceMotion: Bool) {
        guard let stage else { return }
        let duration = reduceMotion ? 0.3 : stage.isOpening ? 1.2 : 0.85
        stage.progress = min(max(stage.progress + (stage.isOpening ? dt : -dt) / duration, 0), 1)
        stage.flock?.spread = stage.eased
        if !stage.isOpening, stage.progress <= 0 { finishStage() }
    }

    /// Removes the stage at once and puts the blob (and its birds) back into its own window.
    private func finishStage() {
        guard let stage else { return }
        if let flock = stage.flock {
            flock.translate(by: CGPoint(x: -stage.offset.x, y: -stage.offset.y))
            flock.spread = 0
        }
        stagePanel?.orderOut(nil)
        stagePanel = nil
        self.stage = nil
        panels[stage.projectId]?.orderFrontRegardless()
    }

    /// Next to the blob: on its left if there is room, otherwise on its right.
    private func positionResultPanel() {
        guard let panel = resultPanel, let id = resultProjectId, let blob = panels[id] else {
            resultPanel?.center()
            return
        }
        let size = Self.resultSize
        let screen = (blob.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let blobFrame = blob.frame
        var x = blobFrame.minX - size.width + 30
        if x < screen.minX { x = blobFrame.maxX - 30 }
        let y = min(max(blobFrame.midY - size.height / 2, screen.minY), screen.maxY - size.height)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: Project editor

    /// The project editor as a small ordinary window: it needs the keyboard and the folder picker.
    func showEditor(_ target: EditorTarget) {
        editorWindow?.close()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered,
                              defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.title = if case .edit(let project) = target { project.name } else { String(localized: "New project") }
        let content = ProjectEditor(target: target, onDone: { [weak window] in window?.close() })
            .environment(model)
        let hosting = NSHostingController(rootView: content)
        window.contentViewController = hosting
        // The grouped Form scrolls, so on its own the window shrinks to the title and the buttons:
        // size it by the content, leaving room for linked folders that are added later.
        let fitting = hosting.view.fittingSize
        window.setContentSize(NSSize(width: fitting.width, height: max(fitting.height + 80, 520)))
        window.contentMinSize = NSSize(width: fitting.width, height: 360)
        window.center()
        editorWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Command bar

    private static let commandBarSize = CGSize(width: 620, height: 72)
    @ObservationIgnored private var commandBarTop: CGFloat = 0

    func toggleCommandBar() {
        if let bar = commandBar, bar.isVisible {
            hideCommandBar()
            return
        }
        let bar = commandBar ?? makeCommandBar()
        commandBar = bar
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        commandBarTop = screen.maxY - screen.height * 0.18
        bar.setFrame(NSRect(x: screen.midX - Self.commandBarSize.width / 2,
                            y: commandBarTop - bar.frame.height,
                            width: Self.commandBarSize.width, height: bar.frame.height), display: true)
        bar.makeKeyAndOrderFront(nil)
        isCommandBarVisible = true
        commandBarShowCount += 1
        // @FocusState alone doesn't reach into a non-activating panel: focus the backing NSTextField directly.
        DispatchQueue.main.async {
            if let field = Self.firstTextField(in: bar.contentView) { bar.makeFirstResponder(field) }
        }
    }

    private static func firstTextField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews { if let found = firstTextField(in: sub) { return found } }
        return nil
    }

    func hideCommandBar() {
        commandBar?.orderOut(nil)
        isCommandBarVisible = false
    }

    private func makeCommandBar() -> FloatingPanel {
        let panel = FloatingPanel(size: Self.commandBarSize, allowsKey: true)
        panel.onCancel = { [weak self] in self?.hideCommandBar() }
        let content = FloatingCommandBar(onClose: { [weak self] in self?.hideCommandBar() },
                                         onHeight: { [weak self] in self?.resizeCommandBar(height: $0) })
            .environment(model)
            .environment(self)
            .environment(voiceControls)
            .environment(voiceControls.voice)
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: Self.commandBarSize)
        panel.contentView = hosting
        return panel
    }

    /// The window is exactly as tall as the bar, so nothing invisible around it catches clicks.
    private func resizeCommandBar(height: CGFloat) {
        guard let bar = commandBar, height > 0, abs(bar.frame.height - height) > 0.5 else { return }
        let top = bar.isVisible ? bar.frame.maxY : commandBarTop
        bar.setFrame(NSRect(x: bar.frame.minX, y: top - height, width: bar.frame.width, height: height), display: true)
    }
}
