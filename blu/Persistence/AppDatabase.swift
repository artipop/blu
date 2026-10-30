import Foundation
import SQLiteData

/// The one SQLite file: `~/Library/Application Support/blu/blobs.sqlite` (`blu.dev/` for the Debug build, D44).
/// Migrated forward only. Schema follows SQLiteData's CloudKit rules so sync is configuration, not a migration.
nonisolated enum AppDatabase {
    private static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// The app's data folder: the database and the task worktrees.
    static var directory: URL { applicationSupport.appendingPathComponent(AppIdentity.dataFolderName, isDirectory: true) }
    static var url: URL { directory.appendingPathComponent("blobs.sqlite") }

    static func open(at url: URL = url) throws -> any DatabaseWriter {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try DatabaseQueue(path: url.path)
        try migrate(database)
        return database
    }

    /// For tests and previews.
    static func inMemory() throws -> any DatabaseWriter {
        let database = try DatabaseQueue()
        try migrate(database)
        return database
    }

    static let v1 = "v1 projects, tasks, artifacts"

    /// `upTo` stops at an older migration (tests of the migrations themselves).
    static func migrate(_ database: any DatabaseWriter, upTo target: String? = nil) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration(v1) { db in
            try #sql("""
                CREATE TABLE "projects" (
                  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE,
                  "name" TEXT NOT NULL DEFAULT '',
                  "color" TEXT NOT NULL DEFAULT 'blue',
                  "aliases" TEXT NOT NULL DEFAULT '[]',
                  "agentKind" TEXT NOT NULL DEFAULT 'mock',
                  "settings" TEXT NOT NULL DEFAULT '{}',
                  "sortIndex" INTEGER NOT NULL DEFAULT 0,
                  "createdAt" TEXT NOT NULL,
                  "updatedAt" TEXT NOT NULL
                ) STRICT
                """).execute(db)
            try #sql("""
                CREATE TABLE "project_locations" (
                  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE,
                  "rootPath" TEXT
                ) STRICT
                """).execute(db)
            try #sql("""
                CREATE TABLE "tasks" (
                  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE,
                  "projectID" TEXT NOT NULL,
                  "agentSessionID" TEXT,
                  "agentTurnID" TEXT,
                  "revision" INTEGER NOT NULL DEFAULT 1,
                  "instruction" TEXT NOT NULL DEFAULT '',
                  "transcript" TEXT NOT NULL DEFAULT '[]',
                  "status" TEXT NOT NULL,
                  "createdAt" TEXT NOT NULL,
                  "startedAt" TEXT,
                  "finishedAt" TEXT,
                  "resultSummary" TEXT,
                  "error" TEXT
                ) STRICT
                """).execute(db)
            try #sql("""
                CREATE INDEX "tasks_by_project_time" ON "tasks"("projectID", "createdAt")
                """).execute(db)
            try #sql("""
                CREATE TABLE "artifacts" (
                  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE,
                  "taskID" TEXT NOT NULL,
                  "projectID" TEXT NOT NULL,
                  "type" TEXT NOT NULL,
                  "uri" TEXT NOT NULL,
                  "metadata" TEXT NOT NULL DEFAULT '{}',
                  "createdAt" TEXT NOT NULL
                ) STRICT
                """).execute(db)
            try #sql("""
                CREATE INDEX "artifacts_by_task" ON "artifacts"("taskID")
                """).execute(db)
        }
        migrator.registerMigration("v2 project folders, task workspaces") { db in
            try #sql("""
                CREATE TABLE "project_folders" (
                  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE,
                  "projectID" TEXT NOT NULL,
                  "path" TEXT NOT NULL,
                  "sortIndex" INTEGER NOT NULL DEFAULT 0
                ) STRICT
                """).execute(db)
            try #sql("""
                CREATE INDEX "project_folders_by_project" ON "project_folders"("projectID", "sortIndex")
                """).execute(db)
            // The single folder of v1 becomes the main folder; its row reuses the project id (unique per project).
            try #sql("""
                INSERT INTO "project_folders" ("id", "projectID", "path", "sortIndex")
                SELECT "id", "id", "rootPath", 0
                FROM "project_locations" WHERE "rootPath" IS NOT NULL AND "rootPath" != ''
                """).execute(db)
            try #sql("""
                ALTER TABLE "tasks" ADD COLUMN "workspace" TEXT
                """).execute(db)
        }
        migrator.registerMigration("v3 task conversations") { db in
            try #sql("""
                ALTER TABLE "tasks" ADD COLUMN "conversationID" TEXT
                """).execute(db)
            // Tasks that shared an agent session were one conversation; the rest stand alone.
            try #sql("""
                UPDATE "tasks" SET "conversationID" = (
                  SELECT min(t2."id") FROM "tasks" AS t2
                  WHERE t2."projectID" = "tasks"."projectID" AND t2."agentSessionID" = "tasks"."agentSessionID")
                WHERE "agentSessionID" IS NOT NULL
                """).execute(db)
            try #sql("""
                UPDATE "tasks" SET "conversationID" = "id" WHERE "conversationID" IS NULL
                """).execute(db)
        }
        migrator.registerMigration("v4 prompts") { db in
            try #sql("""
                CREATE TABLE "prompts" (
                  "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE,
                  "kind" TEXT NOT NULL DEFAULT '',
                  "text" TEXT NOT NULL DEFAULT '',
                  "baseText" TEXT NOT NULL DEFAULT '',
                  "needsReview" INTEGER NOT NULL DEFAULT 0,
                  "updatedAt" TEXT NOT NULL
                ) STRICT
                """).execute(db)
        }
        if let target { try migrator.migrate(database, upTo: target) } else { try migrator.migrate(database) }
    }
}

/// Starts CloudKit sync for the tables that describe *what* a project is, when the app is signed with an
/// iCloud container. Without the entitlement the app stays local and says so.
nonisolated enum CloudSync {
    nonisolated enum Status: Sendable, Equatable {
        case disabled(String)
        case running
        case failed(String)
    }

    static func makeEngine(for database: any DatabaseWriter) -> (SyncEngine?, Status) {
        guard let container = iCloudContainer() else {
            return (nil, .disabled(String(localized: "iCloud is not set up: no entitlement with a CloudKit container")))
        }
        do {
            let engine = try SyncEngine(
                for: database,
                tables: ProjectRecord.self, PromptRecord.self,
                containerIdentifier: container)
            return (engine, .running)
        } catch {
            return (nil, .failed(error.localizedDescription))
        }
    }

    /// First iCloud container from the signed entitlements, if any.
    static func iCloudContainer() -> String? {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.icloud-container-identifiers" as CFString, nil)
        else { return nil }
        return (value as? [String])?.first
    }
}
