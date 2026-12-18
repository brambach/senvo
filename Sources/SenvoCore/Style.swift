import Foundation

/// A single account's preferences. No excerpts, vocabulary, names or example
/// embeddings are ever encoded or passed to the drafting provider.
struct WritingStyle: Codable, Equatable, Sendable {
    enum Tone: String, CaseIterable, Codable, Sendable {
        case natural = "Natural"
        case direct = "Direct"
        case warm = "Warm"
        case formal = "Formal"

        fileprivate var instruction: String {
            switch self {
            case .natural: return "Use everyday language and match the conversation's familiarity."
            case .direct: return "Lead with the answer. Cut small talk and extra qualifiers."
            case .warm: return "Sound friendly and specific without forced enthusiasm."
            case .formal: return "Use complete sentences and a professional register."
            }
        }
    }

    var tone: Tone = .natural
    private var habits = Habits()
    var sampleCount: Int { habits.count }

    init() {}

    private struct Habits: Codable, Equatable, Sendable {
        var count = 0
        var words = 0
        var greetings = 0
        var casualGreetings = 0
        var closings = 0
        var cheers = 0
        var thanks = 0
        var contractions = 0
        var exclamations = 0
        var lowercase = 0
        var dashes = 0

        func common(_ hits: Int) -> Bool { count > 0 && hits > count / 2 }
    }

    // A closed list of common forms, never a name or arbitrary word from the source.
    private var openingWord: String {
        if tone == .formal { return "Hello" }
        return habits.common(habits.casualGreetings) ? "Hey" : "Hi"
    }

    private var closingWord: String {
        if tone == .formal { return "Regards" }
        if habits.common(habits.cheers) { return "Cheers" }
        if habits.common(habits.thanks) { return "Thanks" }
        return "Best"
    }

    var summary: String {
        guard sampleCount > 0 else { return "No examples analyzed for this account." }
        let h = habits
        let length = h.words / h.count
        let opening = h.common(h.greetings) ? "Often opens with a greeting" : "Usually skips the greeting"
        let close = h.common(h.closings) ? "often signs off" : "usually skips a sign-off"
        let countLabel = sampleCount == 1 ? "1 example" : "\(sampleCount) examples"
        let lengthLabel = length == 1 ? "1 word" : "\(length) words"
        return "\(countLabel) · about \(lengthLabel) per reply. \(opening) and \(close)."
    }

    /// Only fixed, auditable phrases may enter the prompt. Style is advisory.
    var guidance: String {
        var lines = [
            "Write like a person replying to one specific email. Use the sender’s own point, plain words and varied sentence lengths. Skip generic pleasantries, canned offers to help and recaps.",
            tone.instruction
        ]
        let h = habits
        if h.count > 0 {
            let length = h.words / h.count
            if length <= 30 { lines.append("Favor one or two short sentences.") }
            else if length >= 75 { lines.append("Group detail into short paragraphs when needed.") }
            lines.append(h.common(h.greetings) ? "A short greeting like “\(openingWord)” is typical." : "Usually open with the answer.")
            lines.append(h.common(h.closings) ? "A brief sign-off is typical, such as “\(closingWord)”. Never invent a signature." : "Usually omit a sign-off.")
            if h.common(h.contractions), tone != .formal { lines.append("Prefer conversational contractions.") }
            if h.dashes == 0 { lines.append("Skip em dashes.") }
            if h.common(h.exclamations), tone != .formal { lines.append("An occasional exclamation mark feels natural.") }
            if h.exclamations == 0 { lines.append("Avoid exclamation marks.") }
            if h.common(h.lowercase), tone != .formal { lines.append("A lowercase opening is typical for casual replies.") }
        }
        lines.append("Explicit drafting instructions take priority over these style preferences. Never add unprovided facts, names or commitments.")
        return lines.joined(separator: " ")
    }

    /// A fixed example so changing the controls never invokes a model.
    var preview: String {
        let h = habits
        let greet = h.common(h.greetings)
        let lower = h.common(h.lowercase) && tone != .formal
        let contraction = h.common(h.contractions)
        let opening: String
        switch tone {
        case .direct: opening = "Thursday works. Please send the agenda."
        case .warm:
            let opener = h.common(h.thanks) ? "Sounds good" : "Thanks"
            let thanks = opener + (h.common(h.exclamations) ? "!" : ".")
            opening = "\(thanks) Thursday works for me. Could you send the agenda?"
        case .natural:
            opening = contraction ? "Thursday’s good for me. Can you send the agenda?" : "Thursday works for me. Can you send the agenda?"
        case .formal: opening = "Thursday works for me. Could you please share the agenda in advance?"
        }
        let salutation = openingWord + ","
        var result = (greet ? salutation + "\n\n" : "") + opening
        if lower { result = result.prefix(1).lowercased() + result.dropFirst() }
        if h.common(h.closings) { result += "\n\n" + closingWord + "," }
        return result
    }

    /// Replace instead of accumulating so re-analyzing the same Sent window
    /// doesn't repeatedly count the same messages. Empty input changes nothing.
    mutating func learn(from samples: [String]) {
        var next = Habits()
        for sample in samples.prefix(100) {
            let lines = Self.replyLines(sample)
            guard let first = lines.first else { continue }
            let body = lines.joined(separator: " ")
            let words = body.split(whereSeparator: { $0.isWhitespace })
            guard let initial = words.first, body.contains(where: { $0.isLetter }) else { continue }
            next.count += 1
            next.words += words.count
            let greeting = initial.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if ["hey", "hi", "hello", "dear", "hiya", "morning"].contains(greeting) { next.greetings += 1 }
            if greeting == "hey" { next.casualGreetings += 1 }
            if let closing = lines.dropFirst().suffix(2).last(where: Self.isClosing) {
                next.closings += 1
                let form = closing.lowercased().trimmingCharacters(in: .punctuationCharacters)
                if form == "cheers" { next.cheers += 1 }
                if form == "thanks" || form == "thank you" { next.thanks += 1 }
            }
            if body.contains("—") { next.dashes += 1 }
            if first.first?.isLowercase == true { next.lowercase += 1 }
            if body.contains("!") { next.exclamations += 1 }
            if words.contains(where: Self.isContraction) { next.contractions += 1 }
        }
        if next.count > 0 { habits = next }
    }

    private static func isContraction(_ word: Substring) -> Bool {
        let normalized = word.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .punctuationCharacters)
        return ["n't", "'re", "'ll", "'ve", "'m", "'d"].contains { normalized.hasSuffix($0) }
    }

    private static func isClosing(_ line: String) -> Bool {
        let normalized = line.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return ["thanks", "thank you", "best", "cheers", "regards", "kind regards", "best regards", "sincerely"].contains(normalized)
    }

    /// Heuristics for the top reply of a plain-text message. Bound the amount
    /// of work even for long forwarded chains and ignore common quoted blocks.
    private static func replyLines(_ sample: String) -> [String] {
        var lines: [String] = []
        for part in sample.prefix(4096).split(whereSeparator: { $0.isNewline }) {
            let line = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let lower = line.lowercased()
            if lower == "--" || lower.hasPrefix(">") || lower.hasPrefix("sent from my ")
                || lower.hasPrefix("from:") || lower.hasPrefix("-----original message")
                || lower.hasPrefix("---------- forwarded message")
                || (lower.hasPrefix("on ") && lower.hasSuffix("wrote:")) { break }
            lines.append(line)
        }
        return lines
    }
}
