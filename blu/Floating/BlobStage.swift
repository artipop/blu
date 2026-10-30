import AppKit
import SwiftUI
import WebKit

/// What the blob can show when it scatters (D37): a page in the preview.
nonisolated struct PreviewTarget: Equatable, Sendable {
    var url: URL
    /// For a file URL: the folder WebKit may read, so styles and scripts next to the page load too.
    var readAccess: URL?

    /// The first of: a web preview artifact, the project's preview address, a local server address in the
    /// agent's latest answer, the newest HTML file the agent edited, `index.html` in the main folder.
    /// `artifacts` go newest first.
    static func find(project: Project, artifacts: [Artifact],
                     fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> PreviewTarget? {
        if let web = artifacts.first(where: { $0.type == .webPreview }), let url = URL(string: web.uri),
           url.scheme != nil {
            return PreviewTarget(url: url)
        }
        if let address = project.settings.previewURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !address.isEmpty, let url = webURL(address) {
            return PreviewTarget(url: url)
        }
        if let answer = artifacts.first(where: { $0.type == .text })?.metadata["body"],
           let url = localServerURL(in: answer) {
            return PreviewTarget(url: url)
        }
        for artifact in artifacts where artifact.type == .file || artifact.type == .diff {
            let path = artifact.metadata["path"] ?? URL(string: artifact.uri)?.path ?? ""
            let url = URL(fileURLWithPath: path)
            if ["html", "htm"].contains(url.pathExtension.lowercased()), fileExists(url) {
                return PreviewTarget(url: url, readAccess: accessFolder(for: url, project: project))
            }
        }
        if let root = project.rootURL {
            let index = root.appending(path: "index.html")
            if fileExists(index) { return PreviewTarget(url: index, readAccess: root) }
        }
        return nil
    }

    /// "localhost:5173" and "http://localhost:5173" both work.
    static func webURL(_ text: String) -> URL? {
        let candidate = text.contains("://") ? text : "http://" + text
        guard let url = URL(string: candidate), let scheme = url.scheme, ["http", "https", "file"].contains(scheme)
        else { return nil }
        return url
    }

    /// The first local dev server address in text: "Open http://localhost:3000/", "at 127.0.0.1:8080".
    static func localServerURL(in text: String) -> URL? {
        let pattern = #"(?:https?://)?(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):\d{2,5}(?:/[^\s<>"'`)\]]*)?"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        var found = String(text[range])
        while let last = found.last, ".,;:!?»".contains(last) { found.removeLast() }
        found = found.replacingOccurrences(of: "0.0.0.0", with: "localhost")
        return webURL(found)
    }

    /// The project folder that holds the file, else the file's own folder.
    private static func accessFolder(for file: URL, project: Project) -> URL {
        let path = file.standardizedFileURL.path
        for folder in project.folders where path.hasPrefix(folder.standardizedFileURL.path + "/") { return folder }
        return file.deletingLastPathComponent()
    }
}

/// The open "stage" of one blob: the window the blob scatters into, with the preview inside its frame.
@Observable
final class BlobStage {
    static let margin: CGFloat = 44
    static let toolbarHeight: CGFloat = 40

    let projectId: UUID
    let size: CGSize
    var target: PreviewTarget
    /// 0 = still the blob, 1 = fully open. Advanced by the controller every frame.
    var progress = 0.0
    var isOpening = true
    var showsAnswer = false
    var reloadCount = 0
    /// The blob when the scatter started, in stage coordinates (top-left origin).
    let blob: BlobFrame
    /// Stage coordinates = blob window coordinates + `offset`.
    @ObservationIgnored let offset: CGPoint
    @ObservationIgnored var flock: Flock?

    init(projectId: UUID, size: CGSize, target: PreviewTarget, blob: BlobFrame, offset: CGPoint) {
        self.projectId = projectId
        self.size = size
        self.target = target
        self.blob = blob
        self.offset = offset
    }

    /// The preview with its toolbar.
    var contentRect: CGRect { CGRect(origin: .zero, size: size).insetBy(dx: Self.margin, dy: Self.margin) }

    /// Smooth 0…1 for the body; the content fades in over the last part.
    var eased: Double {
        let t = min(max(progress, 0), 1)
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    var contentOpacity: Double { Flock.smoothstep(0.6, 1, progress) }
}

/// The stage's content: the blob's body spread around the preview (liquid sheet or a frame of birds),
/// a small toolbar and the web view.
struct BlobStageView: View {
    @Environment(AppModel.self) private var model
    @Environment(FloatingBlobsController.self) private var floating
    let stage: BlobStage
    var onEdit: (Project) -> Void

    var body: some View {
        let size = stage.size
        let time = floating.time
        let content = stage.contentRect
        ZStack(alignment: .topLeading) {
            if floating.style == .liquid, let values = floating.values[stage.projectId] {
                Rectangle()
                    .fill(.black)
                    .colorEffect(ShaderLibrary.blobSheet(.float2(size), .float(Float(time)),
                                                         .floatArray(sheetValues(values))))
                    .allowsHitTesting(false)
            } else if let flock = stage.flock, let project = model.project(stage.projectId) {
                Canvas { context, _ in
                    _ = time
                    let (tint, amount) = floating.flockTint(model.blobState(project.id))
                    flock.draw(in: &context, color: project.color.rgb, tint: tint, tintAmount: amount,
                               glow: 1 - stage.eased)
                }
                .allowsHitTesting(false)
            }

            // A click on the frame around the preview folds it back into the blob.
            Color.white.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { model.collapse() }
                .frame(width: size.width, height: size.height)

            // The web view exists from the start (hidden), so the page is loaded by the time it shows.
            if let project = model.project(stage.projectId) {
                VStack(spacing: 6) {
                    toolbar(project)
                    PreviewWebView(target: stage.target, reloadCount: stage.reloadCount)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(alignment: .trailing) {
                            if stage.showsAnswer {
                                ResultPanel(projectId: project.id, onEdit: onEdit)
                                    .background(VisualEffectBackground()
                                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous)))
                                    .frame(width: min(460, content.width * 0.5))
                                    .padding(10)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                }
                .frame(width: content.width, height: content.height)
                .scaleEffect(0.94 + 0.06 * stage.contentOpacity)
                .opacity(stage.contentOpacity)
                .allowsHitTesting(stage.contentOpacity > 0.5)
                .offset(x: content.minX, y: content.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }

    private func toolbar(_ project: Project) -> some View {
        HStack(spacing: 10) {
            Circle().fill(project.color.swiftUIColor).frame(width: 10, height: 10)
            Text(project.name).font(.system(size: 13, weight: .semibold, design: .rounded))
            Text(stage.target.url.isFileURL ? stage.target.url.lastPathComponent
                 : stage.target.url.absoluteString)
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button { stage.reloadCount += 1 } label: { Image(systemName: "arrow.clockwise") }
                .help("Reload")
            Button { NSWorkspace.shared.open(stage.target.url) } label: { Image(systemName: "safari") }
                .help("Open in the browser")
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { stage.showsAnswer.toggle() }
            } label: { Image(systemName: stage.showsAnswer ? "text.bubble.fill" : "text.bubble") }
                .help("Agent's answer")
            Button { model.collapse() } label: { Image(systemName: "xmark") }
                .help("Collapse into the blob (Esc)")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 14)
        .frame(height: BlobStage.toolbarHeight)
        .background(.black.opacity(0.5), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
    }

    /// Liquid sheet parameters (see `blobSheet` in BlobField.metal, keep in sync) from the blob's own
    /// shader values, so color, wobble and glow carry over from the blob.
    private func sheetValues(_ blob: [Float]) -> [Float] {
        let e = stage.eased
        let r = Double(stage.blob.radius)
        let content = stage.contentRect
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * e }
        let edge = 16.0 // liquid visible around the content
        let x = mix(Double(stage.blob.center.x), Double(content.midX))
        let y = mix(Double(stage.blob.center.y), Double(content.midY))
        let halfW = mix(r, Double(content.width) / 2 + edge)
        let halfH = mix(r, Double(content.height) / 2 + edge)
        let corner = mix(r, 30)
        let rim = mix(r, 24)
        // Wobble as a share of the blob, plus a swell while it spreads.
        let wobble = Double(blob[6]) * r * (1 - 0.6 * e) + 9 * sin(.pi * e)
        return [Float(x), Float(y), Float(halfW), Float(halfH), Float(corner), Float(rim),
                blob[3], blob[4], blob[5], Float(wobble), blob[7], blob[8], blob[9]]
    }
}

/// WKWebView with the agent's result. A file page may read its folder (scripts, styles, images).
struct PreviewWebView: NSViewRepresentable {
    let target: PreviewTarget
    let reloadCount: Int

    final class Coordinator {
        var loaded: PreviewTarget?
        var reloadCount = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// One configuration for every preview: the web content process is shared and stays warm.
    static let configuration: WKWebViewConfiguration = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return configuration
    }()

    /// Starting WebKit takes a moment on the main thread: do it once ahead of time, not mid-scatter.
    private static var warm: WKWebView?
    static func prewarm() {
        guard warm == nil else { return }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 10, height: 10), configuration: configuration)
        view.loadHTMLString("<html></html>", baseURL: nil)
        warm = view
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: Self.configuration)
        view.allowsMagnification = true
        view.allowsBackForwardNavigationGestures = true
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.loaded != target {
            coordinator.loaded = target
            coordinator.reloadCount = reloadCount
            if target.url.isFileURL {
                view.loadFileURL(target.url, allowingReadAccessTo: target.readAccess ?? target.url.deletingLastPathComponent())
            } else {
                view.load(URLRequest(url: target.url))
            }
        } else if coordinator.reloadCount != reloadCount {
            coordinator.reloadCount = reloadCount
            view.reloadFromOrigin()
        }
    }
}
