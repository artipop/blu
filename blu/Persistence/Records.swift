import Foundation
import SQLiteData

// Row types. Domain models stay storage-agnostic; these follow SQLiteData's CloudKit rules:
// UUID text primary keys, no UNIQUE on other columns, columns only ever added.

extension BlobColor: QueryBindable {}
extension AgentKind: QueryBindable {}
extension TaskStatus: QueryBindable {}
extension ArtifactType: QueryBindable {}

/// Who the project *is*: same on every Mac. Synced through CloudKit when available.
@Table("projects")
nonisolated struct ProjectRecord: Hashable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var color: BlobColor
    @Column(as: [String].JSONRepresentation.self)
    var aliases: [String]
    var agentKind: AgentKind
    @Column(as: ProjectSettings.JSONRepresentation.self)
    var settings: ProjectSettings
    var sortIndex: Int
    var createdAt: Date
    var updatedAt: Date
}

/// Where the project lives on *this* Mac. Never synced: a path means nothing on another machine.
@Table("project_locations")
nonisolated struct ProjectLocationRecord: Hashable, Identifiable, Sendable {
    /// Same as the project id.
    let id: UUID
    var rootPath: String?
}

/// All folders of a project on *this* Mac, in order; the first is the main one (D28). Never synced.
/// Replaces `project_locations`, which is kept only as the source of the v2 migration.
@Table("project_folders")
nonisolated struct ProjectFolderRecord: Hashable, Identifiable, Sendable {
    let id: UUID
    var projectID: UUID
    var path: String
    var sortIndex: Int
}

/// Tasks carry agent session ids that are only valid on this Mac. Never synced.
@Table("tasks")
nonisolated struct TaskRecord: Hashable, Identifiable, Sendable {
    let id: UUID
    var projectID: UUID
    /// Added in v3; older rows get it from the migration.
    var conversationID: UUID?
    var agentSessionID: String?
    var agentTurnID: String?
    var revision: Int
    var instruction: String
    @Column(as: [TranscriptEntry].JSONRepresentation.self)
    var transcript: [TranscriptEntry]
    var status: TaskStatus
    var createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var resultSummary: String?
    var error: String?
    @Column(as: TaskWorkspace?.JSONRepresentation.self)
    var workspace: TaskWorkspace?
}

/// A person's version of a prompt (D38): the same on every Mac, synced. The id is fixed per kind.
@Table("prompts")
nonisolated struct PromptRecord: Hashable, Identifiable, Sendable {
    let id: UUID
    var kind: String
    var text: String
    /// The built-in text the edit was made from (for the three-way merge after an update).
    var baseText: String
    var needsReview: Bool
    var updatedAt: Date
}

@Table("artifacts")
nonisolated struct ArtifactRecord: Hashable, Identifiable, Sendable {
    let id: UUID
    var taskID: UUID
    var projectID: UUID
    var type: ArtifactType
    var uri: String
    @Column(as: [String: String].JSONRepresentation.self)
    var metadata: [String: String]
    var createdAt: Date
}

// MARK: Mapping

nonisolated extension ProjectRecord {
    init(_ p: Project) {
        self.init(id: p.id, name: p.name, color: p.color, aliases: p.aliases, agentKind: p.agentKind,
                  settings: p.settings, sortIndex: p.sortIndex, createdAt: p.createdAt, updatedAt: p.updatedAt)
    }

    func project(folders: [String]) -> Project {
        Project(id: id, name: name, color: color, aliases: aliases,
                folders: folders.map { URL(fileURLWithPath: $0, isDirectory: true) },
                agentKind: agentKind, settings: settings, sortIndex: sortIndex,
                createdAt: createdAt, updatedAt: updatedAt)
    }
}

nonisolated extension TaskRecord {
    init(_ t: AgentTask) {
        self.init(id: t.id, projectID: t.projectId, conversationID: t.conversationId, agentSessionID: t.agentSessionId, agentTurnID: t.agentTurnId,
                  revision: t.revision, instruction: t.instruction, transcript: t.transcript, status: t.status,
                  createdAt: t.createdAt, startedAt: t.startedAt, finishedAt: t.finishedAt,
                  resultSummary: t.resultSummary, error: t.error, workspace: t.workspace)
    }

    var task: AgentTask {
        AgentTask(id: id, projectId: projectID, conversationId: conversationID, agentSessionId: agentSessionID, agentTurnId: agentTurnID,
                  revision: revision, instruction: instruction, transcript: transcript, status: status,
                  createdAt: createdAt, startedAt: startedAt, finishedAt: finishedAt,
                  resultSummary: resultSummary, error: error, workspace: workspace)
    }
}

nonisolated extension ArtifactRecord {
    init(_ a: Artifact) {
        self.init(id: a.id, taskID: a.taskId, projectID: a.projectId, type: a.type, uri: a.uri,
                  metadata: a.metadata, createdAt: a.createdAt)
    }

    var artifact: Artifact {
        Artifact(id: id, taskId: taskID, projectId: projectID, type: type, uri: uri,
                 metadata: metadata, createdAt: createdAt)
    }
}
