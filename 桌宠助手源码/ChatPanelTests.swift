#if TESTING
import AppKit

// Offscreen AppKit fixtures only. No live Bot, microphone, clipboard or message.
@main struct ChatPanelTests {
    private static var fixture: ComposerContext {
        ComposerContext(chatID: "a", chats: [("a", "主对话"), ("b", "计划讨论")],
                        modelID: "m1", models: [("m1", "GPT-6.3 Astra"), ("m2", "示例模型")],
                        effortID: "e1", efforts: [("e1", "中"), ("e2", "高")],
                        canChangeModel: true, canChangeEffort: true)
    }

    @MainActor static func main() throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        try checkComposition()
        checkOutsidePress()
        checkChoices()
        if CommandLine.arguments.contains("--preview") { try preview() }
    }

    @MainActor private static func checkComposition() throws {
        for screen in [NSRect(x: 0, y: 24, width: 1432, height: 902),
                       NSRect(x: -1522, y: -130, width: 1522, height: 1028),
                       NSRect(x: 0, y: 0, width: 520, height: 1000)] {
            for x in [screen.minX, screen.midX - 64, screen.maxX - 128] {
                for y in [screen.minY, screen.maxY - 128] {
                    let anchor = NSRect(x: x, y: y, width: 128, height: 128)
                    let frame = ChatPanel.panelFrame(anchor: anchor, visible: screen)
                    precondition(screen.contains(frame) && !frame.intersects(anchor) && frame.height == 128)
                    if y == screen.minY { precondition(frame.minY > anchor.maxY) }
                    if y == screen.maxY - 128 { precondition(frame.maxY < anchor.minY) }
                }
            }
        }

        let chat = ChatPanel(), other = ChatPanel()
        let root = chat.testWindow.contentView!
        let buttons = root.subviews.compactMap { $0 as? NSButton }
        let docs = root.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
        precondition(docs.count == 1 && docs[0].isEditable)
        let editor = docs[0]
        let submit = buttons.first { $0.toolTip?.hasPrefix("发送") == true }!
        chat.updateContext(fixture)
        let jump = buttons.filter { $0.toolTip?.contains("打开对话") == true }
        precondition(jump.count == 3 && !buttons.contains { $0.toolTip?.contains("复制") == true })
        let labels = root.subviews.compactMap { $0 as? NSTextField }
        func type(_ value: String) {
            editor.string = value
            editor.didChangeText()
        }
        func enter(_ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                            windowNumber: chat.testWindow.windowNumber, context: nil,
                            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeating, keyCode: 36)!
            editor.keyDown(with: event)
        }
        var messages: [String] = []
        var didDismiss = false, opens = 0
        chat.onSend = { messages.append($0) }
        chat.onOpen = { opens += 1 }
        chat.onClose = { didDismiss = true }
        chat.onListening = { _ in preconditionFailure("测试不应触发听写") }
        precondition(!chat.isVisible && !other.isVisible && !submit.isEnabled && !chat.hasPendingInput)
        chat.update(status:"空闲", detail:"Orca 主对话", canSend:true)
        for name in ["GPT","Gemini","Claude","DeepSeek"] {
            chat.testIdentity(name:name, avatar:nil)
            root.layoutSubtreeIfNeeded()
            precondition(root.bounds.size == NSSize(width:312,height:128))
            for view in root.subviews { precondition(root.bounds.contains(view.frame)) }
            let active = root.subviews.filter { !$0.isHidden }
            for (index, first) in active.enumerated() {
                for second in active.dropFirst(index + 1) {
                    precondition(!first.frame.intersects(second.frame), "overlapping controls \(Swift.type(of:first)) \(first.frame) \(Swift.type(of:second)) \(second.frame)")
                }
            }
        }
        for button in jump { button.performClick(nil) }
        precondition(opens == 3 && messages.isEmpty)
        chat.testChoose(chat.testChats.item(withTitle: "填入进度询问")!)
        precondition(messages.isEmpty && !editor.string.isEmpty && chat.testChats.item(withTitle: "填入进度询问") == nil)
        precondition(chat.hasPendingInput)
        type("  ")
        enter()
        precondition(!submit.isEnabled && messages.isEmpty)
        let original = "请发进度 🐉\n保留换行"
        type(original)
        chat.update(status: "工作中", detail: "Orca 主对话", canSend: true)
        precondition(submit.isEnabled && editor.string == original)
        editor.setSelectedRange(NSRange(location: 1, length: 3))
        chat.update(status: "有新回复", detail: "Orca 主对话", canSend: true)
        precondition(editor.selectedRange() == NSRange(location: 1, length: 3))
        chat.update(status: "离线", detail: "Orca 未运行", canSend: false)
        precondition(!submit.isEnabled && labels.contains { $0.stringValue == "Orca 未运行" })
        enter()
        precondition(messages.isEmpty)
        chat.update(status: "空闲", detail: "Orca 主对话", canSend: true)
        enter(repeating:true)
        precondition(messages.isEmpty)
        enter()
        precondition(!submit.isEnabled && editor.string == original && chat.hasPendingInput)
        submit.performClick(nil)
        enter()
        precondition(messages == [original])
        chat.delivery(message: "发送失败", accepted: false)
        precondition(editor.string == original && submit.isEnabled && labels.contains { $0.stringValue == "发送失败" })
        submit.performClick(nil)
        type("刚刚写下的新草稿")
        chat.hide()
        chat.delivery(message: "已接受", accepted: true)
        precondition(editor.string == "刚刚写下的新草稿" && !chat.isVisible && !didDismiss && chat.hasPendingInput)
        chat.update(status: "空闲", detail: "Orca 主对话", canSend: true)
        submit.performClick(nil)
        chat.delivery(message: "已排队", accepted: true)
        precondition(editor.string.isEmpty && !submit.isEnabled && !chat.isVisible && !chat.hasPendingInput)
        precondition(labels.contains { $0.stringValue == "已排队" })
        type("原有内容")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        enter(.shift)
        precondition(editor.string.contains("\n") && messages.count == 3)
        editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        precondition(editor.hasMarkedText())
        enter()
        precondition(messages.count == 3, "输入法选词不得发送")
        editor.unmarkText()
        let otherEditor = other.testWindow.contentView!.subviews.compactMap {
            ($0 as? NSScrollView)?.documentView as? NSTextView
        }.first { $0.isEditable }!
        precondition(otherEditor.string.isEmpty && !editor.string.isEmpty)
        chat.testWindow.cancelOperation(nil)
        precondition(didDismiss && !chat.isVisible && chat.hasPendingInput)
        print("纯输入小窗通过离线测试。覆盖多屏布局、三处跳转、输入法、换行、发送防重、离线、回执、草稿隔离和更新保护。")
    }

    // Drive only the post-monitor routing logic. All windows stay offscreen,
    // no monitor is registered, and no mouse or keyboard event is posted.
    @MainActor private static func checkOutsidePress() {
        precondition(ChatPanel.testPressMask == [.leftMouseDown, .rightMouseDown, .otherMouseDown])
        let chat = ChatPanel(), other = ChatPanel()
        func draft(_ panel: ChatPanel) -> NSTextView {
            panel.testWindow.contentView!.subviews.compactMap {
                ($0 as? NSScrollView)?.documentView as? NSTextView
            }.first!
        }
        let editor = draft(chat)
        var closes = 0
        chat.onClose = { closes += 1 }
        chat.onSend = { _ in preconditionFailure("收起不可发送") }
        chat.onOpen = { preconditionFailure("收起不可跳转") }
        chat.update(status: "空闲", detail: "", canSend: true)
        editor.string = "第一份草稿"
        editor.didChangeText()
        draft(other).string = "另一只的草稿"
        chat.testPress(in: chat.testWindow)
        for id in ["gpt", "gemini", "deepseek", "claude"] {
            other.testWindow.identifier = NSUserInterfaceItemIdentifier("desktop." + id)
            chat.testPress(in: other.testWindow)
            chat.testPress(in: other.testWindow)
        }
        precondition(closes == 0, "同窗、单击、双击及拖动均交给原手势")
        editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        chat.testPress(in: nil)
        let candidateTime = ProcessInfo.processInfo.systemUptime
        editor.insertText("中", replacementRange: editor.markedRange())
        chat.testPress(in: nil, at: candidateTime)
        precondition(closes == 0 && !editor.hasMarkedText() && editor.string == "中第一份草稿")
        chat.testMenuTracking(true)
        chat.testMenuTracking(true)
        chat.testPress(in: nil)
        chat.testMenuTracking(false)
        chat.testPress(in: nil)
        let menuTime = ProcessInfo.processInfo.systemUptime
        chat.testMenuTracking(false)
        chat.testPress(in: nil, at: menuTime)
        precondition(closes == 0, "右键编辑和子菜单不能误关")
        chat.testAuthorization(true)
        chat.testPress(in: nil)
        let permissionTime = ProcessInfo.processInfo.systemUptime
        chat.testAuthorization(false)
        chat.testPress(in: nil, at: permissionTime)
        precondition(closes == 0, "麦克风授权不能误关")
        chat.testPress(in: nil, at: ProcessInfo.processInfo.systemUptime + 0.01)
        precondition(closes == 1 && editor.string == "中第一份草稿" && chat.hasPendingInput)
        other.testWindow.identifier = nil
        chat.testPress(in: other.testWindow)
        precondition(closes == 2 && draft(other).string == "另一只的草稿" && other.hasPendingInput)
        precondition(!chat.isVisible && !other.isVisible)
        print("点窗外收起通过离线测试。覆盖应用内外、桌宠手势避让、输入法、编辑菜单、语音授权和独立草稿。")
    }

    @MainActor private static func checkChoices() {
        let first = ChatPanel(), second = ChatPanel()
        let views = first.testWindow.contentView!.subviews
        let editor = views.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first!
        let submit = views.compactMap { $0 as? NSButton }.first { $0.toolTip?.hasPrefix("发送") == true }!
        let secondViews = second.testWindow.contentView!.subviews
        let other = secondViews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first!
        var choices: [String] = [], sends = 0
        first.onSelectChat = { choices.append($0) }
        first.onSelectModel = { choices.append($0) }
        first.onSelectEffort = { choices.append($0) }
        first.onRefreshChats = { choices.append("refresh") }
        first.onNewChat = { choices.append("new") }
        first.onOpen = { choices.append("open") }
        first.onSend = { _ in sends += 1 }
        first.update(status: "空闲", detail: "", canSend: true)
        editor.string = "留在主对话"
        editor.didChangeText()
        precondition(!submit.isEnabled && first.testModels.item(withTitle: "示例模型") == nil)
        first.testChoose(first.testEfforts.item(withTitle: "在 Orca 中调整当前对话…")!)
        precondition(choices == ["open"])
        first.updateContext(fixture)
        let chats = first.testChats
        precondition(chats.item(withTitle: "主对话")?.state == .on && chats.item(withTitle: "填入进度询问") == nil)
        precondition(chats.item(withTitle: "新建对话") == nil && submit.isEnabled)
        let newChatHelp = chats.item(withTitle: "去 Orca 新建对话…")?.toolTip ?? ""
        precondition(["聊天标签栏", "＋", "支线聊天", "智能体", "刷新对话"].allSatisfy { newChatHelp.contains($0) })
        let switcher = chats.item(withTitle: "计划讨论")!
        let model = first.testModels.item(withTitle: "示例模型")!
        let effort = first.testEfforts.item(withTitle: "高")!
        for item in [switcher, model, effort, chats.item(withTitle: "去 Orca 新建对话…")!,
                     chats.item(withTitle: "刷新对话")!] {
            first.testChoose(item)
        }
        precondition(choices == ["open", "b", "m2", "e2", "new", "refresh"])
        choices = []

        var info = fixture
        info.busy = true
        first.updateContext(info)
        precondition(!first.canSwitchContext && !submit.isEnabled)
        first.testChoose(switcher)
        submit.performClick(nil)
        info.busy = false
        info.canChangeModel = false
        info.efforts = []
        info.chats.append(("b", "重复目标"))
        first.updateContext(info)
        for item in [switcher, model, effort] { first.testChoose(item) }
        precondition(first.testChats.item(withTitle: "重复目标") == nil)
        precondition(first.testModels.item(withTitle: "示例模型") == nil)
        precondition(first.testEfforts.item(withTitle: "高") == nil)
        info = fixture
        info.chats.append(("c", "计划讨论"))
        first.updateContext(info)
        precondition(first.testChats.item(withTitle: "2 · 计划讨论") != nil)
        precondition(first.testChats.item(withTitle: "3 · 计划讨论") != nil)
        precondition(!first.confirmContextChange("未显示的小窗不可更改设置"))
        info = fixture
        info.modelID = "m2"
        first.updateContext(info)
        first.testChoose(effort)
        precondition(choices.isEmpty && sends == 0, "已失效的选项不得触发设置")
        first.updateContext(fixture)
        first.testAuthorization(true)
        first.testChoose(switcher)
        first.testAuthorization(false)
        editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        precondition(!first.canSwitchContext)
        first.testChoose(switcher)
        editor.unmarkText()
        editor.string = "留在主对话"
        editor.didChangeText()
        submit.performClick(nil)
        first.testChoose(switcher)
        precondition(!first.canSwitchContext && choices.isEmpty && sends == 1)
        first.hide()

        info = fixture
        info.chatID = "b"
        second.updateContext(info)
        second.update(status: "工作中", detail: "", canSend: true)
        other.string = "独立草稿"
        other.didChangeText()
        first.delivery(message: "发送失败", accepted: false)
        second.delivery(message: "过时回执", accepted: true)
        precondition(editor.string == "留在主对话" && other.string == "独立草稿")
        precondition(!secondViews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "过时回执" })
        first.updateContext(info)
        precondition(!first.canSwitchContext && !submit.isEnabled && editor.string == "留在主对话")
        first.updateContext(fixture)
        precondition(first.canSwitchContext && submit.isEnabled)
        precondition(first.hasPendingInput && second.hasPendingInput && !first.isVisible && !second.isVisible)
        print("对话与模型菜单通过离线测试。覆盖候选、跳转、失效选项、输入保护、切换禁发、独立草稿和回执。")
    }

    @MainActor private static func preview() throws {
        let avatar = NSImage(contentsOfFile: "../经典Q版头像/状态参考/gpt/idle.webp")!
        for dark in [false,true] {
            let chat = ChatPanel()
            let window = chat.testWindow
            let root = window.contentView!
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            chat.testIdentity(name:"GPT",avatar:avatar)
            chat.updateContext(fixture)
            chat.update(status:dark ? "工作中" : "空闲",detail:"Orca 主对话",canSend:true)
            if dark {
                let editor = root.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first!
                editor.string = "帮我整理一下今天的进度。"
                editor.didChangeText()
            }
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            let bitmap = root.bitmapImageRepForCachingDisplay(in:root.bounds)!
            root.cacheDisplay(in:root.bounds,to:bitmap)
            precondition(!chat.isVisible)
            let url = URL(fileURLWithPath: dark ? ".build/compose-dark.png" : ".build/compose-light.png")
            try bitmap.representation(using:.png,properties:[:])!.write(to:url)
        }
    }
}
#endif

