import XCTest
import Foundation
import LuckgramUI

/// Same cases as desktop `ai_advisor_logic_tests`.
final class LuckgramAIAdvisorLogicTests: XCTestCase {
    typealias L = LuckgramAIAdvisorLogic
    typealias Skill = LuckgramAIAdvisorSkill

    private func `in`(_ id: Int64, _ name: String, _ text: String) -> L.Line {
        return L.Line(senderId: id, out: false, name: name, time: "", text: text)
    }

    private func out(_ text: String) -> L.Line {
        return L.Line(senderId: 1, out: true, name: "ignored", time: "", text: text)
    }

    private func learned(stage: String = "", events: [L.Event] = [], hypotheses: [L.Hypothesis] = []) -> L.Learned {
        var result = L.Learned()
        result.stage = stage
        result.events = events
        result.hypotheses = hypotheses
        return result
    }

    private func data(_ text: String) -> Data {
        return text.data(using: .utf8) ?? Data()
    }

    func testTranscriptLocksSpeakersBySenderId() {
        let chat = L.transcript([self.in(5, "Sam", "hi"), self.out("hello"), self.in(6, "Sam", "me too"), self.in(5, "Sam", "again"), self.in(7, "Me", "not you"), self.in(8, "", "no name")], me: "Me", maxChars: 60000)
        XCTAssertEqual(chat.transcript, "Sam: hi\nMe: hello\nSam (2): me too\nSam: again\nMe (2): not you\nSomeone: no name")
        XCTAssertEqual(chat.others, 4)
    }

    func testTranscriptTimeAndLongLines() {
        let withTime = L.transcript([L.Line(senderId: 5, out: false, name: "Bob", time: "12-09 01:12", text: "a\nb")], me: "Me", maxChars: 60000)
        XCTAssertEqual(withTime.transcript, "[12-09 01:12] Bob: a b")
        XCTAssertEqual(withTime.others, 1)

        let cut = L.transcript([self.out(String(repeating: "z", count: L.maxMessageChars + 50))], me: "Me", maxChars: 60000)
        XCTAssertEqual(cut.transcript.utf16.count, 4 + L.maxMessageChars + 1)
        XCTAssertTrue(cut.transcript.hasSuffix("…"))
        XCTAssertEqual(cut.others, 0)

        // Counted in UTF-16 units like desktop, never half of a pair.
        let emoji = L.transcript([self.out(String(repeating: "😀", count: L.maxMessageChars))], me: "Me", maxChars: 60000)
        XCTAssertEqual(emoji.transcript.utf16.count, 4 + L.maxMessageChars + 1)
        XCTAssertEqual(emoji.transcript.count, 4 + L.maxMessageChars / 2 + 1)
    }

    func testTranscriptKeepsTheNewestMessages() {
        let lines = (0 ..< L.contextMessages + 10).map { self.in(5, "Bob", "m\($0)") }
        let rows = L.transcript(lines, me: "Me", maxChars: 60000).transcript.components(separatedBy: "\n")
        XCTAssertEqual(rows.count, L.contextMessages)
        XCTAssertEqual(rows.first, "Bob: m10")
        XCTAssertEqual(rows.last, "Bob: m49")

        let few = L.transcript(lines, me: "Me", maxChars: 70).transcript.components(separatedBy: "\n")
        XCTAssertTrue(few.count < L.contextMessages)
        XCTAssertEqual(few.last, "Bob: m49")

        XCTAssertEqual(L.transcript(lines, me: "Me", maxChars: 1).transcript, "Bob: m49")
        XCTAssertTrue(L.transcript([], me: "Me", maxChars: 60000).transcript.isEmpty)
    }

    func testSkillIsBundledWhole() {
        let skill = Skill.instructions
        XCTAssertTrue(skill.hasPrefix("# 狗头军师"))
        XCTAssertTrue(skill.contains("## 每次分析"))
        XCTAssertTrue(skill.contains("## 按需加载"))
        XCTAssertTrue(skill.contains("## 安全边界"))
        // Each text ends with one line break, as on desktop.
        XCTAssertTrue(skill.hasSuffix("\n"))
        XCTAssertFalse(skill.hasSuffix("\n\n"))
        let paths = Skill.paths
        XCTAssertTrue(paths.count >= 40)
        for path in paths {
            XCTAssertTrue(path.hasPrefix("references/"))
            XCTAssertTrue(Skill.text(path).utf16.count > 200)
        }
        XCTAssertTrue(paths.contains("references/knowledge/07-沟通冲突与修复.md"))
        XCTAssertTrue(Skill.text("references/nothing.md").isEmpty)
        XCTAssertTrue(Skill.license.hasPrefix("MIT License"))
        XCTAssertTrue(Skill.license.contains("Copyright (c)"))
        XCTAssertTrue(Skill.license.contains("Permission is hereby granted"))
    }

    func testRouteRequestAndAnswer() {
        let lines = [self.in(5, "Alice", "周六有空吗"), self.out("有")]
        let request = L.routeRequest(lines, note: " 想约她 ", me: "我", maxChars: 60000)
        XCTAssertTrue(request.contains(Skill.instructions))
        XCTAssertTrue(request.contains("references/practical/实战话术编排器：从一句回复到后续分支.md"))
        XCTAssertTrue(request.contains("Alice: 周六有空吗\n我: 有"))
        XCTAssertTrue(request.contains("用户备注 =====\n想约她"))
        XCTAssertTrue(request.contains("{\"files\""))
        XCTAssertFalse(request.contains("%1"))
        XCTAssertFalse(request.contains("多人群聊"))
        // Only the list of files, not their texts.
        XCTAssertFalse(request.contains(Skill.text("references/knowledge/07-沟通冲突与修复.md")))

        let files = L.parseRoute("```json\n{\"files\": [\"references/knowledge/07-沟通冲突与修复.md\", "
            + "\"03-依恋理论与情绪调节.md\", \"references/knowledge/07-沟通冲突与修复.md\", "
            + "\"references/secret.md\", \"\", "
            + "\"references/practical/长期记忆与关系档案.md\", "
            + "\"references/knowledge/04-MBTI人格与匹配.md\", "
            + "\"references/knowledge/09-在线约会与数字关系.md\"]}\n```")
        XCTAssertEqual(files.joined(separator: "|"), "references/knowledge/07-沟通冲突与修复.md|"
            + "references/knowledge/03-依恋理论与情绪调节.md|"
            + "references/knowledge/04-MBTI人格与匹配.md")
        XCTAssertTrue(L.parseRoute("不知道").isEmpty)
        XCTAssertTrue(L.parseRoute("{\"files\": \"x\"}").isEmpty)
    }

    func testRequestCarriesTheSkillAndReferences() {
        let lines = [self.in(5, "Alice", "周六有空吗"), self.out("有")]
        let conflict = "references/knowledge/07-沟通冲突与修复.md"
        let memory = "references/practical/长期记忆与关系档案.md"
        let request = L.request(lines, note: "  我想约她看展 ", me: "我", maxChars: 60000, references: [conflict, "references/unknown.md"])
        XCTAssertTrue(request.hasPrefix("下面是开源技能「狗头军师」的完整说明"))
        XCTAssertTrue(request.contains(Skill.instructions))
        XCTAssertTrue(request.contains(Skill.text(conflict)))
        XCTAssertTrue(request.contains(Skill.text(memory)))
        XCTAssertFalse(request.contains("references/unknown.md"))
        XCTAssertTrue(request.contains("用户是「我」"))
        XCTAssertTrue(request.contains("Alice: 周六有空吗\n我: 有"))
        XCTAssertTrue(request.contains("\"replies\""))
        XCTAssertTrue(request.contains("\"portrait\""))
        XCTAssertTrue(request.contains("用户自述：（空）"))
        XCTAssertTrue(request.contains("还没有同意保存"))
        XCTAssertFalse(request.contains("多人群聊"))
        XCTAssertFalse(request.contains("%1"))
        XCTAssertFalse(request.contains("%2"))
        XCTAssertTrue(request.hasSuffix("用户备注 =====\n我想约她看展"))

        let empty = L.request([], note: " \n ", me: "Me", maxChars: 60000)
        XCTAssertTrue(empty.contains("聊天记录（从旧到新）=====\n（没有消息）"))
        XCTAssertTrue(empty.hasSuffix("（没有写）"))

        let group = L.request([self.in(5, "A", "x"), self.in(6, "B", "y")], note: "", me: "Me", maxChars: 60000)
        XCTAssertTrue(group.contains("这是多人群聊"))
    }

    func testRequestCarriesTheProfile() {
        let background = L.Background(
            me: "  INFJ，慢热  ",
            them: "同事，认识半年",
            learned: self.learned(stage: "暧昧", events: [L.Event(date: "12-01", text: "一起看了展")], hypotheses: [L.Hypothesis(text: "回复慢但会兑现", confidence: "中", evidence: "两次都按时到")]),
            saved: true
        )
        let request = L.request([], note: "", me: "我", maxChars: 60000, background: background)
        XCTAssertTrue(request.contains("用户自述：INFJ，慢热\n"))
        XCTAssertTrue(request.contains("用户对对象的补充：同事，认识半年\n"))
        XCTAssertTrue(request.contains("已记录的画像：\n阶段：暧昧\n事件：12-01 一起看了展\n暂定判断：回复慢但会兑现（把握：中） 依据：两次都按时到"))
        XCTAssertTrue(request.contains("用户已同意在本机保存档案"))
        XCTAssertTrue(L.routeRequest([], note: "", me: "我", maxChars: 60000, background: background).contains("用户自述：INFJ，慢热\n"))
    }

    func testRequestStaysWithinTheInputLimit() {
        let lines = (0 ..< L.contextMessages).map { _ in self.in(5, "Bob", String(repeating: "z", count: L.maxMessageChars)) }
        let note = String(repeating: "n", count: L.maxNoteChars * 3)
        var background = L.Background()
        background.me = String(repeating: "p", count: L.maxProfileChars * 2)
        let references = [
            "references/knowledge/19-核心书单与论文索引.md",
            "references/knowledge/20-经典社交体系的机制、证据与风险边界.md",
            "references/practical/提升表达逻辑性：从混乱到清晰的实用指南.md"
        ]
        for limit in [14000, 20000, 60000] {
            let request = L.request(lines, note: note, me: "Me", maxChars: limit, background: background, references: references)
            XCTAssertTrue(request.utf16.count <= limit)
            XCTAssertTrue(request.contains(Skill.instructions))
            XCTAssertTrue(request.contains("Bob: zzz"))
            let route = L.routeRequest(lines, note: note, me: "Me", maxChars: limit, background: background)
            XCTAssertTrue(route.utf16.count <= limit)
        }
        let all = L.request(lines, note: note, me: "Me", maxChars: 60000, background: background, references: references)
        for path in references {
            XCTAssertTrue(all.contains(Skill.text(path)))
        }
        // A small limit drops references, never the skill.
        let small = L.request(lines, note: note, me: "Me", maxChars: 14000, background: background, references: references)
        XCTAssertFalse(small.contains(Skill.text(references[2])))
    }

    func testParseFullAnswer() {
        let advice = L.parse("{\"alert\":\"\",\"feeling\":\"拿不准很正常。\\n先别急。\","
            + "\"facts\":[\"你提了周六看展\",\"对方说这周忙\"],"
            + "\"guesses\":[\"可能确实忙\"],\"unknowns\":[],"
            + "\"judgment\":\"投入大致对等。\",\"pick\":\"先接住，不追问时间。\","
            + "\"reasons\":[\"不施压\",\"留余地\",\"三\",\"四\",\"五\"],"
            + "\"replies\":[{\"tag\":\"稳健\",\"text\":\"好，那你先忙\",\"when\":\"现在\","
            + "\"cost\":\"主动权在对方\",\"next\":\"积极就约下周\"},"
            + "\"等你忙完再约\",{\"text\":\"  \"},{\"text\":\"三\"},{\"text\":\"四\"}],"
            + "\"action\":\"发第一条\",\"window\":\"下周仍不给时间就先停。\","
            + "\"signal\":\"对方主动提时间\",\"questions\":[\"你们见过几次\"],"
            + "\"portrait\":{\"stage\":\"暧昧\",\"events\":[{\"date\":\"12-01\",\"text\":\"提了看展\"}],"
            + "\"hypotheses\":[{\"text\":\"慢热\",\"confidence\":\"低\",\"evidence\":\"回复短\"}]},"
            + "\"change\":\"阶段记为暧昧\"}")
        var expected = L.Advice()
        expected.feeling = "拿不准很正常。 先别急。"
        expected.facts = ["你提了周六看展", "对方说这周忙"]
        expected.guesses = ["可能确实忙"]
        expected.judgment = "投入大致对等。"
        expected.pick = "先接住，不追问时间。"
        expected.reasons = ["不施压", "留余地", "三", "四"]
        expected.replies = [
            L.Reply(tag: "稳健", text: "好，那你先忙", when: "现在", cost: "主动权在对方", next: "积极就约下周"),
            L.Reply(text: "等你忙完再约"),
            L.Reply(text: "三")
        ]
        expected.action = "发第一条"
        expected.window = "下周仍不给时间就先停。"
        expected.signal = "对方主动提时间"
        expected.questions = ["你们见过几次"]
        expected.hasLearned = true
        expected.learned = self.learned(stage: "暧昧", events: [L.Event(date: "12-01", text: "提了看展")], hypotheses: [L.Hypothesis(text: "慢热", confidence: "低", evidence: "回复短")])
        expected.change = "阶段记为暧昧"
        XCTAssertEqual(advice, expected)
    }

    func testParseFencedAnswerAndAlert() {
        let advice = L.parse("好的，这是分析：\n```json\n{\"alert\": \"这像投资骗局，先别转账。\", \"pick\": \"先停\", \"replies\": []}\n```\n")
        XCTAssertEqual(advice.alert, "这像投资骗局，先别转账。")
        XCTAssertEqual(advice.pick, "先停")
        XCTAssertTrue(advice.replies.isEmpty)
        XCTAssertFalse(advice.hasLearned)
    }

    func testParseOtherTextIsTheAdvice() {
        let advice = L.parse("  我觉得可以先等等。 ")
        XCTAssertEqual(advice.pick, "我觉得可以先等等。")
        XCTAssertTrue(advice.replies.isEmpty)
        XCTAssertEqual(L.parse(""), L.Advice())
        XCTAssertTrue(L.parse("").isEmpty)
        XCTAssertEqual(L.parse("{broken").pick, "{broken")
        // Values of another type are dropped, not shown as text.
        let odd = L.parse("{\"pick\": 5, \"facts\": \"一条\", \"reasons\": [1, \"对\", true], \"portrait\": \"x\"}")
        XCTAssertEqual(odd.pick, "")
        XCTAssertEqual(odd.facts, ["一条"])
        XCTAssertEqual(odd.reasons, ["对"])
        XCTAssertFalse(odd.hasLearned)
    }

    func testLearnedIsBounded() {
        var learned = L.Learned()
        learned.stage = String(repeating: "s", count: L.maxItemChars * 2)
        for i in 0 ..< L.maxEvents + 5 {
            learned.events.append(L.Event(date: "12-01", text: "e\(i)"))
        }
        learned.events.append(L.Event(date: "12-02", text: "   "))
        for i in 0 ..< L.maxHypotheses + 3 {
            learned.hypotheses.append(L.Hypothesis(text: "h\(i)", confidence: "中", evidence: String(repeating: "v", count: L.maxItemChars * 2)))
        }
        let clean = L.cleanLearned(learned)
        XCTAssertEqual(clean.stage.utf16.count, L.maxItemChars + 1)
        XCTAssertEqual(clean.events.count, L.maxEvents)
        XCTAssertEqual(clean.hypotheses.count, L.maxHypotheses)
        XCTAssertEqual(clean.hypotheses.first?.evidence.utf16.count, L.maxItemChars + 1)
        XCTAssertTrue(L.cleanLearned(L.Learned()).isEmpty)
        XCTAssertTrue(L.learnedText(L.Learned()).isEmpty)
    }

    func testLearnAndUndo() {
        var portrait = L.Portrait()
        portrait.peerId = 7
        let first = self.learned(stage: "刚认识")
        L.learn(&portrait, first, change: "记下阶段")
        XCTAssertEqual(portrait.learned, first)
        XCTAssertTrue(portrait.canUndo)
        XCTAssertEqual(portrait.change, "记下阶段")

        // Nothing new: no update, the undo step stays.
        L.learn(&portrait, first, change: "没变")
        XCTAssertEqual(portrait.change, "记下阶段")
        XCTAssertTrue(portrait.before.isEmpty)

        var second = first
        second.events = [L.Event(date: "12-03", text: "一起吃饭")]
        L.learn(&portrait, second, change: "加了一次吃饭")
        XCTAssertEqual(portrait.learned, second)
        XCTAssertEqual(portrait.before, first)

        L.undoLearn(&portrait)
        XCTAssertEqual(portrait.learned, first)
        XCTAssertFalse(portrait.canUndo)
        XCTAssertTrue(portrait.change.isEmpty)
        L.undoLearn(&portrait)
        XCTAssertEqual(portrait.learned, first)
    }

    func testBookRoundTrip() {
        var book = L.Book()
        book.me = "INFJ"
        var a = L.Portrait()
        a.peerId = 5
        a.mine = "  同事  "
        a.date = 100
        L.learn(&a, self.learned(stage: "暧昧"), change: "记下阶段")
        L.putPortrait(&book, a)
        var b = L.Portrait()
        b.peerId = -1001234567890
        b.learned.hypotheses = [L.Hypothesis(text: "慢热", confidence: "低", evidence: "回复短")]
        b.date = 200
        L.putPortrait(&book, b)
        XCTAssertEqual(book.portraits.count, 2)
        XCTAssertEqual(book.portraits.first?.peerId, -1001234567890)
        XCTAssertEqual(L.findPortrait(book, peerId: 5).mine, "同事")
        XCTAssertTrue(L.findPortrait(book, peerId: 9).isEmpty)
        XCTAssertEqual(L.findPortrait(book, peerId: 9).peerId, 9)

        let restored = L.parseBook(L.serializeBook(book))
        XCTAssertEqual(restored, book)
        XCTAssertTrue(L.findPortrait(restored, peerId: 5).canUndo)
        XCTAssertFalse(L.findPortrait(restored, peerId: -1001234567890).canUndo)

        // An empty portrait removes the entry.
        var gone = L.findPortrait(book, peerId: 5)
        gone.mine = ""
        gone.learned = L.Learned()
        L.putPortrait(&book, gone)
        XCTAssertEqual(book.portraits.count, 1)

        XCTAssertEqual(L.parseBook(Data()), L.Book())
        XCTAssertEqual(L.parseBook(self.data("not json")), L.Book())
        XCTAssertEqual(L.parseBook(self.data("{\"list\":[{\"peer\":\"0\",\"mine\":\"x\"}]}")), L.Book())
    }

    func testBookReadsTheDesktopFile() {
        // The compact JSON desktop writes for the same book.
        let book = L.parseBook(self.data("{\"list\":[{\"before\":{\"events\":[],\"hypotheses\":[],\"stage\":\"\"},\"change\":\"记下阶段\",\"date\":100,"
            + "\"learned\":{\"events\":[{\"date\":\"12-01\",\"text\":\"看展\"}],\"hypotheses\":[],\"stage\":\"暧昧\"},\"mine\":\"同事\",\"peer\":\"5\"}],"
            + "\"me\":\"INFJ\",\"version\":2}"))
        XCTAssertEqual(book.me, "INFJ")
        let portrait = L.findPortrait(book, peerId: 5)
        XCTAssertEqual(portrait.mine, "同事")
        XCTAssertEqual(portrait.learned, self.learned(stage: "暧昧", events: [L.Event(date: "12-01", text: "看展")]))
        XCTAssertTrue(portrait.canUndo)
        XCTAssertEqual(portrait.change, "记下阶段")
        XCTAssertEqual(portrait.date, 100)
    }

    func testBookKeepsTheNewest() {
        var book = L.Book()
        for i in 1 ... L.maxPortraits + 5 {
            var portrait = L.Portrait()
            portrait.peerId = Int64(i)
            portrait.mine = "x"
            portrait.date = Int64(i)
            L.putPortrait(&book, portrait)
        }
        XCTAssertEqual(book.portraits.count, L.maxPortraits)
        XCTAssertTrue(L.findPortrait(book, peerId: 1).isEmpty)
        XCTAssertFalse(L.findPortrait(book, peerId: Int64(L.maxPortraits + 5)).isEmpty)
    }
}
