import XCTest
import Foundation
import LuckgramUI

/// Same cases as Android `AiAdvisorTextTest` and desktop `ai_advisor_logic_tests`.
final class LuckgramAIAdvisorLogicTests: XCTestCase {
    typealias L = LuckgramAIAdvisorLogic

    private func `in`(_ id: Int64, _ name: String, _ text: String) -> L.Line {
        return L.Line(senderId: id, out: false, name: name, time: "", text: text)
    }

    private func out(_ text: String) -> L.Line {
        return L.Line(senderId: 1, out: true, name: "ignored", time: "", text: text)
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
        XCTAssertEqual(cut.transcript.count, 4 + L.maxMessageChars + 1)
        XCTAssertTrue(cut.transcript.hasSuffix("…"))
        XCTAssertEqual(cut.others, 0)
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

    func testRequestWithAndWithoutNote() {
        let withNote = L.request([self.in(5, "Alice", "周六有空吗"), self.out("有")], note: "  我想约她看展 ", me: "我", maxChars: 60000)
        XCTAssertTrue(withNote.hasPrefix("You are my relationship advisor"))
        XCTAssertTrue(withNote.contains("\"我\" is me"))
        XCTAssertTrue(withNote.contains("Alice: 周六有空吗\n我: 有"))
        XCTAssertTrue(withNote.contains("READ:"))
        XCTAssertTrue(withNote.contains("ALERT"))
        XCTAssertFalse(withNote.contains("group chat"))
        XCTAssertTrue(withNote.hasSuffix("My note: 我想约她看展"))

        let noNote = L.request([], note: " \n ", me: "Me", maxChars: 60000)
        XCTAssertTrue(noNote.contains("Chat (oldest first):\n(none)"))
        XCTAssertTrue(noNote.hasSuffix("what I could send."))

        let group = L.request([self.in(5, "A", "x"), self.in(6, "B", "y")], note: "", me: "Me", maxChars: 60000)
        XCTAssertTrue(group.contains("This is a group chat"))
    }

    func testRequestStaysWithinTheInputLimit() {
        let lines = (0 ..< L.contextMessages).map { _ in self.in(5, "Bob", String(repeating: "z", count: L.maxMessageChars)) }
        let request = L.request(lines, note: String(repeating: "n", count: L.maxNoteChars * 3), me: "Me", maxChars: 8000)
        XCTAssertTrue(request.count <= 8000)
        XCTAssertTrue(request.contains("Bob: zzz"))
    }

    func testMemoryInRequestOnlyWhenOn() {
        let lines = [self.in(5, "Alice", "hi")]
        let off = L.request(lines, note: "", me: "Me", maxChars: 60000, memoryOn: false, previousMemo: "old note")
        XCTAssertFalse(off.contains("NOTE:"))
        XCTAssertFalse(off.contains("old note"))

        let first = L.request(lines, note: "", me: "Me", maxChars: 60000, memoryOn: true, previousMemo: "")
        XCTAssertTrue(first.contains("NOTE: one line under 200 characters"))
        XCTAssertFalse(first.contains("Your note from last time"))

        let again = L.request(lines, note: "想约她", me: "Me", maxChars: 60000, memoryOn: true, previousMemo: " 大学同学，\n上周吵过一次 ")
        XCTAssertTrue(again.contains("the messages win): 大学同学， 上周吵过一次\n\nMy note: 想约她"))
    }

    func testParseFullAnswer() {
        let a = L.parse("READ: 你有点悬着。\n他三周没有主动约。\nREPLY: 1. \"周六一起吃饭吗\"\nREPLY: “等你忙完再约”\nREPLY: 最近还好吗\nREPLY: 第四条不要\nNEXT: 看他会不会给具体时间。\n")
        XCTAssertEqual(a.alert, "")
        XCTAssertEqual(a.read, "你有点悬着。\n他三周没有主动约。")
        XCTAssertEqual(a.replies, ["周六一起吃饭吗", "等你忙完再约", "最近还好吗"])
        XCTAssertEqual(a.next, "看他会不会给具体时间。")
        XCTAssertEqual(a.memo, "")
    }

    func testParseMarkupCaseAndFullWidthColon() {
        let a = L.parse("**Alert:** 先别转账。\n## read： 这像投资骗局。\n- Reply: 我不参与投资了\nnext:保存聊天记录并报警。")
        XCTAssertEqual(a.alert, "先别转账。")
        XCTAssertEqual(a.read, "这像投资骗局。")
        XCTAssertEqual(a.replies, ["我不参与投资了"])
        XCTAssertEqual(a.next, "保存聊天记录并报警。")
    }

    func testParsePartialStream() {
        XCTAssertTrue(L.parse("").isEmpty)
        XCTAssertTrue(L.parse("RE").isEmpty)
        XCTAssertEqual(L.parse("READ: 先").read, "先")

        let beforeTag = L.parse("READ: 一句话。\nREP")
        XCTAssertEqual(beforeTag.read, "一句话。")
        XCTAssertTrue(beforeTag.replies.isEmpty)

        XCTAssertTrue(L.parse("READ: 一句话。\nREPLY:").replies.isEmpty)
        XCTAssertEqual(L.parse("READ: 一句话。\nREPLY: 好的\nREPLY: 那周").replies, ["好的", "那周"])
    }

    func testParseUntaggedTextIsTheReading() {
        let a = L.parse("我看不出你们的关系。\n能多说一点吗？\n")
        XCTAssertEqual(a.read, "我看不出你们的关系。\n能多说一点吗？")
        XCTAssertTrue(a.replies.isEmpty)
        XCTAssertEqual(a.next, "")
        XCTAssertEqual(L.parse("READ: ok\nReplying late is fine\n").read, "ok\nReplying late is fine")
    }

    func testParseMemo() {
        let a = L.parse("READ: ok\nREPLY: 好\nNEXT: 等\nNOTE: 大学同学，\n想修复关系\n")
        XCTAssertEqual(a.next, "等")
        XCTAssertEqual(a.memo, "大学同学， 想修复关系")
        XCTAssertEqual(L.parse("READ: ok\nNO").memo, "")
        XCTAssertEqual(L.parse("NOTE: " + String(repeating: "m", count: L.maxMemoChars + 30) + "\n").memo.count, L.maxMemoChars + 1)
    }

    func testMemosPutFindForget() {
        var memos: [L.Memo] = []
        L.putMemo(&memos, L.Memo(peerId: 5, text: "a", date: 100))
        L.putMemo(&memos, L.Memo(peerId: 6, text: "b", date: 200))
        L.putMemo(&memos, L.Memo(peerId: 5, text: " a2 ", date: 300))
        XCTAssertEqual(memos.count, 2)
        XCTAssertEqual(L.findMemo(memos, peerId: 5), "a2")
        XCTAssertEqual(L.findMemo(memos, peerId: 6), "b")
        XCTAssertEqual(L.findMemo(memos, peerId: 7), "")
        XCTAssertEqual(memos.first?.peerId, 5)

        L.putMemo(&memos, L.Memo(peerId: 6, text: "  ", date: 400))
        XCTAssertEqual(memos.count, 1)
        L.putMemo(&memos, L.Memo(peerId: 0, text: "no peer", date: 500))
        XCTAssertEqual(memos.count, 1)
    }

    func testMemosKeepTheNewest() {
        var memos: [L.Memo] = []
        for i in 1 ... L.maxMemos + 5 {
            L.putMemo(&memos, L.Memo(peerId: Int64(i), text: "m", date: Int64(i)))
        }
        XCTAssertEqual(memos.count, L.maxMemos)
        XCTAssertEqual(L.findMemo(memos, peerId: 1), "")
        XCTAssertEqual(L.findMemo(memos, peerId: 5), "")
        XCTAssertEqual(L.findMemo(memos, peerId: 6), "m")
        XCTAssertEqual(L.findMemo(memos, peerId: Int64(L.maxMemos + 5)), "m")
    }

    func testMemosRoundTrip() {
        var memos: [L.Memo] = []
        L.putMemo(&memos, L.Memo(peerId: -1001234567890123, text: "群里的同事", date: 1797000000))
        L.putMemo(&memos, L.Memo(peerId: 7943234085, text: "老同学 \"阿哲\"", date: 1797000100))
        let parsed = L.parseMemos(L.serializeMemos(memos))
        XCTAssertEqual(parsed, memos)
        XCTAssertTrue(L.parseMemos(Data()).isEmpty)
        XCTAssertTrue(L.parseMemos(Data("not json".utf8)).isEmpty)
        XCTAssertTrue(L.parseMemos(Data("{\"version\":1,\"memos\":[{\"peer\":\"x\",\"text\":\"t\",\"date\":1}]}".utf8)).isEmpty)
    }

    func testMenuOrderBetweenReplyAndPost() {
        XCTAssertTrue(L.menuOrder > 0)
        XCTAssertTrue(L.menuOrder < 10)
    }
}
