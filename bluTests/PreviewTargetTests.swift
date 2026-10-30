import Foundation
import Testing
@testable import blu

/// What a blob shows when it scatters (D37).
@Suite("PreviewTarget")
struct PreviewTargetTests {
    private let root = URL(fileURLWithPath: "/tmp/shop", isDirectory: true)
    private let task = UUID(), projectId = UUID()

    private func project(previewURL: String? = nil) -> Project {
        Project(name: "Shop", color: .blue, rootURL: root, settings: ProjectSettings(previewURL: previewURL))
    }

    private func answer(_ body: String) -> Artifact {
        Artifact(taskId: task, projectId: projectId, type: .text, uri: "acp://1/answer", metadata: ["body": body])
    }

    private func file(_ path: String, diff: Bool = true) -> Artifact {
        Artifact(taskId: task, projectId: projectId, type: diff ? .diff : .file,
                 uri: URL(fileURLWithPath: path).absoluteString, metadata: ["path": path])
    }

    @Test func webPreviewArtifactWins() {
        let web = Artifact(taskId: task, projectId: projectId, type: .webPreview, uri: "http://localhost:4000/")
        let target = PreviewTarget.find(project: project(previewURL: "localhost:5173"),
                                        artifacts: [answer("http://localhost:3000"), web], fileExists: { _ in true })
        #expect(target?.url.absoluteString == "http://localhost:4000/")
    }

    @Test func projectAddressWithoutScheme() {
        let target = PreviewTarget.find(project: project(previewURL: " localhost:5173 "), artifacts: [],
                                        fileExists: { _ in false })
        #expect(target?.url.absoluteString == "http://localhost:5173")
    }

    @Test func localServerFromAnswer() {
        #expect(PreviewTarget.localServerURL(in: "Done, open http://localhost:3000/shop.")?.absoluteString
                == "http://localhost:3000/shop")
        #expect(PreviewTarget.localServerURL(in: "The server is on 0.0.0.0:8080, the port is free")?.absoluteString
                == "http://localhost:8080")
        #expect(PreviewTarget.localServerURL(in: "(see “http://127.0.0.1:5000”)")?.absoluteString
                == "http://127.0.0.1:5000")
        #expect(PreviewTarget.localServerURL(in: "Port 3000 is busy, localhost does not answer") == nil)
    }

    @Test func editedHTMLFileWithProjectFolderAccess() {
        let target = PreviewTarget.find(project: project(),
                                        artifacts: [answer("Fixed the styles"), file("/tmp/shop/app.css"),
                                                    file("/tmp/shop/pages/about.html", diff: false)],
                                        fileExists: { _ in true })
        #expect(target?.url.path == "/tmp/shop/pages/about.html")
        #expect(target?.readAccess?.path == "/tmp/shop")
    }

    @Test func indexInMainFolderLast() {
        let target = PreviewTarget.find(project: project(), artifacts: [answer("Didn't change anything")],
                                        fileExists: { $0.lastPathComponent == "index.html" })
        #expect(target?.url.path == "/tmp/shop/index.html")
        #expect(PreviewTarget.find(project: project(), artifacts: [], fileExists: { _ in false }) == nil)
    }
}
