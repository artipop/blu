import Foundation

/// The prompt lifecycle of one ACP v2 session, without I/O (D49).
///
/// In v2 the answer to `session/prompt` only says that the message was inserted; the work ends with a transition to
/// `idle`, which may arrive before that answer, and which may end other work: the agent's own follow-up, or a turn
/// cancelled earlier. A prompt is over at the first active → `idle` transition after its insertion. What proves the
/// insertion is the answer itself or the `user_message` with the id from the answer.
nonisolated struct ACPv2Session: Sendable {
    private struct Prompt {
        var number: Int
        var accepted = false
        /// `session/cancel` was sent for it.
        var cancelled = false
        /// Sent while cancelled work was still winding down: the next `idle` belongs to that work.
        var waitsOutCancel = false
        /// Inserted user messages since the prompt was sent, and the ends of work that came before the answer, each
        /// with how many of those messages preceded it.
        var userMessages: [String] = []
        var ends: [(after: Int, end: ACPv2.TurnEnd)] = []
    }

    /// Foreground work is in progress (or in a state that isn't known to be idle).
    private(set) var isActive = false
    private var isCancelling = false
    private var prompt: Prompt?
    private var lastNumber = 0
    /// The prompt during which each message and tool call was first seen.
    private var entities: [String: Int] = [:]

    /// A prompt goes out. Returns its number; a later prompt makes the earlier ones stale.
    mutating func promptSent() -> Int {
        lastNumber += 1
        prompt = Prompt(number: lastNumber, waitsOutCancel: isCancelling && isActive)
        return lastNumber
    }

    /// The agent answered the prompt with the id of the inserted message. Returns the end of its work if that has
    /// come already.
    mutating func accepted(_ number: Int, messageId: String) -> ACPv2.TurnEnd? {
        guard var current = prompt, current.number == number else { return ACPv2.TurnEnd(stopReason: "cancelled") }
        current.accepted = true
        prompt = current
        if let index = current.userMessages.firstIndex(of: messageId),
           let end = current.ends.first(where: { $0.after > index })?.end {
            prompt = nil
            return end
        }
        return endIfCancelledBeforeWork()
    }

    /// The agent refused the prompt: nothing was inserted.
    mutating func rejected(_ number: Int) {
        if prompt?.number == number { prompt = nil }
    }

    /// `session/cancel` goes out. Returns the end of the prompt when there is no work whose `idle` would report it.
    mutating func cancelSent() -> ACPv2.TurnEnd? {
        isCancelling = isActive
        prompt?.cancelled = true
        return endIfCancelledBeforeWork()
    }

    private mutating func endIfCancelledBeforeWork() -> ACPv2.TurnEnd? {
        guard let current = prompt, current.accepted, current.cancelled, !isActive else { return nil }
        prompt = nil
        return ACPv2.TurnEnd(stopReason: "cancelled")
    }

    /// Takes a state snapshot or a user message into account. Returns the end of the current prompt when this is it.
    mutating func receive(_ update: ACPv2.SessionUpdate) -> ACPv2.TurnEnd? {
        switch update {
        case .userMessage(let id):
            if prompt?.userMessages.contains(id) == false { prompt?.userMessages.append(id) }
            return nil
        case .state(.busy):
            isActive = true
            return nil
        case .state(.idle(let end)):
            // A repeated `idle` (the list of background work changed, a resumed session) ends nothing.
            guard isActive else { return nil }
            isActive = false
            isCancelling = false
            guard let current = prompt else { return nil }
            if current.waitsOutCancel {
                prompt?.waitsOutCancel = false
                return endIfCancelledBeforeWork()
            }
            guard current.accepted else {
                prompt?.ends.append((current.userMessages.count, end))
                return nil
            }
            prompt = nil
            return end
        default:
            return nil
        }
    }

    /// Whether an update belongs to the current prompt's answer. Messages and tool calls are patched by id at any
    /// time, so a late update of an earlier turn's entity must not leak into this one.
    mutating func isCurrent(_ update: ACPv2.SessionUpdate) -> Bool {
        let key: String
        switch update {
        case .agentMessage(let id, _), .agentMessageChunk(let id, _): key = "message:" + id
        case .toolCall(let patch): key = "tool:" + patch.toolCallId
        case .toolCallContent(let id, _): key = "tool:" + id
        default: return prompt != nil
        }
        let number = prompt?.number ?? 0
        if let first = entities[key] { return first == number }
        entities[key] = number
        return prompt != nil
    }
}
