import Foundation

/// Pure helpers of the relationship advisor (unit-tested, Foundation only): the transcript with
/// speakers kept apart by sender id, the request text, parsing the READ / REPLY / NEXT / ALERT /
/// NOTE answer, and the saved lines. Same rules and texts as Android `AiAdvisorText` and desktop
/// `ai_advisor_logic`.
public enum LuckgramAIAdvisorLogic {
    public static let contextMessages = 40
    public static let maxMessageChars = 1000
    public static let maxNoteChars = 1000
    public static let candidates = 3
    public static let maxMemoChars = 200
    public static let maxMemos = 200

    /// After "帮我回复" (0), before "写帖子" (10).
    public static let menuOrder = 5

    static let rules = "Rules:\n"
        + "- Only the messages are evidence. Calls, meetings and other apps are unknown. Separate what was written from what is a guess, and do not read minds. One slow or short reply is not a verdict.\n"
        + "- Be on my side and be honest: if I am the one who is pushing, cold or unfair, say so kindly.\n"
        + "- Each suggested reply must sound like my own messages here (length, punctuation, tone), be truthful, and do one thing. No guilt, jealousy games, fake urgency, invented facts, tests or pressure.\n"
        + "- If the other person clearly said no or asked not to be contacted, advise me to respect that and write no reply that pushes.\n"
        + "- If the messages show threats, violence, stalking, coercion, a threat of self-harm, or someone I know mainly online steering me to send money, invest, share codes or private pictures: start with an ALERT line that says it plainly and what to do first (stop paying, keep the records, contact the police or someone I trust), and write no reply that persuades or gives in.\n"
        + "- Write in the language of my own messages in the chat, or of my note when I wrote none there, even though these instructions are in English.\n"

    static let format = "Answer in exactly this form and nothing else, in plain text without Markdown, keeping the labels in English and each REPLY on one line:\n"
        + "READ: two to four sentences: how I may feel, what the messages show, what is still unknown, and your one recommendation.\n"
        + "REPLY: a message I could send now\n"
        + "REPLY: a second one with a different approach\n"
        + "REPLY: a third one\n"
        + "NEXT: one sentence: what to watch for after sending, and when to stop.\n"

    static let memoFormat = "NOTE: one line under 200 characters to keep for next time: who this person is to me, where things stand and what I want, only from what I or the messages said, no guess about their feelings. Rewrite the earlier note instead of adding to it.\n"

    public struct Line {
        public let senderId: Int64
        public let out: Bool
        public let name: String
        public let time: String
        public let text: String

        public init(senderId: Int64, out: Bool, name: String, time: String, text: String) {
            self.senderId = senderId
            self.out = out
            self.name = name
            self.time = time
            self.text = text
        }
    }

    public struct Chat: Equatable {
        public var transcript = ""
        public var others = 0
    }

    public struct Advice: Equatable {
        public var alert = ""
        public var read = ""
        public var replies: [String] = []
        public var next = ""
        public var memo = ""

        public init() {
        }

        public var isEmpty: Bool {
            return self == Advice()
        }
    }

    public struct Memo: Equatable {
        public var peerId: Int64
        public var text: String
        public var date: Int64

        public init(peerId: Int64, text: String, date: Int64) {
            self.peerId = peerId
            self.text = text
            self.date = date
        }
    }

    private static func trim(_ s: String) -> String {
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func flatten(_ text: String, _ limit: Int) -> String {
        var t = trim(text)
        if t.count > limit {
            t = String(t.prefix(limit)) + "…"
        }
        return t.replacingOccurrences(of: "\n", with: " ")
    }

    private static func formatLine(_ line: Line, _ label: String) -> String {
        let text = flatten(line.text, maxMessageChars)
        return line.time.isEmpty ? "\(label): \(text)" : "[\(line.time)] \(label): \(text)"
    }

    /// The newest lines that fit (at most `contextMessages`, at least one), oldest first.
    public static func transcript(_ lines: [Line], me: String, maxChars: Int) -> Chat {
        var first = lines.count
        var size = 0
        while first > 0 && lines.count - first < contextMessages {
            let line = lines[first - 1]
            let length = min(trim(line.text).count, maxMessageChars + 1) + line.name.count + line.time.count + 16
            if size + length > maxChars && first < lines.count {
                break
            }
            size += length
            first -= 1
        }
        var labels: [Int64: String] = [:]
        var used: [String] = [me]
        var rows: [String] = []
        for line in lines[first...] {
            if line.out {
                rows.append(formatLine(line, me))
                continue
            }
            var label = labels[line.senderId]
            if label == nil {
                let base = trim(line.name).isEmpty ? "Someone" : flatten(line.name, 64)
                var candidate = base
                var n = 2
                while used.contains(candidate) {
                    candidate = "\(base) (\(n))"
                    n += 1
                }
                used.append(candidate)
                labels[line.senderId] = candidate
                label = candidate
            }
            rows.append(formatLine(line, label ?? "Someone"))
        }
        return Chat(transcript: rows.joined(separator: "\n"), others: labels.count)
    }

    public static func request(_ lines: [Line], note: String, me: String, maxChars: Int, memoryOn: Bool = false, previousMemo: String = "") -> String {
        let format = self.format + (memoryOn ? memoFormat : "")
        let trimmed = flatten(note, maxNoteChars)
        let previous = memoryOn ? cleanMemo(previousMemo) : ""
        let budget = max(1000, maxChars - rules.count - format.count - trimmed.count - previous.count - 1000)
        let chat = transcript(lines, me: me, maxChars: budget)
        var s = "You are my relationship advisor for the chat below. \"\(me)\" is me; every other name is another person. "
        if chat.others > 1 {
            s += "This is a group chat with several people. "
        }
        s += "Help me understand where things stand and what to write next. The other person may be a friend, a colleague, a relative, a partner or a date: judge from the messages and my note, and say so when it is unclear.\n\n"
        s += rules + "\n" + format + "\nChat (oldest first):\n"
        s += chat.transcript.isEmpty ? "(none)" : chat.transcript
        if !previous.isEmpty {
            s += "\n\nYour note from last time (it may be out of date; the messages win): " + previous
        }
        if !trimmed.isEmpty {
            s += "\n\nMy note: " + trimmed
        } else {
            s += "\n\nI gave no note; tell me how you read this chat and what I could send."
        }
        return s
    }

    private enum Section {
        case none, alert, read, reply, next, memo
    }

    private static let tags: [(String, Section)] = [("ALERT", .alert), ("READ", .read), ("REPLY", .reply), ("NEXT", .next), ("NOTE", .memo)]

    private static func withoutMarkup(_ line: String) -> [Character] {
        let chars = Array(line)
        var from = 0
        while from < chars.count, chars[from].isWhitespace || chars[from] == "*" || chars[from] == "#" || chars[from] == "-" {
            from += 1
        }
        return Array(chars[from...])
    }

    private static func tagOf(_ line: String) -> (Section, String)? {
        let clean = withoutMarkup(line)
        for (name, section) in tags {
            let label = Array(name)
            if clean.count < label.count || String(clean[0 ..< label.count]).uppercased() != name {
                continue
            }
            var at = label.count
            while at < clean.count, clean[at] == "*" {
                at += 1
            }
            if at >= clean.count || (clean[at] != ":" && clean[at] != "：") {
                continue
            }
            at += 1
            while at < clean.count, clean[at] == "*" {
                at += 1
            }
            return (section, trim(String(clean[at...])))
        }
        return nil
    }

    private static func mayBecomeTag(_ line: String) -> Bool {
        let clean = trim(String(withoutMarkup(line))).uppercased()
        if clean.isEmpty {
            return true
        }
        return tags.contains(where: { $0.0.count >= clean.count && $0.0.hasPrefix(clean) })
    }

    private static func unquote(_ raw: String) -> String {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if let range = line.range(of: "^(\\d[.)、]|[-•*])\\s*", options: .regularExpression) {
            line = String(line[range.upperBound...])
        }
        if line.count >= 2, (line.hasPrefix("\"") && line.hasSuffix("\"")) || (line.hasPrefix("“") && line.hasSuffix("”")) {
            line = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    private static func append(_ to: inout String, _ piece: String) {
        if piece.isEmpty {
            return
        }
        to = to.isEmpty ? piece : to + "\n" + piece
    }

    /// The answer so far; text without a label is the reading, a label being typed is not shown.
    public static func parse(_ text: String) -> Advice {
        var result = Advice()
        if trim(text).isEmpty {
            return result
        }
        let lines = text.components(separatedBy: "\n")
        let complete = text.hasSuffix("\n")
        var section = Section.read
        for (i, line) in lines.enumerated() {
            let last = i + 1 == lines.count && !complete
            let raw = trim(line)
            var rest = raw
            if let (tag, value) = tagOf(raw) {
                section = tag
                rest = value
                if section == .reply {
                    if result.replies.count < candidates {
                        result.replies.append(unquote(rest))
                    } else {
                        section = .none
                    }
                    continue
                }
            } else if raw.isEmpty || (last && mayBecomeTag(raw)) {
                continue
            }
            switch section {
            case .alert:
                append(&result.alert, rest)
            case .read:
                append(&result.read, rest)
            case .next:
                append(&result.next, rest)
            case .memo:
                append(&result.memo, rest)
            case .reply:
                if !result.replies.isEmpty {
                    append(&result.replies[result.replies.count - 1], unquote(rest))
                }
            case .none:
                break
            }
        }
        result.replies.removeAll(where: { $0.isEmpty })
        result.memo = cleanMemo(result.memo)
        return result
    }

    public static func cleanMemo(_ text: String) -> String {
        return flatten(text, maxMemoChars)
    }

    public static func findMemo(_ memos: [Memo], peerId: Int64) -> String {
        return memos.first(where: { $0.peerId == peerId })?.text ?? ""
    }

    /// Replaces the chat's line (a blank one removes it) and keeps the newest `maxMemos`.
    public static func putMemo(_ memos: inout [Memo], _ memo: Memo) {
        let text = cleanMemo(memo.text)
        memos.removeAll(where: { $0.peerId == memo.peerId })
        if text.isEmpty || memo.peerId == 0 {
            return
        }
        memos.append(Memo(peerId: memo.peerId, text: text, date: memo.date))
        let sorted = memos.enumerated().sorted(by: { a, b in
            a.element.date != b.element.date ? a.element.date > b.element.date : a.offset < b.offset
        }).map { $0.element }
        memos = Array(sorted.prefix(maxMemos))
    }

    private struct StoredMemo: Codable {
        var peer: String
        var text: String
        var date: Double
    }

    private struct StoredFile: Codable {
        var version: Int
        var memos: [StoredMemo]
    }

    public static func serializeMemos(_ memos: [Memo]) -> Data {
        let file = StoredFile(version: 1, memos: memos.map { StoredMemo(peer: String($0.peerId), text: $0.text, date: Double($0.date)) })
        return (try? JSONEncoder().encode(file)) ?? Data()
    }

    public static func parseMemos(_ data: Data) -> [Memo] {
        guard let file = try? JSONDecoder().decode(StoredFile.self, from: data) else {
            return []
        }
        var result: [Memo] = []
        for stored in file.memos {
            putMemo(&result, Memo(peerId: Int64(stored.peer) ?? 0, text: stored.text, date: Int64(stored.date)))
        }
        return result
    }
}
