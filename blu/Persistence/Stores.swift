import Foundation

nonisolated protocol ProjectStore: Sendable {
    func loadProjects() throws -> [Project]
    func upsert(_ project: Project) throws
    func deleteProject(id: UUID) throws
}

nonisolated protocol TaskStore: Sendable {
    func loadTasks() throws -> [AgentTask]
    func upsert(_ task: AgentTask) throws
    func loadArtifacts(taskId: UUID) throws -> [Artifact]
    func insert(_ artifact: Artifact) throws
}
