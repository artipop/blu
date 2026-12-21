import Foundation

/// What the app tells the voice model, as data (D38). How to voice each kind is in the voice prompt's rules, so no
/// instructions to the model live in code and the language is the user's, not the code's.
nonisolated struct VoiceEvent: Sendable, Equatable, Encodable {
    enum Kind: String, Sendable, Encodable {
        /// The app's answer to a delegated request.
        case appReply = "app_reply"
        case taskCompleted = "task_completed"
        case taskFailed = "task_failed"
        case approvalNeeded = "approval_needed"
        /// Events that came while the voice was off, told when it is on again.
        case missedWhileVoiceOff = "missed_while_voice_off"
        /// A delegation with no words in it.
        case emptyCommand = "empty_command"
        case userSilenced = "user_silenced"
        case projectsChanged = "projects_changed"
        /// The user now talks to `project` directly (D50).
        case directLineOpened = "direct_line_opened"
        case directLineClosed = "direct_line_closed"
        /// Words said on the direct line reached the project's agent, which is at work on them.
        case sentToProject = "sent_to_project"
        /// The next words of the project on the direct line, while it is still at work.
        case projectSays = "project_says"
        /// What a project is busy with right now: to know, not to say.
        case projectState = "project_state"
    }

    struct ProjectInfo: Sendable, Equatable, Encodable {
        var name: String
        var color: String
    }

    var event: Kind
    /// From the project the user is talking to directly: true or left out.
    var direct: Bool?
    var project: String?
    var color: String?
    /// The agent conversation, when the project has several.
    var conversation: String?
    var task: String?
    /// `TaskStatus` of the task, and the agent's latest step while it works.
    var status: String?
    var doing: String?
    var reply: String?
    /// The agent's answer (both ends of it when long): it may ask the user something, the voice judges.
    var summary: String?
    /// What the project says right now.
    var text: String?
    var error: String?
    /// What the agent asks permission for.
    var asks: String?
    var projects: [ProjectInfo]?
    var events: [VoiceEvent]?

    /// The color is named in `language`, the voice's (D39).
    init(_ event: Kind, project: Project? = nil, language: String = VoiceLanguage.current()) {
        self.event = event
        self.project = project?.name
        self.color = project?.color.name(inLanguage: language).lowercased()
    }

    /// One line of JSON, snake_case keys, empty fields left out.
    var json: String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return #"{"event":"\#(event.rawValue)"}"# }
        return String(decoding: data, as: UTF8.self)
    }
}

extension VoiceSession {
    func say(_ event: VoiceEvent, delegationId: String? = nil) { say(event.json, delegationId: delegationId) }
    func note(_ event: VoiceEvent, delegationId: String? = nil) { note(event.json, delegationId: delegationId) }
}
