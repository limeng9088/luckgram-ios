import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import LuckgramAccountsStore

/// "关系军师" in the ✦ menu of the message field: reads the open chat and helps with the relationship
/// behind it. Sends the last 40 messages (speakers kept apart by sender id) and what is typed in the
/// field as a note with `task=chat`; the panel shows a reading, up to three replies that fill the
/// field (undoable, never sent), what to watch next, and a warning first when the chat shows
/// threats, coercion or money requests. With the memory switch on, one line per chat is kept in the
/// account's folder on this device and sent back next time. Same request and parsing as Android
/// `AiAdvisorFeature` and desktop `ai_advisor`.
public enum LuckgramAIAdvisor {
    public static var isEnabled: Bool {
        return LuckgramSettings.shared.isEnabled(LuckgramFeatures.aiAdvisor)
    }

    public static var isMemoryEnabled: Bool {
        return LuckgramSettings.shared.isEnabled(LuckgramFeatures.aiAdvisorMemory)
    }

    /// The registration line used by `LuckgramAIWritingFeatures`.
    static var menuItem: LuckgramAIWriting.MenuItem {
        Memory.observeSwitch()
        return .init(id: "ai_advisor", title: ("关系军师", "Relationship advisor"), icon: "person.2", order: LuckgramAIAdvisorLogic.menuOrder, allowsEmptyText: true, isVisible: { peer in
            return LuckgramAIAdvisor.isEnabled && LuckgramAIAdvisor.fits(peer)
        }, action: { host in
            AdvisorPanel(host: host).show()
        })
    }

    /// Not in bots, service chats, broadcast channels and secret chats. Saved Messages is told
    /// apart in the panel, where the account is known.
    static func fits(_ peer: EnginePeer?) -> Bool {
        guard let peer else {
            return false
        }
        switch peer {
        case let .user(user):
            return user.botInfo == nil && !user.id.isTelegramNotifications
        case .secretChat:
            return false
        case .channel:
            return !LuckgramAIWriting.isBroadcastChannel(peer)
        default:
            return true
        }
    }

    /// The chat's last messages, oldest first.
    static func lines(context: AccountContext, peerId: EnginePeer.Id, threadId: Int64?) -> Signal<[LuckgramAIAdvisorLogic.Line], NoError> {
        let accountPeerId = context.account.peerId
        let limit = LuckgramAIAdvisorLogic.contextMessages
        return context.engine.messages.searchMessages(location: .peer(peerId: peerId, fromId: nil, tags: nil, reactions: nil, threadId: threadId, minDate: nil, maxDate: nil), query: "", state: nil, limit: Int32(limit))
        |> take(1)
        |> map { result, _ -> [LuckgramAIAdvisorLogic.Line] in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "MM-dd HH:mm"
            let messages = result.messages.map { EngineMessage($0) }.sorted(by: { $0.id.id < $1.id.id }).suffix(limit)
            var lines: [LuckgramAIAdvisorLogic.Line] = []
            for message in messages {
                var text = message.text
                if text.isEmpty {
                    if message.media.contains(where: { $0 is TelegramMediaAction }) {
                        continue
                    } else if message.media.contains(where: { $0 is TelegramMediaImage }) {
                        text = LuckgramStrings.pick("[图片]", "[Photo]")
                    } else if let file = message.media.first(where: { $0 is TelegramMediaFile }) as? TelegramMediaFile {
                        if file.isVoice {
                            text = LuckgramStrings.pick("[语音]", "[Voice message]")
                        } else if file.isVideo || file.isInstantVideo {
                            text = LuckgramStrings.pick("[视频]", "[Video]")
                        } else if file.isSticker || file.isAnimatedSticker {
                            text = LuckgramStrings.pick("[贴纸]", "[Sticker]")
                        } else {
                            text = LuckgramStrings.pick("[文件]", "[File]")
                        }
                    } else {
                        continue
                    }
                }
                let out = message.author?.id == accountPeerId
                lines.append(LuckgramAIAdvisorLogic.Line(
                    senderId: message.author?.id.toInt64() ?? 0,
                    out: out,
                    name: out ? "" : (message.author?.compactDisplayTitle ?? ""),
                    time: formatter.string(from: Date(timeIntervalSince1970: Double(message.timestamp))),
                    text: text
                ))
            }
            return lines
        }
    }

    /// The saved lines: one file in the account's own folder, which TelegramCore removes when the
    /// account logs out or is deleted. Nothing is uploaded. Main queue only.
    enum Memory {
        static let fileName = "luckgram-advisor-memos.json"

        private static func path(_ basePath: String) -> String {
            return basePath + "/" + fileName
        }

        private static func load(_ basePath: String) -> [LuckgramAIAdvisorLogic.Memo] {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path(basePath))) else {
                return []
            }
            return LuckgramAIAdvisorLogic.parseMemos(data)
        }

        static func memo(context: AccountContext, peerId: Int64) -> String {
            let basePath = context.account.basePath
            if !LuckgramAIAdvisor.isMemoryEnabled {
                // The switch may have gone off before this account's folder was known.
                try? FileManager.default.removeItem(atPath: path(basePath))
                return ""
            }
            return LuckgramAIAdvisorLogic.findMemo(load(basePath), peerId: peerId)
        }

        /// Saves the line for the chat, or removes it when blank.
        static func set(context: AccountContext, peerId: Int64, text: String) {
            let basePath = context.account.basePath
            var memos = load(basePath)
            LuckgramAIAdvisorLogic.putMemo(&memos, LuckgramAIAdvisorLogic.Memo(peerId: peerId, text: text, date: Int64(Date().timeIntervalSince1970)))
            if memos.isEmpty {
                try? FileManager.default.removeItem(atPath: path(basePath))
            } else {
                try? LuckgramAIAdvisorLogic.serializeMemos(memos).write(to: URL(fileURLWithPath: path(basePath)), options: .atomic)
            }
        }

        /// The saved lines of every account folder under the app's root.
        static func wipeAll() {
            guard let rootPath = LuckgramDoubleBottomState.shared.configuredRootPath else {
                return
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: rootPath)) ?? []
            for name in names where name.hasPrefix("account-") {
                try? FileManager.default.removeItem(atPath: path(rootPath + "/" + name))
            }
        }

        private static var switchDisposable: Disposable?

        /// Turning the memory switch off deletes the saved lines of every account.
        static func observeSwitch() {
            if switchDisposable != nil {
                return
            }
            switchDisposable = LuckgramSettings.shared.changes.startStrict(next: { key in
                if (key == nil || key == LuckgramFeatures.aiAdvisorMemory) && !LuckgramAIAdvisor.isMemoryEnabled {
                    wipeAll()
                }
            })
        }
    }

    private final class AdvisorPanel: UIView {
        private static let maxBodyHeight: CGFloat = 260.0

        private weak var host: LuckgramAIWritingHost?
        /// The chat the panel was opened in: the saved line always belongs to it.
        private let peerId: EnginePeer.Id?
        private let titleLabel = UILabel()
        private let forgetButton = UIButton(type: .system)
        private let undoButton = UIButton(type: .system)
        private let againButton = UIButton(type: .system)
        private let closeButton = UIButton(type: .system)
        private let scrollView = UIScrollView()
        private let statusLabel = UILabel()
        private let alertLabel = UILabel()
        private let readLabel = UILabel()
        private let nextLabel = UILabel()
        private let memoLabel = UILabel()
        private let aboutLabel = UILabel()
        private var rows: [UIButton] = []
        private var advice = LuckgramAIAdvisorLogic.Advice()
        private var status = ""
        private var memo = ""
        private var note = ""
        private var picked = false
        private var disposable: Disposable?

        init(host: LuckgramAIWritingHost) {
            self.host = host
            self.peerId = host.peerId
            super.init(frame: .zero)
            self.titleLabel.text = LuckgramStrings.pick("关系军师", "Relationship advisor")
            self.titleLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
            self.titleLabel.textColor = .secondaryLabel
            self.forgetButton.setTitle(LuckgramStrings.pick("忘记", "Forget"), for: .normal)
            self.forgetButton.isHidden = true
            self.forgetButton.addTarget(self, action: #selector(self.forgetPressed), for: .touchUpInside)
            self.undoButton.setTitle(LuckgramStrings.pick("撤销", "Undo"), for: .normal)
            self.undoButton.isHidden = true
            self.undoButton.addTarget(self, action: #selector(self.undoPressed), for: .touchUpInside)
            self.againButton.setTitle(LuckgramStrings.pick("再看一次", "Try again"), for: .normal)
            self.againButton.addTarget(self, action: #selector(self.againPressed), for: .touchUpInside)
            self.closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
            self.closeButton.accessibilityLabel = LuckgramStrings.pick("关闭", "Close")
            self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
            for button in [self.forgetButton, self.undoButton, self.againButton] {
                button.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
            }
            self.statusLabel.font = UIFont.systemFont(ofSize: 14.0)
            self.statusLabel.textColor = .secondaryLabel
            self.alertLabel.font = UIFont.systemFont(ofSize: 15.0, weight: .semibold)
            self.alertLabel.textColor = .systemRed
            self.readLabel.font = UIFont.systemFont(ofSize: 15.0)
            self.readLabel.textColor = .label
            for label in [self.nextLabel, self.memoLabel] {
                label.font = UIFont.systemFont(ofSize: 13.0)
                label.textColor = .secondaryLabel
            }
            self.aboutLabel.font = UIFont.systemFont(ofSize: 12.0)
            self.aboutLabel.textColor = .secondaryLabel
            self.aboutLabel.text = LuckgramStrings.pick(
                "AI 生成，可能有误。点一条建议会填进输入框，不会自动发送。先在输入框写下你的想法再打开，建议会更贴合。",
                "AI generated, may be wrong. Tapping a suggestion fills the field and never sends. Type what you want first for closer advice."
            )
            for v in [self.titleLabel, self.forgetButton, self.undoButton, self.againButton, self.closeButton, self.scrollView] as [UIView] {
                self.addSubview(v)
            }
            for label in [self.statusLabel, self.alertLabel, self.readLabel, self.nextLabel, self.memoLabel, self.aboutLabel] {
                label.numberOfLines = 0
                self.scrollView.addSubview(label)
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            self.disposable?.dispose()
        }

        func show() {
            guard let host = self.host else {
                return
            }
            self.note = host.text
            self.relayout()
            self.generate()
        }

        /// False once the field belongs to another chat: nothing is written to it then.
        private var sameChat: Bool {
            return self.host?.peerId == self.peerId
        }

        @objc private func forgetPressed() {
            guard let host = self.host, let peerId = self.peerId else {
                return
            }
            Memory.set(context: host.context, peerId: peerId.toInt64(), text: "")
            self.memo = ""
            self.relayout()
        }

        @objc private func undoPressed() {
            guard self.sameChat else {
                return
            }
            self.host?.undo()
            self.picked = false
            self.undoButton.isHidden = true
            self.relayout()
        }

        @objc private func againPressed() {
            self.generate()
        }

        @objc private func closePressed() {
            self.disposable?.dispose()
            self.host?.hidePanel(self)
        }

        private func generate() {
            guard let host = self.host, let peerId = self.peerId else {
                return
            }
            guard self.sameChat else {
                self.disposable?.dispose()
                host.hidePanel(self)
                return
            }
            self.disposable?.dispose()
            self.advice = LuckgramAIAdvisorLogic.Advice()
            let context = host.context
            if peerId == context.account.peerId {
                self.status = LuckgramStrings.pick("收藏夹里没有对方，换一个聊天再用。", "Saved Messages has no other person. Try it in another chat.")
                self.againButton.isEnabled = false
                self.relayout()
                return
            }
            self.status = LuckgramStrings.pick("正在看这段聊天…", "Reading the chat…")
            self.againButton.isEnabled = false
            let memoryOn = LuckgramAIAdvisor.isMemoryEnabled
            let memoPeerId = peerId.toInt64()
            let previous = Memory.memo(context: context, peerId: memoPeerId)
            self.memo = previous
            self.relayout()
            let note = self.note
            let limit = LuckgramSettings.shared.remoteInt("ai.max_input_chars", default: 60000)
            self.disposable = (LuckgramAIAdvisor.lines(context: context, peerId: peerId, threadId: host.threadId)
            |> castError(LuckgramAIError.self)
            |> mapToSignal { lines -> Signal<LuckgramAI.ChatEvent, LuckgramAIError> in
                let content = LuckgramAIAdvisorLogic.request(lines, note: note, me: LuckgramStrings.pick("我", "Me"), maxChars: limit, memoryOn: memoryOn, previousMemo: previous)
                return LuckgramAI.shared.chat(context: context, present: { [weak host] c in
                    host?.present(c)
                }, task: .chat, messages: [.user(content)], stream: true)
            }
            |> deliverOnMainQueue).startStrict(next: { [weak self] event in
                guard let self else {
                    return
                }
                switch event {
                case let .delta(_, text):
                    self.advice = LuckgramAIAdvisorLogic.parse(text)
                    if !self.advice.alert.isEmpty || !self.advice.read.isEmpty {
                        self.status = ""
                    }
                case let .completed(text):
                    self.advice = LuckgramAIAdvisorLogic.parse(text + "\n")
                    self.againButton.isEnabled = true
                    self.status = self.advice.isEmpty ? LuckgramStrings.pick("没有得到建议，请再试一次", "No advice. Please try again") : ""
                    if memoryOn && !self.advice.memo.isEmpty {
                        Memory.set(context: context, peerId: memoPeerId, text: self.advice.memo)
                        self.memo = Memory.memo(context: context, peerId: memoPeerId)
                    }
                }
                self.relayout()
            }, error: { [weak self] error in
                guard let self else {
                    return
                }
                self.againButton.isEnabled = true
                if error.code == LuckgramAIError.consentDenied {
                    self.host?.hidePanel(self)
                    return
                }
                self.advice = LuckgramAIAdvisorLogic.Advice()
                self.status = error.localizedMessage
                self.relayout()
            })
        }

        @objc private func rowPressed(_ sender: UIButton) {
            guard sender.tag < self.advice.replies.count, let host = self.host, self.sameChat else {
                return
            }
            // replaces the field (undo restores the user's text), never sends
            host.setText(self.advice.replies[sender.tag], undoable: !self.picked)
            self.picked = true
            self.undoButton.isHidden = false
            self.relayout()
        }

        private func height(_ text: String, _ font: UIFont, _ width: CGFloat) -> CGFloat {
            return ceil((text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil).height)
        }

        private func place(_ label: UILabel, _ text: String, _ y: inout CGFloat, _ width: CGFloat) {
            label.text = text
            label.isHidden = text.isEmpty
            if text.isEmpty {
                return
            }
            let h = self.height(text, label.font, width - 28.0)
            label.frame = CGRect(x: 14.0, y: y, width: width - 28.0, height: h)
            y += h + 8.0
        }

        private func relayout() {
            guard let host = self.host else {
                return
            }
            let width = max(200.0, (self.superview?.bounds.width ?? UIScreen.main.bounds.width - 16.0))
            self.titleLabel.frame = CGRect(x: 14.0, y: 0.0, width: 120.0, height: 40.0)
            self.closeButton.frame = CGRect(x: width - 40.0, y: 0.0, width: 40.0, height: 40.0)
            var right = self.closeButton.frame.minX
            self.forgetButton.isHidden = self.memo.isEmpty
            for button in [self.againButton, self.undoButton, self.forgetButton] where !button.isHidden {
                button.sizeToFit()
                right -= button.bounds.width + 10.0
                button.frame = CGRect(x: right, y: 0.0, width: button.bounds.width, height: 40.0)
            }

            var y: CGFloat = 0.0
            self.place(self.statusLabel, self.status, &y, width)
            self.place(self.alertLabel, self.advice.alert, &y, width)
            self.place(self.readLabel, self.advice.read, &y, width)
            let font = UIFont.systemFont(ofSize: 15.0)
            while self.rows.count < self.advice.replies.count {
                let row = UIButton(type: .system)
                row.contentHorizontalAlignment = .leading
                row.titleLabel?.numberOfLines = 0
                row.titleLabel?.font = font
                row.tag = self.rows.count
                row.addTarget(self, action: #selector(self.rowPressed(_:)), for: .touchUpInside)
                self.scrollView.addSubview(row)
                self.rows.append(row)
            }
            for (i, row) in self.rows.enumerated() {
                if i < self.advice.replies.count {
                    row.isHidden = false
                    row.setTitle(self.advice.replies[i], for: .normal)
                    let h = self.height(self.advice.replies[i], font, width - 28.0) + 16.0
                    row.frame = CGRect(x: 14.0, y: y, width: width - 28.0, height: h)
                    y += h
                } else {
                    row.isHidden = true
                }
            }
            if !self.advice.replies.isEmpty {
                y += 8.0
            }
            self.place(self.nextLabel, self.advice.next, &y, width)
            self.place(self.memoLabel, self.memo.isEmpty ? "" : LuckgramStrings.pick("已记住：", "Remembered: ") + self.memo, &y, width)
            self.place(self.aboutLabel, self.aboutLabel.text ?? "", &y, width)

            let bodyHeight = min(y, AdvisorPanel.maxBodyHeight)
            self.scrollView.frame = CGRect(x: 0.0, y: 40.0, width: width, height: bodyHeight)
            self.scrollView.contentSize = CGSize(width: width, height: y)
            host.showPanel(self, height: 40.0 + bodyHeight + 6.0)
        }
    }
}
