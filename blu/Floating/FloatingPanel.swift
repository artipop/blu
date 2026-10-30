import AppKit
import SwiftUI

/// Borderless, transparent, non-activating panel that floats above other apps on every Space.
final class FloatingPanel: NSPanel {
    /// Blob windows never take keyboard focus; the result panel and the command bar do.
    var allowsKey = false
    var onCancel: (() -> Void)?

    init(size: CGSize, allowsKey: Bool = false) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.allowsKey = allowsKey
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = !allowsKey
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Hosts the (purely visual) SwiftUI blob and owns all mouse handling: click, drag-to-move, context menu.
/// Clicks outside the blob never reach it: the controller flips `ignoresMouseEvents` from the cursor position.
final class BlobHostView: NSView {
    var onClick: () -> Void = {}
    var onDrag: (_ active: Bool) -> Void = { _ in }
    var onMoved: (NSPoint) -> Void = { _ in }
    var contextMenu: () -> NSMenu? = { nil }
    /// Folders dragged from Finder and dropped on the blob.
    var onDropFolders: ([URL]) -> Void = { _ in }
    /// Scroll or pinch over the blob: multiply its size by the factor.
    var onResize: (CGFloat) -> Void = { _ in }

    init(content: some View, size: CGSize) {
        super.init(frame: NSRect(origin: .zero, size: size))
        registerForDraggedTypes([.fileURL])
        let hosting = NSHostingView(rootView: content)
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The SwiftUI content never receives events.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let startMouse = NSEvent.mouseLocation
        let startOrigin = window.frame.origin
        var dragged = false
        onDrag(true)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type != .leftMouseUp {
            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - startMouse.x, dy = mouse.y - startMouse.y
            if !dragged, hypot(dx, dy) < 3 { continue }
            dragged = true
            window.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
        }
        onDrag(false)
        if dragged { onMoved(window.frame.origin) } else { onClick() }
    }

    // MARK: Folder drop

    private func folders(in info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        folders(in: sender).isEmpty ? [] : .link
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        folders(in: sender).isEmpty ? [] : .link
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = folders(in: sender)
        guard !urls.isEmpty else { return false }
        onDropFolders(urls)
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.05
        if dy != 0 { onResize(exp(dy)) }
    }

    override func magnify(with event: NSEvent) {
        onResize(max(1 + event.magnification, 0.2))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = contextMenu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// NSMenuItem with a closure (the item keeps its target alive via `representedObject`).
func ClosureMenuItem(_ title: LocalizedStringResource, enabled: Bool = true, handler: @escaping () -> Void) -> NSMenuItem {
    let target = MenuAction(handler)
    let item = NSMenuItem(title: String(localized: title), action: #selector(MenuAction.fire), keyEquivalent: "")
    item.target = target
    item.representedObject = target
    item.isEnabled = enabled
    return item
}

final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func fire() { handler() }
}

/// Real behind-window blur of whatever is under the floating panel.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}
