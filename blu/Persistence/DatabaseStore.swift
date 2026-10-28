import Foundation
import SQLiteData

/// `ProjectStore` and `TaskStore` over the SQLiteData database.
nonisolated final class DatabaseStore: ProjectStore, TaskStore, @unchecked Sendable {
    let database: any DatabaseWriter

    init(database: any DatabaseWriter) {
        self.database = database
    }

    static func inMemory() throws -> DatabaseStore { DatabaseStore(database: try AppDatabase.inMemory()) }

    // MARK: Projects

    func loadProjects() throws -> [Project] {
        try database.read { db in
            let records = try ProjectRecord.order { ($0.sortIndex, $0.createdAt) }.fetchAll(db)
            let locations = try ProjectLocationRecord.fetchAll(db)
            let paths = Dictionary(locations.map { ($0.id, $0.rootPath) }, uniquingKeysWith: { a, _ in a })
            return records.map { $0.project(rootPath: paths[$0.id] ?? nil) }
        }
    }

    func upsert(_ project: Project) throws {
        try database.write { db in
            try ProjectRecord.upsert { ProjectRecord.Draft(ProjectRecord(project)) }.execute(db)
            try ProjectLocationRecord.upsert {
                ProjectLocationRecord.Draft(ProjectLocationRecord(id: project.id, rootPath: project.rootURL?.path))
            }.execute(db)
        }
    }

    func deleteProject(id: UUID) throws {
        try database.write { db in
            try ArtifactRecord.where { $0.projectID.eq(id) }.delete().execute(db)
            try TaskRecord.where { $0.projectID.eq(id) }.delete().execute(db)
            try ProjectLocationRecord.where { $0.id.eq(id) }.delete().execute(db)
            try ProjectRecord.where { $0.id.eq(id) }.delete().execute(db)
        }
    }

    // MARK: Tasks

    func loadTasks() throws -> [AgentTask] {
        try database.read { db in
            try TaskRecord.order(by: \.createdAt).fetchAll(db).map(\.task)
        }
    }

    func upsert(_ task: AgentTask) throws {
        try database.write { db in
            try TaskRecord.upsert { TaskRecord.Draft(TaskRecord(task)) }.execute(db)
        }
    }

    // MARK: Artifacts

    func loadArtifacts(taskId: UUID) throws -> [Artifact] {
        try database.read { db in
            try ArtifactRecord.where { $0.taskID.eq(taskId) }.order(by: \.createdAt).fetchAll(db).map(\.artifact)
        }
    }

    func insert(_ artifact: Artifact) throws {
        try database.write { db in
            try ArtifactRecord.upsert { ArtifactRecord.Draft(ArtifactRecord(artifact)) }.execute(db)
        }
    }
}
