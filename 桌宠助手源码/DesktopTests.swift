#if TESTING
import AppKit

@main
struct DesktopTests {
    @MainActor static func main() throws {
        precondition(DesktopLayout.initial == [.gpt, .gemini, .deepseek])
        let side = DesktopLayout.side
        precondition((112...128).contains(side))
        let displays = [
            NSRect(x: 0, y: 0, width: 1470, height: 878),
            NSRect(x: -2560, y: -128, width: 2560, height: 1390),
            NSRect(x: 0, y: 982, width: 944, height: 714),
            NSRect(x: 45, y: -628, width: 690, height: 610)
        ]
        for screen in displays {
            var frames = [NSRect]()
            for id in PetID.allCases {
                let origin = DesktopLayout.home(id, in: screen)
                let frame = NSRect(origin: origin, size: NSSize(width: side, height: side))
                precondition(screen.contains(frame) && !frames.contains(where: { $0.intersects(frame) }))
                frames.append(frame)
                let saved = DesktopLayout.Placement(display: "display", origin: origin, in: screen)
                let restored = try JSONDecoder().decode(DesktopLayout.Placement.self,
                                                       from: JSONEncoder().encode(saved))
                precondition(restored.display == "display" && restored.restore(in: screen) == origin)
                for other in displays {
                    precondition(other.contains(NSRect(origin: restored.restore(in: other), size: frame.size)))
                }
            }
            for frame in frames {
                let panel = ChatPanel.panelFrame(anchor: frame, visible: screen)
                precondition(screen.contains(panel) && !frames.contains(where: { $0.intersects(panel) }))
            }
            let left = DesktopLayout.clamp(NSPoint(x: -9999, y: -9999), in: screen)
            let right = DesktopLayout.clamp(NSPoint(x: 9999, y: 9999), in: screen)
            precondition(left == screen.origin)
            precondition(right == NSPoint(x: screen.maxX - side, y: screen.maxY - side))
            precondition(DesktopLayout.mirrored(NSRect(origin: left, size: frames[0].size), on: screen))
            precondition(!DesktopLayout.mirrored(NSRect(origin: right, size: frames[0].size), on: screen))
        }
        precondition(PetPose.status(.unknown, longTask: false) == .idle)
        precondition(PetPose.presentation(.pending, longTask: false, unread: false) == ("状态未知", .idle))
        precondition(PetPose.status(.working, longTask: false) == .thinking)
        precondition(PetPose.work(nil) == ("工作中", .thinking))
        precondition(PetPose.work(.thinking) == ("思考中", .thinking))
        precondition(PetPose.work(.reading) == ("阅读中", .reading))
        precondition(PetPose.work(.writing) == ("书写中", .writing))
        precondition(PetPose.work(.searching) == ("查找中", .searching))
        precondition(PetPose.work(.delegating) == ("分派中", .delegating))
        let failed = PetSnapshot(state: .done, home: "test", output: nil, detail: "", outcome: .failed)
        let cancelled = PetSnapshot(state: .done, home: "test", output: nil, detail: "", outcome: .cancelled)
        precondition(PetPose.presentation(failed, longTask: true, unread: false) == ("本轮失败", .oops))
        precondition(PetPose.presentation(cancelled, longTask: true, unread: false) == ("本轮已取消", .idle))
        precondition(PetPose.status(.waiting, longTask: false) == .asking)
        precondition(PetPose.status(.blocked, longTask: true) == .oops)
        precondition(PetPose.status(.done, longTask: false) == .idle)
        precondition(PetPose.status(.done, longTask: true) == .idle)
        precondition(PetPose.status(.done, longTask: false, unread: true) == .happy)
        precondition(PetPose.status(.done, longTask: true, unread: true) == .proud)
        precondition(PetPose.status(.working, longTask: false, unread: true) == .thinking)
        precondition(PetPose.status(.waiting, longTask: true, unread: true) == .asking)
        precondition(PetPose.status(.blocked, longTask: true, unread: true) == .oops)

        // Sample only the pure visual state, with no pointer or app events.
        for pose in [PetPose.idle, .writing, .listening, .thinking, .asking, .oops, .happy, .proud,
                     .reading, .delegating, .searching, .running] {
            let hover = PetFeedback.hover.sample(base: pose, age: 0.12, reduced: false)
            let down = PetFeedback.pressed.sample(base: pose, age: 0, reduced: false)
            let up = PetFeedback.released.sample(base: pose, age: 0.095, reduced: false)
            precondition(hover.frame.pose != pose && hover.frame.lift > 2.9)
            precondition(down.frame.scale < 1 && down.frame.scale >= 0.94)
            precondition(up.frame.scale > down.frame.scale && up.frame.lift > 2.9)
            precondition(up.frame.pose != pose && up.frame.pose != hover.frame.pose)
            let drag = PetFeedback.drag.sample(base: pose, age: 1, reduced: false)
            precondition(drag.frame.pose == .running && drag.next == nil)
            for kind in [PetFeedback.hover, .released] {
                let reduced = kind.sample(base: pose, age: 0.12, reduced: true)
                precondition(reduced.frame.scale == 1 && reduced.frame.lift == 0 && reduced.frame.pose != pose)
                var time: TimeInterval = 0, ticks = 0
                while let next = kind.sample(base: pose, age: time, reduced: false).next {
                    let frame = kind.sample(base: pose, age: time, reduced: false).frame
                    precondition(![.happy, .proud].contains(frame.pose))
                    precondition((0...PetFeedback.headroom).contains(frame.lift) && (0.94...1).contains(frame.scale))
                    ticks += 1
                    precondition(ticks < 20 && next > 0)
                    time += next
                }
                let settled = kind.sample(base: pose, age: time + 100, reduced: false)
                precondition(settled.frame.pose == (kind == .hover ? hover.frame.pose : pose))
                precondition(settled.frame.lift == 0 && settled.next == nil)
                let exit = PetFeedback.resting.sample(base: pose, age: 0, reduced: false)
                precondition(exit.frame == PetFeedback.Frame(pose: pose) && exit.next == nil)
            }
        }

        let first = String(repeating: "a", count: 64), second = String(repeating: "b", count: 64)
        func turn(_ key: String?, _ unread: Bool?, _ state: PetState = .done) -> PetSnapshot {
            PetSnapshot(state: state, home: "private-home", output: "private-output",
                        detail: "private-detail", unread: unread, replyKey: key)
        }
        var active = ReplyReceipt()
        let one = turn(first, true), two = turn(second, true)
        active.observe(one)
        precondition(active.isUnread(one) && !active.isUnread(two))
        active.afterOpening(nil, refreshed: one)
        active.afterOpening(first, refreshed: one)
        active.afterOpening(first, refreshed: turn(first, nil))
        precondition(active.isUnread(one))
        var noNative = ReplyReceipt()
        noNative.observe(turn(first, nil), sawWorking: true)
        noNative.afterOpening(nil, refreshed: turn(first, nil))
        noNative.afterOpening(first, refreshed: turn(second, nil))
        precondition(noNative.isUnread(one))
        noNative.afterOpening(first, refreshed: turn(first, nil))
        precondition(!noNative.isUnread(one))
        let saved = try JSONEncoder().encode(active)
        precondition(!String(decoding: saved, as: UTF8.self).contains("private"))
        let other = try JSONDecoder().decode(ReplyReceipt.self, from: saved)
        precondition(other.isUnread(one))
        for interrupted in [PetSnapshot.pending, turn(nil, false), turn("bad", false),
                            turn(first, false, .blocked), turn(first, false, .working)] {
            active.observe(interrupted)
            active.acknowledge(first, current: interrupted)
            precondition(active == other)
        }
        active.observe(turn(first, nil))
        active.acknowledge(second, current: one)
        active.acknowledge(first, current: two)
        precondition(active == other)
        active.acknowledge(first, current: one)
        active = try JSONDecoder().decode(ReplyReceipt.self, from: JSONEncoder().encode(active))
        active.observe(one)
        precondition(!active.isUnread(one) && other.isUnread(one))
        active.observe(turn(first, false))
        active.observe(one)
        precondition(active.isUnread(one))
        active.observe(turn(first, false))
        precondition(!active.isUnread(one))
        active.observe(turn(second, nil))
        precondition(active.isUnread(two))
        active.acknowledge(first, current: two)
        precondition(active.isUnread(two))
        active.acknowledge(second, current: two)
        active.observe(two)
        precondition(!active.isUnread(two))

        var baseline = ReplyReceipt()
        baseline.observe(turn(first, nil))
        precondition(!baseline.unread)
        baseline.observe(one)
        precondition(baseline.isUnread(one))
        var newWork = ReplyReceipt()
        newWork.observe(turn(first, nil), sawWorking: true)
        precondition(newWork.isUnread(one))
        newWork.observe(turn(second, false), sawWorking: true)
        precondition(!newWork.isUnread(two))

        // No real bridge calls, saved preferences or private content.
        var read = [PetID]()
        let report = DesktopHealth.report {
            read.append($0)
            return PetSnapshot(state: $0 == .gpt ? .unknown : ($0 == .gemini ? .done : .working),
                               home: $0 == .gpt ? nil : "private-ID", output: nil, detail: "private-detail",
                               replyKey: $0 == .gemini ? first : nil)
        }
        precondition(read == DesktopLayout.initial && !report.contains("private") && !report.contains("Claude"))
        let data = try JSONSerialization.jsonObject(with: Data(report.utf8)) as? [String: [String: Any]]
        precondition(data?.count == 3 && data?["GPT"]?["reachable"] as? Bool == false)
        precondition(data?["GPT"]?["state"] as? String == "unknown")
        precondition(data?["Gemini"]?["hasReply"] as? Bool == true)
        precondition(data?["DeepSeek"]?["hasReply"] as? Bool == false)
        checkPointerEvents()
        checkRoutes()
        print("Desktop checks passed: geometry, poses, hover, press, reduced motion, input, turn receipts, restart, health redaction, isolated chat drafts and routes.")
    }

    @MainActor private static func checkRoutes() {
        let home = PetChat(id: "fixture-home", title: "主对话", isHome: true)
        let side = PetChat(id: "fixture-side", title: "独立会话", isHome: false)
        let main = PetSnapshot(state: .done, home: home.id, output: nil, detail: "", unread: true,
                               replyKey: String(repeating: "a", count: 64), chats: [home, side])
        let other = PetSnapshot(state: .working, home: side.id, output: nil, detail: "",
                                activity: .writing, chats: [home, side])
        let gone = PetSnapshot(state: .unknown, home: nil, output: nil, detail: "", chats: [home])
        func contents(_ panel: ChatPanel) -> (NSTextView, NSButton) {
            let children = panel.testWindow.contentView!.subviews
            let editor = children.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first!
            let button = children.compactMap { $0 as? NSButton }.first { $0.toolTip?.hasPrefix("发送") == true }!
            return (editor, button)
        }
        DesktopFixture.withRoutes { route in
            let (a, first, title, unread) = route(home.id, main)
            precondition(unread && title.hasSuffix("主对话"))
            let (aText, aButton) = contents(a)
            aText.string = "主对话草稿"
            aText.didChangeText()
            precondition(aButton.isEnabled)
            let (b, second, current, badge) = route(side.id, other)
            precondition(b !== a && second != first && current.hasSuffix("当前对话") && !badge)
            let (bText, bButton) = contents(b)
            precondition(bText.string.isEmpty && !bButton.isEnabled)
            bText.string = "另外一条草稿"
            bText.didChangeText()
            precondition(bButton.isEnabled)
            // A stale side chat and a late snapshot for Home must not allow
            // the old draft to be sent to the default target.
            let (lost, lostScope, _, _) = route(side.id, gone)
            precondition(lost === b && lostScope == second && !bButton.isEnabled)
            let (late, _, _, mark) = route(side.id, main)
            precondition(late === b && !mark && !bButton.isEnabled && bText.string == "另外一条草稿")
            let (back, scope, _, restored) = route(home.id, main)
            precondition(back === a && scope == first && restored && aButton.isEnabled && aText.string == "主对话草稿")
            let (retry, _, _, _) = route(side.id, other)
            precondition(retry === b && bButton.isEnabled && bText.string == "另外一条草稿")
        }
    }

    @MainActor private static func checkPointerEvents() {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        DesktopFixture.withView { view in
            guard let panel = view.window, !panel.isVisible else { preconditionFailure("Offscreen fixture required") }
            let number = panel.windowNumber
            let center = NSPoint(x: 60, y: 60)
            func mouse(_ type: NSEvent.EventType, _ clicks: Int = 1, _ x: CGFloat = 60) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 60), modifierFlags: [],
                                   timestamp: 0, windowNumber: number, context: nil, eventNumber: 1,
                                   clickCount: clicks, pressure: 1)!
            }
            func tracking(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.enterExitEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                       windowNumber: number, context: nil, eventNumber: 1,
                                       trackingNumber: 1, userData: nil)!
            }
            func drain() {
                RunLoop.main.run(until: Date().addingTimeInterval(max(0.42, NSEvent.doubleClickInterval + 0.10)))
            }
            var presses = 0, inputs = 0, jumps = 0
            view.onPress = { presses += 1 }
            view.single = { inputs += 1 }
            view.double = { jumps += 1 }
            view.update(pose: .happy, status: "有新回复", detail: "测试", unread: true)
            view.mouseEntered(with: tracking(.mouseEntered))
            precondition(view.testPose == .listening && view.testUnread)
            drain()
            precondition(view.testPose == .listening && !view.testAnimationScheduled)
            view.update(pose: .happy, status: "有新回复", detail: "测试", unread: true)
            precondition(view.testPose == .listening && !view.testAnimationScheduled)
            view.mouseExited(with: tracking(.mouseExited))
            precondition(view.testPose == .happy && view.testUnread && inputs == 0 && jumps == 0)
            for _ in 0..<12 {
                view.mouseEntered(with: tracking(.mouseEntered))
                view.mouseExited(with: tracking(.mouseExited))
            }
            precondition(view.testFeedback == .resting && !view.testAnimationScheduled)
            view.mouseEntered(with: tracking(.mouseEntered))
            view.update(pose: .proud, status: "有新回复", detail: "测试", unread: true)
            precondition(view.testPose == .proud && !view.testAnimationScheduled)
            view.mouseDown(with: mouse(.leftMouseDown))
            precondition(view.testFeedback == .pressed && inputs == 0 && presses == 1)
            view.mouseUp(with: mouse(.leftMouseUp))
            precondition(view.testFeedback == .released && view.testPose == .reading)
            drain()
            precondition(inputs == 1 && jumps == 0 && view.testPose == .proud && view.testUnread)
            for clicks in [1, 2] {
                view.mouseDown(with: mouse(.leftMouseDown, clicks))
                view.mouseUp(with: mouse(.leftMouseUp, clicks))
            }
            drain()
            precondition(inputs == 1 && jumps == 1 && view.testUnread && presses == 3)
            view.mouseDown(with: mouse(.leftMouseDown))
            view.mouseDragged(with: mouse(.leftMouseDragged, 1, 76))
            precondition(view.testFeedback == .drag && view.testPose == .running && presses == 4)
            view.mouseUp(with: mouse(.leftMouseUp))
            precondition(view.testPose == .proud && view.testUnread)
            view.mouseDown(with: mouse(.leftMouseDown))
            view.mouseUp(with: mouse(.leftMouseUp, 1, -5))
            view.mouseEntered(with: tracking(.mouseEntered))
            view.rightMouseDown(with: mouse(.rightMouseDown))
            precondition(presses == 6)
            guard let menu = view.testMenu else { preconditionFailure("Missing context menu") }
            precondition(menu.items[0].title == "在 Orca 中打开主对话")
            precondition(menu.items[1].title == NativeOpen.title(for: .gpt))
            precondition(menu.items[0].isEnabled && menu.items[1].isEnabled)
            view.mouseEntered(with: tracking(.mouseEntered))
            view.resetPointer()
            drain()
            precondition(inputs == 1 && jumps == 1 && view.testPose == .proud && view.testUnread)
            precondition(!panel.isVisible && !view.testAnimationScheduled)
        }
    }
}
#endif
