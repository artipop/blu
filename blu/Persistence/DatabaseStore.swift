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
            let folders = try ProjectFolderRecord.order { ($0.projectID, $0.sortIndex) }.fetchAll(db)
            let paths = Dictionary(grouping: folders, by: \.projectID).mapValues { $0.map(\.path) }
            return records.map { $0.project(folders: paths[$0.id] ?? []) }
        }
    }

    func upsert(_ project: Project) throws {
        try database.write { db in
            try ProjectRecord.upsert { ProjectRecord.Draft(ProjectRecord(project)) }.execute(db)
            try ProjectFolderRecord.where { $0.projectID.eq(project.id) }.delete().execute(db)
            for (index, url) in project.folders.enumerated() {
                try ProjectFolderRecord.insert {
                    ProjectFolderRecord.Draft(ProjectFolderRecord(id: UUID(), projectID: project.id,
                                                                  path: url.path, sortIndex: index))
                }.execute(db)
            }
        }
    }

    func deleteProject(id: UUID) throws {
        try database.write { db in
            try ArtifactRecord.where { $0.projectID.eq(id) }.delete().execute(db)
            try TaskRecord.where { $0.projectID.eq(id) }.delete().execute(db)
            try ProjectFolderRecord.where { $0.projectID.eq(id) }.delete().execute(db)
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

nonisolated extension DatabaseStore: PromptStore {
    func loadPrompt(_ kind: PromptKind) throws -> StoredPrompt? {
        try database.read { db in
            try PromptRecord.where { $0.id.eq(kind.recordId) }.fetchOne(db)
        }.map { StoredPrompt(kind: kind, text: $0.text, baseText: $0.baseText, needsReview: $0.needsReview,
                             updatedAt: $0.updatedAt) }
    }

    func savePrompt(_ prompt: StoredPrompt) throws {
        let record = PromptRecord(id: prompt.kind.recordId, kind: prompt.kind.rawValue, text: prompt.text,
                                  baseText: prompt.baseText, needsReview: prompt.needsReview, updatedAt: prompt.updatedAt)
        try database.write { db in
            try PromptRecord.upsert { PromptRecord.Draft(record) }.execute(db)
        }
    }

    func deletePrompt(_ kind: PromptKind) throws {
        try database.write { db in
            try PromptRecord.where { $0.id.eq(kind.recordId) }.delete().execute(db)
        }
    }
}
