import Foundation

/// An agent's answer told aloud while it is still being written (D50): takes the raw text as it streams in and gives
/// out what is ready to be said, whole sentences only. Mechanical: it cuts by punctuation and length, the voice model
/// does the understanding.
nonisolated struct SpokenAnswer: Sendable, Equatable {
    /// The first piece goes out as soon as there is a sentence: the user is waiting for a sign of life.
    static let firstPiece = 25
    /// Later ones are longer, so that the voice has a thought to say rather than scraps.
    static let nextPiece = 140
    /// How much is told while the agent works; a longer answer is summed up by its ends when it is ready.
    static let budget = 900

    /// The raw text since the agent's last tool call, and what of it (without markup) has been given out.
    private var text = ""
    private var said = ""
    private var ended = false
    /// Characters told since the user's last words.
    private var total = 0
    private var isMuted = false

    /// Something has been told already.
    private(set) var hasSpoken = false

    /// The next piece to say, if one is ready. `ends`: the agent stopped talking for a while (it uses a tool).
    mutating func add(_ words: String, ends: Bool) -> String? {
        if ended, !words.isEmpty {
            text = ""
            said = ""
            ended = false
        }
        text += words
        if ends { ended = true }
        guard !isMuted, let end = ends ? text.endIndex : Self.lastBoundary(in: text) else { return nil }
        let ready = VoicePrompt.speakable(String(text[..<end]), limit: .max)
        guard ready.hasPrefix(said) else { return nil }
        let piece = ready.dropFirst(said.count).trimmingCharacters(in: .whitespaces)
        guard !piece.isEmpty, ends || piece.count >= (total > 0 ? Self.nextPiece : Self.firstPiece) else { return nil }
        guard total + piece.count <= Self.budget else {
            isMuted = true
            return nil
        }
        said = ready
        total += piece.count
        hasSpoken = true
        return piece
    }

    /// What of the final answer hasn't been said yet; empty when all of it has.
    func rest(of answer: String) -> String {
        let whole = VoicePrompt.speakable(answer, limit: .max)
        guard whole.hasPrefix(said) else { return whole }
        return whole.dropFirst(said.count).trimmingCharacters(in: .whitespaces)
    }

    /// The user said something more to the agent at work: what it says next is an answer again, wanted soon.
    mutating func userSpoke() {
        total = 0
        isMuted = false
    }

    /// The user asked for silence: nothing more until the answer is ready.
    mutating func mute() { isMuted = true }

    /// After the last line break or the last sentence end followed by a space. A period after a digit is not one:
    /// it may number a list item.
    private static func lastBoundary(in text: String) -> String.Index? {
        var result: String.Index?
        var previous: Character = " "
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            if character.isNewline {
                result = next
            } else if ".!?…".contains(character), next < text.endIndex, text[next].isWhitespace,
                      !(character == "." && previous.isNumber) {
                result = next
            }
            previous = character
            index = next
        }
        return result
    }
}
