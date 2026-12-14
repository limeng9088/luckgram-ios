import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext
import LuckgramAccountsStore

/// "狗头军师" in the ✦ menu of the message field: reads the open chat and advises on the relationship
/// behind it, working by the open-source goutoujunshi skill (`LuckgramAIAdvisorSkill`, MIT) and not
/// by rules of our own. Two requests with `task=chat`: the first picks the 1–3 reference files the
/// skill says to load for this problem, the second sends SKILL.md, those references, the profile,
/// the last 40 messages (speakers kept apart by sender id) and what is typed in the field as a
/// note. The panel shows the skill's five steps in its order; each reply can be sent (only by the
/// user's tap on that one reply), filled into the field (undoable) or copied. A portrait of the
/// person grows with every analysis; it is kept in the account's folder on this device only with
/// the memory switch on. Same requests and parsing as desktop `ai_advisor`.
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
        return .init(id: "ai_advisor", title: ("狗头军师", "Relationship advisor"), icon: "person.2", order: LuckgramAIAdvisorLogic.menuOrder, allowsEmptyText: true, isVisible: { peer in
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
                // Sent as a channel or as an anonymous admin, the author is not my account.
                let out = message.author?.id == accountPeerId || !message.flags.contains(.Incoming)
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

    /// The portraits: one JSON file in the account's own folder, which TelegramCore removes when
    /// the account logs out or is deleted. Nothing is read or kept unless the memory switch is on,
    /// and nothing is uploaded except inside the requests. Main queue only.
    enum Memory {
        static let fileName = "luckgram-advisor-portraits.json"
        /// One line per chat, before the portraits.
        static let oldFileName = "luckgram-advisor-memos.json"

        private static func remove(_ basePath: String) {
            for name in [fileName, oldFileName] {
                try? FileManager.default.removeItem(atPath: basePath + "/" + name)
            }
        }

        static func load(context: AccountContext) -> LuckgramAIAdvisorLogic.Book {
            let basePath = context.account.basePath
            if !LuckgramAIAdvisor.isMemoryEnabled {
                // The switch may have gone off before this account's folder was known.
                remove(basePath)
                return LuckgramAIAdvisorLogic.Book()
            }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: basePath + "/" + fileName)) else {
                return LuckgramAIAdvisorLogic.Book()
            }
            return LuckgramAIAdvisorLogic.parseBook(data)
        }

        static func save(context: AccountContext, book: LuckgramAIAdvisorLogic.Book) {
            guard LuckgramAIAdvisor.isMemoryEnabled else {
                return
            }
            let basePath = context.account.basePath
            if book == LuckgramAIAdvisorLogic.Book() {
                remove(basePath)
                return
            }
            try? LuckgramAIAdvisorLogic.serializeBook(book).write(to: URL(fileURLWithPath: basePath + "/" + fileName), options: .atomic)
            try? FileManager.default.removeItem(atPath: basePath + "/" + oldFileName)
        }

        /// The portraits (and the older one-line notes) of every account folder under the app's root.
        static func wipeAll() {
            guard let rootPath = LuckgramDoubleBottomState.shared.configuredRootPath else {
                return
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: rootPath)) ?? []
            for name in names where name.hasPrefix("account-") {
                remove(rootPath + "/" + name)
            }
        }

        private static var switchDisposable: Disposable?

        /// Turning the memory switch off deletes everything kept, for every account.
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
        private typealias Logic = LuckgramAIAdvisorLogic

        private static let maxBodyHeight: CGFloat = 260.0
        private static let headerHeight: CGFloat = 40.0
        private static let inset: CGFloat = 14.0
        private static let profileFieldHeight: CGFloat = 96.0

        private enum Page {
            case advice
            case portrait
            case license
        }

        private enum Step {
            /// Step one answered: the references chosen.
            case routed([String])
            /// Step two is being written: UTF-16 units so far.
            case writing(Int)
            case done(String)
        }

        private struct Link {
            let title: String
            let action: (UIButton) -> Void
        }

        private weak var host: LuckgramAIWritingHost?
        /// The chat the panel was opened in: the portrait always belongs to it.
        private let peerId: EnginePeer.Id?
        private let titleLabel = UILabel()
        private let undoButton = UIButton(type: .system)
        private let againButton = UIButton(type: .system)
        private let profileButton = UIButton(type: .system)
        private let closeButton = UIButton(type: .system)
        private let scrollView = UIScrollView()
        /// Everything that scrolls; built again by every `render()`.
        private let content = UIView()
        private let aboutMeView = UITextView()
        private let aboutThemView = UITextView()
        private var advice = Logic.Advice()
        private var references: [String] = []
        private var status = ""
        private var note = ""
        /// What I wrote about myself.
        private var me = ""
        /// This person's; kept only if I agreed.
        private var portrait = Logic.Portrait()
        private var more = Set<Int>()
        private var page = Page.advice
        private var busy = false
        /// This analysis changed the portrait.
        private var updated = false
        private var picked = false
        /// Said no to keeping it: not asked again in this panel.
        private var declined = false
        private var laidOutWidth: CGFloat = 0.0
        private var disposable: Disposable?

        init(host: LuckgramAIWritingHost) {
            self.host = host
            self.peerId = host.peerId
            super.init(frame: .zero)
            self.titleLabel.text = LuckgramStrings.pick("狗头军师", "Advisor")
            self.titleLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
            self.titleLabel.textColor = .secondaryLabel
            self.undoButton.setTitle(LuckgramStrings.pick("撤销填入", "Undo"), for: .normal)
            self.undoButton.isHidden = true
            self.undoButton.addTarget(self, action: #selector(self.undoPressed), for: .touchUpInside)
            self.againButton.setTitle(LuckgramStrings.pick("重新分析", "Again"), for: .normal)
            self.againButton.addTarget(self, action: #selector(self.againPressed), for: .touchUpInside)
            self.profileButton.setTitle(LuckgramStrings.pick("画像", "Profile"), for: .normal)
            self.profileButton.addTarget(self, action: #selector(self.profilePressed), for: .touchUpInside)
            self.closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
            self.closeButton.accessibilityLabel = LuckgramStrings.pick("关闭", "Close")
            self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
            for button in [self.undoButton, self.againButton, self.profileButton] {
                button.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
            }
            for view in [self.aboutMeView, self.aboutThemView] {
                view.font = UIFont.systemFont(ofSize: 15.0)
                view.backgroundColor = .tertiarySystemFill
                view.layer.cornerRadius = 10.0
                view.textContainerInset = UIEdgeInsets(top: 8.0, left: 6.0, bottom: 8.0, right: 6.0)
                view.isHidden = true
                self.content.addSubview(view)
            }
            self.scrollView.addSubview(self.content)
            for v in [self.titleLabel, self.undoButton, self.againButton, self.profileButton, self.closeButton, self.scrollView] as [UIView] {
                self.addSubview(v)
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
            if let peerId = self.peerId {
                let book = Memory.load(context: host.context)
                self.me = book.me
                self.portrait = Logic.findPortrait(book, peerId: peerId.toInt64())
            }
            self.generate()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The panel gets its real width (iPad, rotation) after it is shown.
            if self.laidOutWidth != 0.0 && abs(max(200.0, self.bounds.width) - self.laidOutWidth) > 0.5 {
                self.render()
            }
        }

        /// False once the field belongs to another chat: nothing is written to it then.
        private var sameChat: Bool {
            return self.host?.peerId == self.peerId
        }

        // MARK: Storage

        /// Keeps what the panel knows, only when I agreed to it.
        private func persist() {
            guard LuckgramAIAdvisor.isMemoryEnabled, let host = self.host, let peerId = self.peerId else {
                return
            }
            var book = Memory.load(context: host.context)
            book.me = Logic.cleanProfile(self.me)
            self.portrait.peerId = peerId.toInt64()
            self.portrait.date = Int64(Date().timeIntervalSince1970)
            Logic.putPortrait(&book, self.portrait)
            Memory.save(context: host.context, book: book)
        }

        /// My own tap on "允许": the switch goes on and what the panel knows is kept.
        private func allowKeeping() {
            LuckgramSettings.shared.setEnabled(LuckgramFeatures.aiAdvisorMemory, true)
            if !LuckgramAIAdvisor.isMemoryEnabled {
                // Not available here: do not ask again in this panel.
                self.declined = true
            }
            self.persist()
        }

        // MARK: Header

        @objc private func undoPressed() {
            guard self.sameChat else {
                return
            }
            self.host?.undo()
            self.picked = false
            self.undoButton.isHidden = true
            self.render()
        }

        @objc private func againPressed() {
            // What I wrote in the field since is my note for this round, unless it is a reply I
            // filled in from here.
            if !self.picked, self.sameChat, let host = self.host {
                self.note = host.text
            }
            self.generate()
        }

        @objc private func profilePressed() {
            self.showPage(.portrait)
        }

        @objc private func closePressed() {
            self.close()
        }

        private func close() {
            self.disposable?.dispose()
            self.endEditing(true)
            self.host?.hidePanel(self)
        }

        private func showPage(_ page: Page) {
            if page == .portrait && self.page == .advice {
                self.aboutMeView.text = self.me
                self.aboutThemView.text = self.portrait.mine
            }
            if page != .portrait {
                self.endEditing(true)
            }
            self.page = page
            self.scrollView.contentOffset = .zero
            self.render()
        }

        /// The tap that asks for it may come from a button `render()` removes.
        private func renderLater() {
            DispatchQueue.main.async { [weak self] in
                self?.render()
            }
        }

        // MARK: Requests

        private func background() -> Logic.Background {
            return Logic.Background(me: self.me, them: self.portrait.mine, learned: self.portrait.learned, saved: LuckgramAIAdvisor.isMemoryEnabled)
        }

        /// Step one, the skill's 按需加载, picks the references; step two answers with them.
        private func generate() {
            guard let host = self.host, let peerId = self.peerId else {
                return
            }
            guard self.sameChat else {
                self.close()
                return
            }
            self.disposable?.dispose()
            self.advice = Logic.Advice()
            self.references = []
            self.updated = false
            self.more.removeAll()
            self.page = .advice
            self.endEditing(true)
            self.scrollView.contentOffset = .zero
            let context = host.context
            if peerId == context.account.peerId {
                self.status = LuckgramStrings.pick("收藏夹里没有对方，换一个聊天再用。", "Saved Messages has no other person. Try it in another chat.")
                self.busy = false
                self.againButton.isEnabled = false
                self.render()
                return
            }
            self.status = LuckgramStrings.pick("正在看这段聊天，挑需要的参考…", "Reading the chat, choosing references…")
            self.busy = true
            let note = self.note
            let me = LuckgramStrings.pick("我", "Me")
            let background = self.background()
            let limit = LuckgramSettings.shared.remoteInt("ai.max_input_chars", default: 60000)
            weak var weakHost = host
            self.disposable = (LuckgramAIAdvisor.lines(context: context, peerId: peerId, threadId: host.threadId)
            |> castError(LuckgramAIError.self)
            |> mapToSignal { lines -> Signal<Step, LuckgramAIError> in
                let route = Logic.routeRequest(lines, note: note, me: me, maxChars: limit, background: background)
                return LuckgramAI.shared.chat(context: context, present: { c in
                    weakHost?.present(c)
                }, task: .chat, messages: [.user(route)], stream: true)
                |> mapToSignal { event -> Signal<Step, LuckgramAIError> in
                    guard case let .completed(text) = event else {
                        return .complete()
                    }
                    let references = Logic.parseRoute(text)
                    let request = Logic.request(lines, note: note, me: me, maxChars: limit, background: background, references: references)
                    let answer = LuckgramAI.shared.chat(context: context, present: { c in
                        weakHost?.present(c)
                    }, task: .chat, messages: [.user(request)], stream: true)
                    |> map { event -> Step in
                        switch event {
                        case let .delta(_, text):
                            return .writing(text.utf16.count)
                        case let .completed(text):
                            return .done(text)
                        }
                    }
                    return Signal<Step, LuckgramAIError>.single(.routed(references)) |> then(answer)
                }
            }
            |> deliverOnMainQueue).startStrict(next: { [weak self] step in
                guard let self else {
                    return
                }
                switch step {
                case let .routed(references):
                    self.references = references
                    self.status = LuckgramStrings.pick("正在按狗头军师分析…", "Analysing…")
                case let .writing(count):
                    let status = LuckgramStrings.pick("正在按狗头军师分析…已写 ", "Analysing… ") + String((count / 50) * 50) + LuckgramStrings.pick(" 字", " characters")
                    if self.status == status {
                        return
                    }
                    self.status = status
                case let .done(text):
                    self.busy = false
                    self.advice = Logic.parse(text)
                    self.status = self.advice.isEmpty ? LuckgramStrings.pick("没有得到建议，请重新分析", "No advice. Please try again") : ""
                    if self.advice.hasLearned {
                        // The portrait grows with every analysis.
                        let before = self.portrait.learned
                        Logic.learn(&self.portrait, self.advice.learned, change: self.advice.change)
                        self.updated = before != self.portrait.learned
                        self.persist()
                    }
                }
                self.render()
            }, error: { [weak self] error in
                guard let self else {
                    return
                }
                self.busy = false
                if error.code == LuckgramAIError.consentDenied {
                    self.close()
                    return
                }
                self.advice = Logic.Advice()
                self.status = error.localizedMessage
                self.render()
            })
            self.render()
        }

        // MARK: Blocks

        private func height(_ text: String, _ font: UIFont, _ width: CGFloat) -> CGFloat {
            return ceil((text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil).height)
        }

        private static let textFont = UIFont.systemFont(ofSize: 15.0)
        private static let subFont = UIFont.systemFont(ofSize: 13.0)

        /// A label under `y` in `parent`; nothing for an empty text.
        private func addLabel(_ text: String, font: UIFont = AdvisorPanel.subFont, color: UIColor = .secondaryLabel, to parent: UIView, x: CGFloat, y: inout CGFloat, width: CGFloat, gap: CGFloat = 8.0) {
            if text.isEmpty {
                return
            }
            let label = UILabel()
            label.numberOfLines = 0
            label.font = font
            label.textColor = color
            label.text = text
            let h = self.height(text, font, width)
            label.frame = CGRect(x: x, y: y, width: width, height: h)
            parent.addSubview(label)
            y += h + gap
        }

        private func addSection(_ title: String, _ text: String, y: inout CGFloat, width: CGFloat) {
            if text.isEmpty {
                return
            }
            let inset = AdvisorPanel.inset
            self.addLabel(title, to: self.content, x: inset, y: &y, width: width - inset * 2.0, gap: 3.0)
            self.addLabel(text, font: AdvisorPanel.textFont, color: .label, to: self.content, x: inset, y: &y, width: width - inset * 2.0)
        }

        /// A row of text buttons, wrapped to the width.
        private func addLinks(_ links: [Link], to parent: UIView, x: CGFloat, y: inout CGFloat, width: CGFloat) {
            if links.isEmpty {
                return
            }
            let rowHeight: CGFloat = 32.0
            var left = x
            var top = y
            for link in links {
                let button = UIButton(type: .system)
                button.setTitle(link.title, for: .normal)
                button.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
                let action = link.action
                button.addAction(UIAction { [weak button] _ in
                    if let button {
                        action(button)
                    }
                }, for: .touchUpInside)
                button.sizeToFit()
                let w = button.bounds.width
                if left > x && left + w > x + width {
                    left = x
                    top += rowHeight
                }
                button.frame = CGRect(x: left, y: top, width: w, height: rowHeight)
                parent.addSubview(button)
                left += w + 18.0
            }
            y = top + rowHeight
        }

        private func bullets(_ rows: [String]) -> String {
            return rows.map { "• " + $0 }.joined(separator: "\n")
        }

        private func labeled(_ label: String, _ text: String) -> String {
            return text.isEmpty ? "" : label + text
        }

        private func rows(_ rows: [String]) -> String {
            return rows.filter { !$0.isEmpty }.joined(separator: "\n")
        }

        // MARK: Replies

        private func send(_ text: String) {
            guard let host = self.host, self.sameChat, host.isComposingNewMessage else {
                return
            }
            // My own tap on this one reply sends it, through the chat's own send path.
            self.disposable?.dispose()
            host.send(text, schedule: false)
            host.hidePanel(self)
        }

        private func fill(_ text: String) {
            guard let host = self.host, self.sameChat else {
                return
            }
            // Fills the field (undo restores my text), never sends.
            host.setText(text, undoable: !self.picked)
            self.picked = true
            self.undoButton.isHidden = false
            self.renderLater()
        }

        private func addReply(_ index: Int, y: inout CGFloat, width: CGFloat) {
            let reply = self.advice.replies[index]
            let inset = AdvisorPanel.inset
            let padding: CGFloat = 10.0
            let card = UIView()
            card.backgroundColor = .tertiarySystemFill
            card.layer.cornerRadius = 10.0
            let cardWidth = width - inset * 2.0
            let innerWidth = cardWidth - padding * 2.0
            var top = padding

            let pick = (index == 0 && self.advice.replies.count > 1) ? LuckgramStrings.pick("首选", "First choice") : ""
            let caption = (pick.isEmpty || reply.tag.isEmpty) ? pick + reply.tag : pick + " · " + reply.tag
            self.addLabel(caption, to: card, x: padding, y: &top, width: innerWidth, gap: 4.0)
            self.addLabel(reply.text, font: AdvisorPanel.textFont, color: .label, to: card, x: padding, y: &top, width: innerWidth, gap: 2.0)

            let details = self.rows([
                self.labeled(LuckgramStrings.pick("时机：", "When: "), reply.when),
                self.labeled(LuckgramStrings.pick("代价：", "Cost: "), reply.cost),
                self.labeled(LuckgramStrings.pick("后续：", "Then: "), reply.next)
            ])
            let shown = self.more.contains(index)
            let text = reply.text
            var links: [Link] = []
            // Not while the field edits an old message or holds a recording: the chat's send
            // would save that instead.
            if self.host?.isComposingNewMessage == true {
                links.append(Link(title: LuckgramStrings.pick("发送", "Send"), action: { [weak self] _ in
                    self?.send(text)
                }))
            }
            links.append(Link(title: LuckgramStrings.pick("填入输入框", "Use this"), action: { [weak self] _ in
                self?.fill(text)
            }))
            links.append(Link(title: LuckgramStrings.pick("复制", "Copy"), action: { button in
                UIPasteboard.general.string = text
                button.setTitle(LuckgramStrings.pick("已复制", "Copied"), for: .normal)
            }))
            if !details.isEmpty {
                links.append(Link(title: shown ? LuckgramStrings.pick("收起", "Less") : LuckgramStrings.pick("时机与后续", "When and then"), action: { [weak self] _ in
                    guard let self else {
                        return
                    }
                    if self.more.remove(index) == nil {
                        self.more.insert(index)
                    }
                    self.renderLater()
                }))
            }
            self.addLinks(links, to: card, x: padding, y: &top, width: innerWidth)
            if shown {
                top += 2.0
                self.addLabel(details, to: card, x: padding, y: &top, width: innerWidth, gap: 0.0)
                top += padding
            } else {
                top += 2.0
            }
            card.frame = CGRect(x: inset, y: y, width: cardWidth, height: top)
            self.content.addSubview(card)
            y += top + 8.0
        }

        // MARK: Pages

        private func referenceNames(_ paths: [String]) -> String {
            return paths.map { path -> String in
                var name = path.components(separatedBy: "/").last ?? path
                if name.hasSuffix(".md") {
                    name = String(name.dropLast(3))
                }
                return name
            }.joined(separator: LuckgramStrings.pick("、", ", "))
        }

        /// The skill's one sentence of consent, before anything is kept.
        private func addConsent(y: inout CGFloat, width: CGFloat) {
            let inset = AdvisorPanel.inset
            self.addLabel(LuckgramStrings.pick(
                "是否允许狗头军师在本机保存精简关系档案？同意后会自动更新，每次提示变更，可随时查看、撤销或删除。",
                "Let the advisor keep a short relationship profile on this device? It updates itself, tells you each change, and you can see, undo or delete it at any time."
            ), to: self.content, x: inset, y: &y, width: width - inset * 2.0, gap: 0.0)
            self.addLinks([
                Link(title: LuckgramStrings.pick("允许", "Allow"), action: { [weak self] _ in
                    self?.allowKeeping()
                    self?.renderLater()
                }),
                Link(title: LuckgramStrings.pick("不用", "No"), action: { [weak self] _ in
                    self?.declined = true
                    self?.renderLater()
                })
            ], to: self.content, x: inset, y: &y, width: width - inset * 2.0)
            y += 4.0
        }

        private func renderAdvice(y: inout CGFloat, width: CGFloat) {
            let inset = AdvisorPanel.inset
            let inner = width - inset * 2.0
            let advice = self.advice
            let ready = !self.busy && !advice.isEmpty
            let memoryOn = LuckgramAIAdvisor.isMemoryEnabled

            self.addLabel(self.status, font: UIFont.systemFont(ofSize: 14.0), to: self.content, x: inset, y: &y, width: inner)
            if ready && self.me.isEmpty && self.portrait.mine.isEmpty {
                self.addLabel(LuckgramStrings.pick(
                    "还没有建档，军师先按聊天判断。点上面「画像」补充你和对方的情况会更准。",
                    "No profile yet: this goes by the chat alone. \"Profile\" above makes it better."
                ), to: self.content, x: inset, y: &y, width: inner)
            }
            self.addLabel(advice.alert, font: UIFont.systemFont(ofSize: 15.0, weight: .semibold), color: .systemRed, to: self.content, x: inset, y: &y, width: inner)
            // The skill's five steps, in its order.
            self.addSection(LuckgramStrings.pick("一、情绪落地", "1. Feelings first"), advice.feeling, y: &y, width: width)
            self.addSection(LuckgramStrings.pick("二、事实拆分 · 已知事实", "2. Facts"), self.bullets(advice.facts), y: &y, width: width)
            self.addSection(LuckgramStrings.pick("合理推测", "Guesses"), self.bullets(advice.guesses), y: &y, width: width)
            self.addSection(LuckgramStrings.pick("关键未知", "Still unknown"), self.bullets(advice.unknowns), y: &y, width: width)
            self.addSection(LuckgramStrings.pick("三、利益判断", "3. What serves you"), advice.judgment, y: &y, width: width)
            self.addSection(LuckgramStrings.pick("四、明确建议", "4. The advice"), self.rows([advice.pick, self.bullets(advice.reasons)]), y: &y, width: width)
            for index in advice.replies.indices {
                self.addReply(index, y: &y, width: width)
            }
            if ready && advice.replies.isEmpty && !advice.pick.isEmpty {
                self.addLabel(LuckgramStrings.pick("这一轮没有建议发的话。", "Nothing to send this round."), to: self.content, x: inset, y: &y, width: inner)
            }
            self.addSection(LuckgramStrings.pick("五、行动收束", "5. What now"), self.rows([
                self.labeled(LuckgramStrings.pick("现在做：", "Now: "), advice.action),
                self.labeled(LuckgramStrings.pick("观察与停止：", "Watch and stop: "), advice.window),
                self.labeled(LuckgramStrings.pick("回来告诉我：", "Come back with: "), advice.signal)
            ]), y: &y, width: width)
            if !advice.questions.isEmpty {
                self.addSection(LuckgramStrings.pick("军师想问你", "The advisor asks"), self.bullets(advice.questions), y: &y, width: width)
                self.addLabel(LuckgramStrings.pick(
                    "在「画像」里补充，或把回答写在输入框里再点「重新分析」。",
                    "Answer in \"Profile\", or write it in the field and analyse again."
                ), to: self.content, x: inset, y: &y, width: inner)
            }
            if !ready {
                return
            }
            if self.updated && self.portrait.canUndo {
                self.addLabel(LuckgramStrings.pick("画像更新：", "Profile updated: ")
                    + (self.portrait.change.isEmpty ? LuckgramStrings.pick("已按这次分析补充", "from this analysis") : self.portrait.change)
                    + (memoryOn ? "" : LuckgramStrings.pick("（未保存）", " (not kept)")), to: self.content, x: inset, y: &y, width: inner, gap: 0.0)
                self.addLinks([
                    Link(title: LuckgramStrings.pick("撤销这次更新", "Undo this update"), action: { [weak self] _ in
                        guard let self else {
                            return
                        }
                        self.updated = false
                        Logic.undoLearn(&self.portrait)
                        self.persist()
                        self.renderLater()
                    }),
                    Link(title: LuckgramStrings.pick("看画像", "See the profile"), action: { [weak self] _ in
                        DispatchQueue.main.async {
                            self?.showPage(.portrait)
                        }
                    })
                ], to: self.content, x: inset, y: &y, width: inner)
                y += 4.0
            }
            if !memoryOn && !self.declined && !self.portrait.isEmpty {
                self.addConsent(y: &y, width: width)
            }
            if !self.references.isEmpty {
                self.addLabel(LuckgramStrings.pick("本次参考：", "References: ") + self.referenceNames(self.references), to: self.content, x: inset, y: &y, width: inner)
            }
        }

        /// What is typed on the portrait page goes into the panel's state.
        private func takeFields() {
            self.me = self.aboutMeView.text ?? ""
            self.portrait.mine = Logic.cleanProfile(self.aboutThemView.text ?? "")
        }

        private func renderPortrait(y: inout CGFloat, width: CGFloat) {
            let inset = AdvisorPanel.inset
            let inner = width - inset * 2.0
            let hint = LuckgramStrings.pick("不知道可留空，也可以直接讲故事。", "Leave blank what you don't know, or just tell the story.")
            let fields: [(String, UITextView)] = [
                (LuckgramStrings.pick(
                    "你（每个聊天共用）：MBTI / 主观综合评分 0–100 / 主要优势和短板。",
                    "You (shared by every chat): MBTI / your own overall score 0–100 / strengths and weak points. "
                ), self.aboutMeView),
                (LuckgramStrings.pick(
                    "对方和这段关系（只属于这个聊天）：称呼 / MBTI / 主观综合评分 0–100 / 当前关系；怎么认识、发展多久、最近三件关键事件；你的目标（推进、确认、修复、比较选择还是退出）。",
                    "Them and the two of you (this chat only): name / MBTI / your own overall score 0–100 / where you stand; how you met, how long, the last three key events; your goal. "
                ), self.aboutThemView)
            ]
            for (caption, view) in fields {
                self.addLabel(caption + hint, to: self.content, x: inset, y: &y, width: inner, gap: 4.0)
                view.isHidden = false
                view.frame = CGRect(x: inset, y: y, width: inner, height: AdvisorPanel.profileFieldHeight)
                y += AdvisorPanel.profileFieldHeight + 10.0
            }

            let learned = Logic.learnedText(self.portrait.learned)
            self.addSection(
                LuckgramStrings.pick("军师学到的（每次分析后自动补充和修正）", "What the advisor learned (updated after every analysis)"),
                learned.isEmpty ? LuckgramStrings.pick("还没有，分析一次就会开始记。", "Nothing yet.") : learned,
                y: &y, width: width
            )
            var links: [Link] = [
                Link(title: LuckgramStrings.pick("保存并重新分析", "Save and analyse"), action: { [weak self] _ in
                    guard let self else {
                        return
                    }
                    self.takeFields()
                    self.persist()
                    DispatchQueue.main.async { [weak self] in
                        self?.generate()
                    }
                }),
                Link(title: LuckgramStrings.pick("返回", "Back"), action: { [weak self] _ in
                    DispatchQueue.main.async {
                        self?.showPage(.advice)
                    }
                })
            ]
            if !learned.isEmpty {
                links.append(Link(title: LuckgramStrings.pick("清空学到的", "Clear what was learned"), action: { [weak self] _ in
                    guard let self else {
                        return
                    }
                    self.takeFields()
                    self.portrait.learned = Logic.Learned()
                    self.portrait.before = Logic.Learned()
                    self.portrait.canUndo = false
                    self.portrait.change = ""
                    self.updated = false
                    self.persist()
                    self.renderLater()
                }))
            }
            links.append(Link(title: LuckgramStrings.pick("开源许可", "Licence"), action: { [weak self] _ in
                DispatchQueue.main.async {
                    self?.showPage(.license)
                }
            }))
            self.addLinks(links, to: self.content, x: inset, y: &y, width: inner)
            if !LuckgramAIAdvisor.isMemoryEnabled {
                y += 4.0
                self.addLabel(LuckgramStrings.pick(
                    "还没有允许保存：这些内容只在这一次面板里有效，关掉就没有了。",
                    "Not allowed to keep yet: this lasts only while the panel is open."
                ), to: self.content, x: inset, y: &y, width: inner, gap: 0.0)
                self.addLinks([
                    Link(title: LuckgramStrings.pick("允许在本机保存", "Allow keeping it here"), action: { [weak self] _ in
                        guard let self else {
                            return
                        }
                        self.takeFields()
                        self.allowKeeping()
                        self.renderLater()
                    })
                ], to: self.content, x: inset, y: &y, width: inner)
            }
        }

        /// The skill's copyright and permission notice, as MIT asks.
        private func renderLicense(y: inout CGFloat, width: CGFloat) {
            let inset = AdvisorPanel.inset
            let inner = width - inset * 2.0
            self.addLabel("goutoujunshi · https://github.com/shengjidaguai-china/goutoujunshi", to: self.content, x: inset, y: &y, width: inner)
            self.addLabel(LuckgramAIAdvisorSkill.license, to: self.content, x: inset, y: &y, width: inner, gap: 0.0)
            self.addLinks([
                Link(title: LuckgramStrings.pick("返回", "Back"), action: { [weak self] _ in
                    DispatchQueue.main.async {
                        self?.showPage(.portrait)
                    }
                })
            ], to: self.content, x: inset, y: &y, width: inner)
        }

        private func render() {
            guard let host = self.host else {
                return
            }
            let width = max(200.0, (self.superview?.bounds.width ?? UIScreen.main.bounds.width - 16.0))
            let headerHeight = AdvisorPanel.headerHeight
            self.titleLabel.frame = CGRect(x: AdvisorPanel.inset, y: 0.0, width: 110.0, height: headerHeight)
            self.closeButton.frame = CGRect(x: width - 40.0, y: 0.0, width: 40.0, height: headerHeight)
            let onAdvice = self.page == .advice
            self.againButton.isHidden = !onAdvice
            self.againButton.isEnabled = !self.busy && self.peerId != host.context.account.peerId
            self.profileButton.isHidden = !onAdvice || self.busy
            self.undoButton.isHidden = !onAdvice || !self.picked
            var right = self.closeButton.frame.minX
            for button in [self.profileButton, self.againButton, self.undoButton] where !button.isHidden {
                button.sizeToFit()
                right -= button.bounds.width + 12.0
                button.frame = CGRect(x: right, y: 0.0, width: button.bounds.width, height: headerHeight)
            }

            // The two fields stay (they may hold the keyboard); everything else is built again.
            for view in self.content.subviews where view !== self.aboutMeView && view !== self.aboutThemView {
                view.removeFromSuperview()
            }
            self.aboutMeView.isHidden = true
            self.aboutThemView.isHidden = true
            var y: CGFloat = 0.0
            switch self.page {
            case .advice:
                self.renderAdvice(y: &y, width: width)
            case .portrait:
                self.renderPortrait(y: &y, width: width)
            case .license:
                self.renderLicense(y: &y, width: width)
            }
            y += 4.0

            let bodyHeight = min(y, AdvisorPanel.maxBodyHeight)
            self.scrollView.frame = CGRect(x: 0.0, y: headerHeight, width: width, height: bodyHeight)
            self.content.frame = CGRect(x: 0.0, y: 0.0, width: width, height: y)
            self.scrollView.contentSize = CGSize(width: width, height: y)
            self.laidOutWidth = width
            host.showPanel(self, height: headerHeight + bodyHeight + 6.0)
        }
    }
}
