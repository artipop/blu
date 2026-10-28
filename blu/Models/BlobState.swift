import Foundation

nonisolated enum BlobState: String, Codable, Sendable, CaseIterable {
    case idle, addressed, acknowledging, working, needsApproval, resultReady, error

    var displayName: String {
        switch self {
        case .idle: "ожидает"
        case .addressed: "слушает"
        case .acknowledging: "принял"
        case .working: "работает"
        case .needsApproval: "нужно разрешение"
        case .resultReady: "результат готов"
        case .error: "ошибка"
        }
    }
}

nonisolated enum BlobEvent: Sendable, Equatable {
    case addressed
    case acknowledged
    case settle
    case taskStarted
    case approvalRequested
    case approvalResolved
    case taskCompleted
    case taskFailed
    case taskCancelled
    case resultOpened
}

/// Pure reducer for blob states. A blob shows only confirmed state coming from task events.
nonisolated enum BlobStateMachine {
    static func reduce(_ state: BlobState, _ event: BlobEvent) -> BlobState {
        switch event {
        case .addressed:
            // Busy blobs keep showing their work, and an unseen result or error is not erased by a call.
            // The visual "addressed" spike is drawn separately.
            switch state {
            case .working, .needsApproval, .resultReady, .error: state
            default: .addressed
            }
        case .acknowledged:
            state == .addressed ? .acknowledging : state
        case .settle:
            (state == .addressed || state == .acknowledging) ? .idle : state
        case .taskStarted:
            .working
        case .approvalRequested:
            .needsApproval
        case .approvalResolved:
            state == .needsApproval ? .working : state
        case .taskCompleted:
            .resultReady
        case .taskFailed:
            .error
        case .taskCancelled:
            .idle
        case .resultOpened:
            (state == .resultReady || state == .error) ? .idle : state
        }
    }
}
