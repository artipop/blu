import Foundation

nonisolated enum ArtifactType: String, Codable, Sendable, CaseIterable {
    case webPreview, image, diff, text, file
}

nonisolated struct Artifact: Identifiable, Codable, Sendable, Hashable {
    var id: UUID
    var taskId: UUID
    var projectId: UUID
    var type: ArtifactType
    /// Location of the artifact. For `.text` this may be a `data:` style inline payload kept in `metadata["body"]`.
    var uri: String
    var metadata: [String: String]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        taskId: UUID,
        projectId: UUID,
        type: ArtifactType,
        uri: String,
        metadata: [String: String] = [:],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.taskId = taskId
        self.projectId = projectId
        self.type = type
        self.uri = uri
        self.metadata = metadata
        self.createdAt = createdAt
    }
}
