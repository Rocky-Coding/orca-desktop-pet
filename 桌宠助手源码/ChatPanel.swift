import AppKit

private final class PetConversationWindow: NSPanel {
    var dismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { dismiss?() }

    // LSUIElement agents have no standard Edit menu to handle these shortcuts.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() {
            if flags == .command && key == "w" { dismiss?(); return true }
            if let text = firstResponder as? NSTextView, !text.hasMarkedText() {
                if flags == .command {
                    switch key {
                    case "a": text.selectAll(nil)
                    case "c": text.copy(nil)
                    case "x" where text.isEditable: text.cut(nil)
                    case "v" where text.isEditable: text.pasteAsPlainText(nil)
                    case "z" where text.isEditable: text.undoManager?.undo()
                    default: return super.performKeyEquivalent(with: event)
                    }
                    return true
                }
                if flags == [.command, .shift], key == "z", text.isEditable {
                    text.undoManager?.redo()
                    return true
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            dismiss?()
            return
        }
        super.sendEvent(event)
    }
}

private final class PetDraftEditor: NSTextView {
    var send: (() -> Void)?
    // A candidate click can arrive from the input method after AppKit has
    // already committed the marked text. Compare event times, not locations.
    private(set) var lastCompositionEnd: TimeInterval = 0
    override func unmarkText() {
        if hasMarkedText() { lastCompositionEnd = ProcessInfo.processInfo.systemUptime }
        super.unmarkText()
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if hasMarkedText() { lastCompositionEnd = ProcessInfo.processInfo.systemUptime }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func keyDown(with event: NSEvent) {
        let enter = event.keyCode == 36 || event.keyCode == 76
        // Let the input method finish candidate selection before handling Return.
        guard enter, !hasMarkedText() else { super.keyDown(with: event); return }
        if !event.modifierFlags.intersection([.shift, .option, .control]).isEmpty {
            insertNewline(nil)
        } else if !event.isARepeat {
            send?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !hasMarkedText() {
            ("输入消息…" as NSString).draw(at: textContainerOrigin, withAttributes: [
                .font: font ?? NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.placeholderTextColor
            ])
        }
    }
}

/// Scoped to one showing of the composer. Mouse presses only, with no event
/// tap, keyboard monitoring, hit testing of other applications or event log.
private final class PetPressMonitor {
    static let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    private var tokens: [Any] = []

    init(onPress: @escaping (NSWindow?, TimeInterval) -> Void) {
        if let local = NSEvent.addLocalMonitorForEvents(matching: Self.mask, handler: { event in
            onPress(event.window, event.timestamp)
            return event
        }) { tokens.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: Self.mask, handler: { event in
            onPress(nil, event.timestamp)
        }) { tokens.append(global) }
    }

    deinit { tokens.forEach { NSEvent.removeMonitor($0) } }
}

private final class PetChatSurface: NSView {
    override var isFlipped: Bool { true }
    var onLayout: (() -> Void)?
    override func layout() { super.layout(); onLayout?() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor(white: dark ? 0.145 : 0.971, alpha: 1).setFill()
        body.fill()
        NSColor.separatorColor.setStroke()
        body.stroke()
        let field = NSBezierPath(roundedRect:
            NSRect(x: 9.5, y: 41.5, width: bounds.width - 19, height: max(0, bounds.height - 51)),
            xRadius: 12, yRadius: 12)
        NSColor(white: dark ? 0.105 : 1, alpha: 1).setFill()
        field.fill()
        NSColor.separatorColor.setStroke()
        field.lineWidth = 0.5
        field.stroke()
    }
}

/// Only display choices actually supplied for this Bot. IDs stay in memory.
struct ComposerContext {
    typealias Option = (id: String, title: String)
    var chatID: String? = nil
    var chats: [Option] = []
    var modelID: String? = nil
    var models: [Option] = []
    var effortID: String? = nil
    var efforts: [Option] = []
    var busy = false
    var canCreate = false
    var canChangeModel = false
    var canChangeEffort = false
    var currentTitle = ""
    var hint = ""
}

/// A compact button with a fixed trailing chevron, including for long names.
private final class PetMenuButton: NSButton {
    private var attributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        p.alignment = .center
        return [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor,
                .paragraphStyle: p]
    }

    var desiredWidth: CGFloat { ceil((title as NSString).size(withAttributes: attributes).width) + 29 }

    override func draw(_ dirtyRect: NSRect) {
        let shade: CGFloat = isHighlighted ? 0.15 : 0.065
        NSColor.labelColor.withAlphaComponent(shade).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 7, yRadius: 7).fill()
        let style = attributes
        let h = ceil((title as NSString).size(withAttributes: style).height)
        (title as NSString).draw(in: NSRect(x: 7, y: (bounds.midY - h / 2).rounded(),
                                          width: max(0, bounds.width - 27), height: h), withAttributes: style)
        let x = bounds.maxX - 11, y = bounds.midY, k: CGFloat = isFlipped ? 1 : -1
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: x - 2.5, y: y - k))
        arrow.line(to: NSPoint(x: x, y: y + 1.5 * k))
        arrow.line(to: NSPoint(x: x + 2.5, y: y - k))
        arrow.lineWidth = 1.2
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        (isEnabled ? NSColor.secondaryLabelColor : .disabledControlTextColor).setStroke()
        arrow.stroke()
    }
}

/// Desktop keeps a separate panel and private in-memory draft per conversation.
/// Viewing the composer does not read or acknowledge the conversation.
final class ChatPanel: NSObject, NSTextViewDelegate {
    var onSend: ((String) -> Void)?
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    var onListening: ((Bool) -> Void)?
    var onSelectChat: ((String) -> Void)?
    var onNewChat: (() -> Void)?
    var onRefreshChats: (() -> Void)?
    var onSelectModel: ((String) -> Void)?
    var onSelectEffort: ((String) -> Void)?
    var canSwitchContext: Bool {
        !context.busy && !confirming && sentDraft == nil && voice.phase == .idle && !authorizing && !editor.hasMarkedText()
    }
    var isVisible: Bool { window.isVisible }
    var hasPendingInput: Bool {
        sentDraft != nil || voice.phase != .idle || editor.hasMarkedText() || !editor.string.isEmpty
    }

    private let window = PetConversationWindow(contentRect: NSRect(x: 0, y: 0, width: 312, height: 128),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let surface = PetChatSurface(frame: NSRect(x: 0, y: 0, width: 312, height: 128))
    private let portrait = NSButton(), title = NSButton(), jump = NSButton(), close = NSButton()
    private let statusLine = NSTextField(labelWithString: "正在连接")
    private let note = NSTextField(labelWithString: "")
    private let chatButton = PetMenuButton(), modelButton = PetMenuButton(), effortButton = PetMenuButton()
    private let microphone = NSButton(), submit = NSButton()
    private var context = ComposerContext()
    private var boundChatID: String?
    private var confirming = false
    private let editor = PetDraftEditor(frame: NSRect(x: 0, y: 0, width: 270, height: 38))
    private let composer = NSScrollView()
    private let voice = LocalVoiceInput()
    private var available = false
    private var detail = ""
    private var status = "正在连接"
    private var sentDraft: String?
    private var speechBase: (String, NSRange)?
    private var listening = false
    private var feedback: String?
    private var failed = false
    private var clearFeedback: DispatchWorkItem?
    private var pressMonitor: PetPressMonitor?
    private var trackingMenus = 0
    private var ignorePressThrough: TimeInterval = 0
    private var authorizing = false

    override init() {
        super.init()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.dismiss = { [weak self] in self?.dismiss() }
        window.contentView = surface
        configureViews()
        surface.onLayout = { [weak self] in self?.layout() }
        layout()
        editor.delegate = self
        editor.send = { [weak self] in self?.sendDraft() }
        voice.changed = { [weak self] phase, message in self?.voiceChanged(phase, message) }
        voice.transcribed = { [weak self] text in self?.transcribe(text) }
        refreshControls()
    }

    private func configureViews() {
        func button(_ view: NSButton, _ symbol: String?, _ label: String, _ action: Selector,
                    size: CGFloat = 13) {
            view.title = ""
            view.isBordered = false
            view.bezelStyle = .regularSquare
            view.setButtonType(.momentaryChange)
            view.focusRingType = .none
            view.imageScaling = .scaleProportionallyDown
            view.imagePosition = .imageOnly
            view.contentTintColor = .secondaryLabelColor
            view.target = self
            view.action = action
            view.toolTip = label
            view.setAccessibilityLabel(label)
            if let symbol { setSymbol(view, symbol, size, label) }
            surface.addSubview(view)
        }
        button(portrait, nil, "在 Orca 中打开对话", #selector(openOrca))
        portrait.contentTintColor = nil
        portrait.imageScaling = .scaleProportionallyUpOrDown
        button(title, nil, "在 Orca 中打开对话", #selector(openOrca))
        title.imagePosition = .noImage
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.alignment = .left
        title.lineBreakMode = .byTruncatingTail
        title.contentTintColor = .labelColor
        button(jump, "arrow.up.right.square", "在 Orca 中打开对话", #selector(openOrca), size: 14)
        button(close, "xmark", "收起（Esc）", #selector(dismiss), size: 12)
        for (control, label) in [(chatButton, "切换对话"), (modelButton, "默认模型"), (effortButton, "默认思考强度")] {
            button(control, nil, label, #selector(showMenu(_:)))
            control.imagePosition = .noImage
            control.setAccessibilityRole(.popUpButton)
        }
        refreshMenus()
        button(microphone, "mic", "开始本机中文听写", #selector(toggleVoice), size: 16)
        button(submit, "arrow.up.circle.fill", "发送（回车发送，⇧ 回车换行）", #selector(sendDraft), size: 23)
        submit.contentTintColor = .controlAccentColor
        for label in [statusLine, note] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            surface.addSubview(label)
        }
        configureText(editor, composer)
        editor.setAccessibilityLabel("消息输入框")
    }

    private func setSymbol(_ button: NSButton, _ symbol: String, _ size: CGFloat, _ label: String) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(config)
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    private func configureText(_ text: NSTextView, _ scroll: NSScrollView) {
        scroll.frame = text.bounds
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        text.drawsBackground = false
        text.isRichText = false
        text.isEditable = true
        text.isSelectable = true
        text.allowsUndo = true
        text.font = .systemFont(ofSize: 13)
        text.textColor = .labelColor
        text.insertionPointColor = .controlAccentColor
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.minSize = .zero
        text.maxSize = NSSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 0, height: 2)
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.containerSize = NSSize(width: text.bounds.width, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        surface.addSubview(scroll)
    }

    private func layout() {
        let w = surface.bounds.width, h = surface.bounds.height
        let nameWidth = min(100, ceil(title.intrinsicContentSize.width) + 2)
        portrait.frame = NSRect(x: 12, y: 6, width: 30, height: 30)
        title.frame = NSRect(x: 48, y: 9, width: nameWidth, height: 24)
        let start = title.frame.maxX + 4
        let chatWidth = min(max(67, chatButton.desiredWidth), max(67, w - start - 131))
        chatButton.frame = NSRect(x: w - 70 - chatWidth, y: 9, width: chatWidth, height: 24)
        statusLine.frame = NSRect(x: start, y: 14, width: max(0, chatButton.frame.minX - start - 2), height: 16)
        jump.frame = NSRect(x: w - 67, y: 7, width: 28, height: 28)
        close.frame = NSRect(x: w - 38, y: 7, width: 28, height: 28)
        composer.frame = NSRect(x: 21, y: 45, width: w - 42, height: h - 90)
        let effortWidth = min(85, max(56, effortButton.desiredWidth))
        let modelWidth = min(max(60, modelButton.desiredWidth), max(60, w - 105 - effortWidth))
        modelButton.frame = NSRect(x: 18, y: h - 40, width: modelWidth, height: 24)
        effortButton.frame = NSRect(x: modelButton.frame.maxX + 6, y: h - 40, width: effortWidth, height: 24)
        note.frame = NSRect(x: 19, y: h - 35, width: w - 104, height: 17)
        microphone.frame = NSRect(x: w - 80, y: h - 43, width: 30, height: 30)
        submit.frame = NSRect(x: w - 47, y: h - 44, width: 32, height: 32)
    }

    private func identity(name: String, avatar: NSImage?) {
        title.title = name
        title.setAccessibilityLabel("在 Orca 中打开 " + name)
        portrait.image = avatar
        window.title = name
        surface.needsLayout = true
    }

    func show(name: String, avatar: NSImage?, anchor: NSRect) {
        identity(name: name, avatar: avatar)
        reposition(anchor: anchor)
        window.makeKeyAndOrderFront(nil)
        if editor.isEditable { window.makeFirstResponder(editor) }
        guard isVisible, pressMonitor == nil else { return }
        ignorePressThrough = ProcessInfo.processInfo.systemUptime
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuChanged(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuChanged(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
        pressMonitor = PetPressMonitor { [weak self] target, timestamp in
            guard let self, self.isVisible, self.pressMonitor != nil else { return }
            self.mousePressed(in: target, at: timestamp)
        }
    }

    @objc private func menuChanged(_ notification: Notification) {
        if notification.name == NSMenu.didBeginTrackingNotification { trackingMenus += 1; return }
        trackingMenus = max(0, trackingMenus - 1)
        ignorePressThrough = ProcessInfo.processInfo.systemUptime
    }

    private func mousePressed(in target: NSWindow?, at timestamp: TimeInterval) {
        guard timestamp > max(ignorePressThrough, editor.lastCompositionEnd),
              !editor.hasMarkedText(), !authorizing, !confirming, trackingMenus == 0 else { return }
        // Desktop handles the pet gestures (delayed toggle, double click,
        // switching and drag). Dismissing here would reopen it on mouseUp.
        if let target {
            guard target !== window, target.parent !== window, target.sheetParent !== window,
                  target.identifier?.rawValue.hasPrefix("desktop.") != true else { return }
        }
        dismiss()
    }

    static func panelFrame(anchor: NSRect, visible: NSRect, height: CGFloat = 128) -> NSRect {
        let area = visible.insetBy(dx: 7, dy: 7)
        let w = min(312, area.width), h = min(height, area.height), gap: CGFloat = 14
        let left = anchor.minX - w - gap, right = anchor.maxX + gap
        var x = anchor.midX - w / 2, y = anchor.maxY + gap
        // Above the pet keeps its neighbours in the bottom row clickable.
        if y + h > area.maxY {
            if anchor.minY - gap - h >= area.minY {
                y = anchor.minY - gap - h
            } else {
                y = anchor.midY - h / 2
                x = anchor.midX <= area.midX ? right : left
            }
        }
        x = max(area.minX, min(x.rounded(), area.maxX - w))
        y = max(area.minY, min(y.rounded(), area.maxY - h))
        return NSRect(x: x, y: y, width: w, height: h)
    }

    func reposition(anchor: NSRect) {
        let center = NSPoint(x: anchor.midX, y: anchor.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main else { return }
        let frame = Self.panelFrame(anchor: anchor, visible: screen.visibleFrame)
        if frame != window.frame {
            window.setFrame(frame, display: true)
            surface.needsDisplay = true
        }
    }

    func update(status: String, detail: String, canSend: Bool) {
        self.status = status
        self.detail = detail
        available = canSend
        refreshControls()
    }

    func updateContext(_ info: ComposerContext) {
        if let id = info.chatID, !id.isEmpty {
            guard boundChatID == nil || boundChatID == id else {
                // A late refresh from a different conversation cannot move
                // this draft or its in-flight receipt to another destination.
                context.busy = true
                setFeedback("对话已更换，请重新打开输入框", failed: true)
                refreshControls()
                return
            }
            boundChatID = id
        }
        context = info
        refreshMenus()
        refreshControls()
    }

    func contextFeedback(_ message: String, failed: Bool = false) {
        setFeedback(message, failed: failed, temporary: true)
        refreshControls()
    }

    func confirmContextChange(_ text: String) -> Bool {
        guard isVisible, canSwitchContext, let id = boundChatID, context.chatID == id,
              !presentable(text).isEmpty else { return false }
        let before = context
        confirming = true
        refreshControls()
        defer {
            confirming = false
            ignorePressThrough = ProcessInfo.processInfo.systemUptime
            refreshControls()
        }
        let alert = NSAlert()
        alert.messageText = "更改这个 Bot 的默认设置？"
        alert.informativeText = text
        let apply = alert.addButton(withTitle: "确认更改")
        let cancel = alert.addButton(withTitle: "取消")
        let panel = alert.window
        panel.level = .modalPanel
        apply.keyEquivalent = ""
        cancel.keyEquivalent = "\u{1b}"
        panel.defaultButtonCell = cancel.cell as? NSButtonCell
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        return isVisible && !context.busy && context.chatID == id &&
            before.modelID == context.modelID && before.effortID == context.effortID &&
            before.canChangeModel == context.canChangeModel && before.canChangeEffort == context.canChangeEffort
    }

    private func presentable(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func validChoices(_ raw: [ComposerContext.Option]) -> [ComposerContext.Option] {
        let counts = Dictionary(grouping: raw, by: { $0.id })
        return raw.compactMap { option in
            let title = presentable(option.title)
            guard !title.isEmpty, !option.id.isEmpty, counts[option.id]?.count == 1 else { return nil }
            return (option.id, title)
        }
    }

    private var conversationChoices: [ComposerContext.Option] {
        let options = validChoices(context.chats)
        // Several Orca conversations can share the same default title.
        // Keep the same visible distinction on the button and in its menu.
        let grouped = Dictionary(grouping: options, by: { $0.title })
        return options.enumerated().map { index, option in
            guard grouped[option.title]?.count != 1 else { return option }
            return (option.id, "\(index + 1) · \(option.title)")
        }
    }

    private func refreshMenus() {
        func label(_ choices: [ComposerContext.Option], _ selected: String?) -> String? {
            validChoices(choices).first { $0.id == selected }?.title
        }
        func configure(_ control: PetMenuButton, _ title: String, _ help: String) {
            control.title = title
            control.toolTip = help
            control.setAccessibilityLabel(help)
        }
        let chat = conversationChoices.first { $0.id == context.chatID }?.title ?? (context.busy ? "载入中" : "对话")
        let model = label(context.models, context.modelID) ?? "默认模型"
        let effort = label(context.efforts, context.effortID)
        let level = effort.map { $0.contains("思考") ? $0 : "思考 " + $0 } ?? "思考强度"
        configure(chatButton, chat, "切换对话 · " + chat)
        configure(modelButton, model, "Bot 默认模型 · " + model)
        configure(effortButton, level, "Bot 默认思考强度 · " + (effort ?? "在 Orca 中查看"))
        surface.needsLayout = true
    }

    private enum MenuAction {
        case chat(String), model(String), effort(String), create, refresh, progress, open
    }

    private struct Selection {
        let action: MenuAction
        let chat: String?
        let model: String?
        let effort: String?
    }

    private func menu(for button: NSButton) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func row(_ title: String, _ action: MenuAction? = nil, checked: Bool = false,
                 icon: String? = nil, help: String? = nil) {
            let text = presentable(title)
            guard !text.isEmpty else { return }
            let shown = text.count > 42 ? String(text.prefix(41)) + "…" : text
            let item = menu.addItem(withTitle: shown, action: nil, keyEquivalent: "")
            item.toolTip = help ?? text
            if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
            if checked { item.state = .on }
            item.isEnabled = action != nil && canSwitchContext && !checked
            if let action {
                item.target = self
                item.action = #selector(selectRow(_:))
                item.representedObject = Selection(action: action, chat: context.chatID,
                                                   model: context.modelID, effort: context.effortID)
            }
        }
        if button === chatButton {
            let chats = conversationChoices
            if chats.isEmpty { row(context.busy ? "正在获取对话" : "暂无可切换的对话") }
            for chat in chats {
                row(chat.title, onSelectChat != nil ? .chat(chat.id) : nil, checked: chat.id == context.chatID)
            }
            menu.addItem(.separator())
            let newChatHelp = "点 Orca 聊天标签栏的「＋」，在该 Bot 的「支线聊天」下选择对应智能体。新建独立对话后，回到这里点「刷新对话」。"
            if onNewChat != nil {
                row(context.canCreate ? "新建对话" : "去 Orca 新建对话…", .create, icon: "plus",
                    help: context.canCreate ? nil : newChatHelp)
            } else if onOpen != nil {
                row("去 Orca 新建对话…", .open, icon: "arrow.up.right", help: newChatHelp)
            }
            if onRefreshChats != nil { row("刷新对话", .refresh, icon: "arrow.clockwise") }
            if editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                menu.addItem(.separator())
                row("填入进度询问", .progress, icon: "list.bullet")
            }
        } else {
            let model = button === modelButton
            let editable = model ? context.canChangeModel && onSelectModel != nil
                                 : context.canChangeEffort && onSelectEffort != nil
            let choices = validChoices(model ? context.models : context.efforts)
            let current = model ? context.modelID : context.effortID
            row(model ? "Bot 默认模型" : "Bot 默认思考强度")
            if !context.currentTitle.isEmpty {
                row(context.currentTitle.hasPrefix("当前对话") ? context.currentTitle : "当前对话 · " + context.currentTitle)
            }
            if !editable && !context.hint.isEmpty { row(context.hint) }
            for choice in choices where editable || current == choice.id {
                let action = model ? MenuAction.model(choice.id) : .effort(choice.id)
                row(choice.title, editable ? action : nil, checked: current == choice.id)
            }
            if onOpen != nil {
                menu.addItem(.separator())
                row("在 Orca 中调整当前对话…", .open, icon: "arrow.up.right")
            }
        }
        return menu
    }

    @objc private func showMenu(_ button: NSButton) {
        guard canSwitchContext else { return }
        let position = NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 2 : -2)
        menu(for: button).popUp(positioning: nil, at: position, in: button)
    }

    @objc private func selectRow(_ item: NSMenuItem) {
        guard item.isEnabled, canSwitchContext, let choice = item.representedObject as? Selection,
              choice.chat == context.chatID, choice.model == context.modelID, choice.effort == context.effortID else { return }
        switch choice.action {
        case .chat(let id):
            guard id != context.chatID, validChoices(context.chats).contains(where: { $0.id == id }) else { return }
            onSelectChat?(id)
        case .model(let id):
            guard context.canChangeModel, id != context.modelID,
                  validChoices(context.models).contains(where: { $0.id == id }) else { return }
            onSelectModel?(id)
        case .effort(let id):
            guard context.canChangeEffort, id != context.effortID,
                  validChoices(context.efforts).contains(where: { $0.id == id }) else { return }
            onSelectEffort?(id)
        case .create: onNewChat?()
        case .refresh: onRefreshChats?()
        case .progress: fillProgress()
        case .open: openOrca()
        }
    }

    private func setFeedback(_ value: String?, failed: Bool = false, temporary: Bool = false) {
        clearFeedback?.cancel()
        clearFeedback = nil
        self.failed = failed
        feedback = value?.isEmpty == false ? value : nil
        if feedback != nil && temporary {
            let clear = DispatchWorkItem { [weak self] in
                self?.feedback = nil
                self?.refreshControls()
            }
            clearFeedback = clear
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: clear)
        }
    }

    private func refreshControls() {
        let idle = voice.phase == .idle
        let blank = editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ready = canSwitchContext
        submit.isEnabled = ready && available && !blank && boundChatID != nil && context.chatID == boundChatID
        microphone.isEnabled = !context.busy && sentDraft == nil && voice.phase != .finishing && !editor.hasMarkedText()
        for button in [chatButton, modelButton, effortButton] { button.isEnabled = ready }
        let header: String
        if sentDraft != nil { header = "正在发送" }
        else if context.busy { header = "更新中" }
        else if !available { header = detail == "Orca 未运行" ? "未连接" : "正在连接" }
        else if !idle { header = voice.phase == .listening ? "正在听写" : "语音输入" }
        else if status == feedback { header = failed ? "发送未确认" : (status.contains("排队") ? "已排队" : "已接收") }
        else { header = status }
        let tint: NSColor
        switch header {
        case "空闲": tint = .systemGreen
        case "工作中", "正在发送", "正在听写", "有新回复": tint = .systemBlue
        case "等你回复", "需要处理", "发送未确认": tint = .systemOrange
        default: tint = .tertiaryLabelColor
        }
        let info = NSMutableAttributedString(string: "●", attributes: [
            .foregroundColor: tint, .font: NSFont.systemFont(ofSize: 8), .baselineOffset: 1
        ])
        info.append(NSAttributedString(string: "  " + header, attributes: [
            .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11)
        ]))
        statusLine.attributedStringValue = info
        statusLine.toolTip = detail.isEmpty ? header : header + " · " + detail
        let warning = !available && sentDraft == nil && !detail.isEmpty
        let message = feedback ?? (warning ? detail : "")
        note.isHidden = message.isEmpty
        if message.hasPrefix("回执未确认") {
            note.stringValue = "请先到 Orca 核对，避免重复发送"
        } else if message.hasPrefix("主对话已变更或不可用") {
            note.stringValue = "主对话已变更，请刷新后再发"
        } else {
            note.stringValue = message
        }
        note.toolTip = message
        note.textColor = failed ? .systemRed : .secondaryLabelColor
        modelButton.isHidden = !note.isHidden
        effortButton.isHidden = !note.isHidden
    }

    func textDidChange(_ notification: Notification) {
        if voice.phase == .idle { setFeedback(nil) }
        editor.needsDisplay = true
        refreshControls()
    }

    @objc private func sendDraft() {
        guard canSwitchContext, let onSend, available, let boundChatID, context.chatID == boundChatID else { return }
        let draft = editor.string
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        sentDraft = draft
        setFeedback(nil)
        refreshControls()
        onSend(draft)
    }

    func delivery(message: String, accepted: Bool) {
        // Never display a stray receipt on a newly opened conversation.
        guard let draft = sentDraft else { return }
        if accepted, editor.string == draft, !editor.hasMarkedText() {
            replaceDraft("")
        }
        sentDraft = nil
        setFeedback(message, failed: !accepted, temporary: accepted)
        refreshControls()
    }

    private func replaceDraft(_ text: String, caret: Int? = nil) {
        editor.undoManager?.removeAllActions(withTarget: editor)
        editor.string = text
        let cursor = NSRange(location: caret ?? (text as NSString).length, length: 0)
        editor.setSelectedRange(cursor)
        editor.scrollRangeToVisible(cursor)
        editor.needsDisplay = true
    }

    private func fillProgress() {
        guard canSwitchContext, editor.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        setFeedback(nil)
        replaceDraft("请简要汇报当前进度、遇到的卡点和下一步安排。")
        window.makeFirstResponder(editor)
        refreshControls()
    }

    @objc private func toggleVoice() {
        if voice.phase != .idle { voice.stop(); return }
        guard canSwitchContext else { return }
        speechBase = (editor.string, editor.selectedRange())
        voice.start()
    }

    private func voiceChanged(_ phase: LocalVoiceInput.Phase, _ message: String?) {
        if authorizing { ignorePressThrough = ProcessInfo.processInfo.systemUptime }
        authorizing = phase == .authorizing
        let idle = phase == .idle
        setFeedback(message, temporary: idle)
        editor.isEditable = idle
        if idle {
            speechBase = nil
            if isVisible { window.makeFirstResponder(editor) }
        }
        setSymbol(microphone, idle ? "mic" : "stop.circle.fill", idle ? 16 : 18,
                  idle ? "开始本机中文听写" : "停止听写")
        microphone.contentTintColor = idle ? .secondaryLabelColor : .systemRed
        refreshControls()
        let capture = phase == .listening
        if listening != capture {
            listening = capture
            onListening?(capture)
        }
    }

    private func transcribe(_ text: String) {
        guard let (original, range) = speechBase else { return }
        let updated = (original as NSString).replacingCharacters(in: range, with: text)
        replaceDraft(updated, caret: range.location + (text as NSString).length)
        refreshControls()
    }

    @objc private func openOrca() {
        voice.cancel()
        onOpen?()
    }

    @objc private func dismiss() {
        hide()
        onClose?()
    }

    func hide() {
        pressMonitor = nil
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
        center.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: nil)
        trackingMenus = 0
        window.orderOut(nil)
        voice.cancel()
    }

    #if TESTING
    var testWindow: NSPanel { window }
    var testChats: NSMenu { menu(for: chatButton) }
    var testModels: NSMenu { menu(for: modelButton) }
    var testEfforts: NSMenu { menu(for: effortButton) }
    func testChoose(_ item: NSMenuItem) { selectRow(item) }
    func testIdentity(name: String, avatar: NSImage?) { identity(name: name, avatar: avatar) }
    static var testPressMask: NSEvent.EventTypeMask { PetPressMonitor.mask }
    func testPress(in target: NSWindow?, at timestamp: TimeInterval = .greatestFiniteMagnitude) {
        mousePressed(in: target, at: timestamp)
    }
    func testMenuTracking(_ active: Bool) {
        menuChanged(Notification(name: active ? NSMenu.didBeginTrackingNotification : NSMenu.didEndTrackingNotification))
    }
    func testAuthorization(_ active: Bool) { voiceChanged(active ? .authorizing : .idle, nil) }
    #endif
}
