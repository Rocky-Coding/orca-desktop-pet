import AppKit
import Foundation
import CryptoKit

// Geometry is in global, bottom-left-origin screen points, never backing pixels.
enum DesktopLayout {
    static let initial: [PetID] = [.gpt, .gemini, .deepseek]
    static let side: CGFloat = 122

    static func clamp(_ point: NSPoint, in visible: NSRect) -> NSPoint {
        NSPoint(x: max(visible.minX, min(visible.maxX - side, point.x.rounded())),
                y: max(visible.minY, min(visible.maxY - side, point.y.rounded())))
    }

    static func home(_ id: PetID, in visible: NSRect) -> NSPoint {
        let i = PetID.allCases.firstIndex(of: id) ?? 0
        let step = side + 12
        let columns = max(1, Int((visible.width - 28) / step))
        let x = visible.maxX - side - 20 - CGFloat(i % columns) * step
        let y = visible.minY + 16 + CGFloat(i / columns) * step + (i.isMultiple(of: 2) ? 0 : 10)
        return clamp(NSPoint(x: x, y: y), in: visible)
    }

    static func mirrored(_ frame: NSRect, on display: NSRect) -> Bool {
        frame.midX < display.midX
    }

    // Persist the position relative to its own display. A temporary disconnection
    // leaves the saved position intact for when that monitor comes back.
    struct Placement: Codable {
        let display: String
        let x: CGFloat
        let y: CGFloat

        init(display: String, origin: NSPoint, in visible: NSRect) {
            self.display = display
            x = (origin.x - visible.minX) / max(1, visible.width - side)
            y = (origin.y - visible.minY) / max(1, visible.height - side)
        }

        func restore(in visible: NSRect) -> NSPoint {
            DesktopLayout.clamp(NSPoint(x: visible.minX + x * (visible.width - side),
                                         y: visible.minY + y * (visible.height - side)), in: visible)
        }
    }
}

private extension NSScreen {
    var petDisplay: String {
        guard let id = (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

// One receipt per role, containing only an opaque turn digest and read flags.
// A missing native observation must never extinguish an existing reminder.
struct ReplyReceipt: Codable, Equatable {
    private(set) var key: String?
    private(set) var unread = false
    private var native: Bool?
    private var locallyRead = false

    static func turn(_ snapshot: PetSnapshot) -> String? {
        guard snapshot.state == .done, snapshot.home?.isEmpty == false,
              let key = snapshot.replyKey, key.utf8.count == 64,
              key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return key
    }

    mutating func observe(_ snapshot: PetSnapshot, sawWorking: Bool = false) {
        guard let newKey = Self.turn(snapshot) else { return }
        if newKey != key {
            // Without a reliable native receipt, the first old turn is a baseline.
            unread = snapshot.unread ?? (key != nil || sawWorking)
            key = newKey
            native = snapshot.unread
            locallyRead = false
        } else if let reported = snapshot.unread {
            // Local marking does not write to Orca. Suppress repeated "unread"
            // until Orca records an actual read -> unread change on this turn.
            if !reported || native == false { locallyRead = false }
            unread = reported && !locallyRead
            native = reported
        }
    }

    mutating func acknowledge(_ expected: String, current: PetSnapshot) {
        guard expected == key, expected == Self.turn(current) else { return }
        locallyRead = true
        unread = false
    }

    mutating func afterOpening(_ expected: String?, refreshed: PetSnapshot) {
        // A successful jump is a fallback only if Orca has no native receipt.
        guard let expected, refreshed.unread == nil, native == nil else { return }
        acknowledge(expected, current: refreshed)
    }

    func isUnread(_ snapshot: PetSnapshot) -> Bool {
        unread && key != nil && key == Self.turn(snapshot)
    }
}

enum PetPose: String {
    case idle, listening, thinking, reading, writing, searching, running, delegating, asking, happy, proud, oops

    static func work(_ signal: PetActivity?) -> (label: String, pose: PetPose) {
        switch signal {
        case .thinking: return ("思考中", .thinking)
        case .reading: return ("阅读中", .reading)
        case .writing: return ("书写中", .writing)
        case .searching: return ("查找中", .searching)
        case .delegating: return ("分派中", .delegating)
        case nil: return (PetState.working.title, .thinking)
        }
    }

    static func presentation(_ snapshot: PetSnapshot, longTask: Bool, unread: Bool) -> (label: String, pose: PetPose) {
        if snapshot.state == .working { return work(snapshot.activity) }
        switch snapshot.outcome {
        case .failed: return ("本轮失败", .oops)
        case .cancelled: return ("本轮已取消", .idle)
        case nil: break
        }
        let title = snapshot.state == .done ? (unread ? "有新回复" : PetState.idle.title) : snapshot.state.title
        return (title, .status(snapshot.state, longTask: longTask, unread: unread))
    }

    static func status(_ state: PetState, longTask: Bool, unread: Bool = false) -> Self {
        switch state {
        case .unknown: return .idle
        case .idle: return .idle
        case .working: return work(nil).pose
        case .waiting: return .asking
        case .blocked: return .oops
        case .done: return unread ? (longTask ? .proud : .happy) : .idle
        }
    }
}

// These short-lived visuals are independent of chat, delivery and unread state.
// Only the artwork moves. The tracking area, window and badge stay fixed.
enum PetFeedback {
    case resting, hover, pressed, released, drag

    struct Frame: Equatable {
        let pose: PetPose
        var scale: CGFloat = 1
        var lift: CGFloat = 0
    }

    static let headroom: CGFloat = 3
    private static let releaseDuration: TimeInterval = 0.31

    func sample(base: PetPose, age: TimeInterval, reduced: Bool) -> (frame: Frame, next: TimeInterval?) {
        let attention: PetPose = base == .listening ? .thinking : .listening
        switch self {
        case .resting: return (Frame(pose: base), nil)
        case .drag: return (Frame(pose: .running), nil)
        case .pressed: return (Frame(pose: attention, scale: reduced ? 1 : 0.95), nil)
        case .hover, .released:
            if self == .released && age >= Self.releaseDuration { return (Frame(pose: base), nil) }
            let pose: PetPose = self == .hover ? attention : (base == .reading ? .thinking : .reading)
            let motion: TimeInterval = self == .hover ? 0.24 : 0.19
            guard !reduced, age < motion else {
                return (Frame(pose: pose), self == .hover ? nil : Self.releaseDuration - age)
            }
            let t = CGFloat(max(0, age) / motion)
            let scale = self == .hover ? 1 : 1 - 0.05 * pow(1 - t, 3)
            let rise = Self.headroom * sin(.pi * t)
            return (Frame(pose: pose, scale: scale, lift: rise), 1.0 / 60)
        }
    }
}

@MainActor
final class PetView: NSView {
    var onPress: (() -> Void)?
    var single: (() -> Void)?
    var double: (() -> Void)?
    var makeMenu: (() -> NSMenu)?
    var moved: ((NSScreen, Bool) -> Void)?
    private let id: PetID
    private var current: PetPose?
    private var realStatus = ""
    var openTitle = "主对话" {
        didSet { setAccessibilityHelp("单击输入，双击打开 Orca " + openTitle + "，右键查看更多选项") }
    }
    private var image: NSImage?
    private var feedback = PetFeedback.resting
    private var artwork: PetFeedback.Frame?
    private var effectStart: TimeInterval = 0
    private var nextFrame: DispatchWorkItem?
    private var pointerArea: NSTrackingArea?
    private var interactions: [PetPose: NSImage] = [:]
    private var mirror = false
    private var hasUnread = false
    private var press: (point: NSPoint, origin: NSPoint)?
    private var pendingClick: DispatchWorkItem?
    private var dragging = false
    private var doubleCandidate = false
    lazy var avatar: NSImage? = load(.idle)

    #if TESTING
    // Hidden-window fixtures dispatch only to this view. No system event posting.
    var testOffscreen = false
    var testMenu: NSMenu?
    var testPose: PetPose? { artwork?.pose }
    var testFeedback: PetFeedback { feedback }
    var testUnread: Bool { hasUnread }
    var testAnimationScheduled: Bool { nextFrame != nil }
    #endif

    init(_ id: PetID) {
        self.id = id
        super.init(frame: NSRect(x: 0, y: 0, width: DesktopLayout.side, height: DesktopLayout.side))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(id.title)
        setAccessibilityHelp("单击输入，双击打开 Orca 主对话，右键查看更多选项")
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        pointerArea = area
        addTrackingArea(area)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func load(_ pose: PetPose) -> NSImage? {
        guard let url = Bundle.main.url(forResource: pose.rawValue, withExtension: "webp",
                                        subdirectory: "Characters/\(id.rawValue)") else { return nil }
        return NSImage(contentsOf: url)
    }

    func update(pose: PetPose, status: String, detail: String, unread: Bool) {
        let label = unread && status != "有新回复" ? status + " · 有新回复" : status
        let tooltip = "\(id.title) · \(label)\n\(detail)\n单击输入，双击打开 Orca \(openTitle)，右键查看更多选项"
        if toolTip != tooltip {
            toolTip = tooltip
            setAccessibilityValue(label)
        }
        if hasUnread != unread { hasUnread = unread; needsDisplay = true }
        guard current != pose || realStatus != status else { return }
        current = pose
        realStatus = status
        if feedback == .hover || feedback == .released { feedback = .resting }
        paint()
    }

    private func respond(_ kind: PetFeedback) {
        guard feedback != kind else { return }
        feedback = kind
        effectStart = ProcessInfo.processInfo.systemUptime
        paint()
    }

    private func paint() {
        nextFrame?.cancel()
        nextFrame = nil
        let age = ProcessInfo.processInfo.systemUptime - effectStart
        let result = feedback.sample(base: current ?? .idle, age: age,
                                     reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if artwork != result.frame {
            let pose = result.frame.pose
            if artwork?.pose != pose {
                if pose == .idle { image = avatar }
                else if let cached = interactions[pose] { image = cached }
                else {
                    image = load(pose) ?? avatar
                    if [.listening, .reading, .thinking].contains(pose) { interactions[pose] = image }
                }
            }
            artwork = result.frame
            needsDisplay = true
        }
        guard let next = result.next else {
            if feedback == .released { feedback = .resting }
            return
        }
        let tick = DispatchWorkItem { [weak self] in self?.paint() }
        nextFrame = tick
        DispatchQueue.main.asyncAfter(deadline: .now() + next, execute: tick)
    }

    func orient(on screen: NSScreen) {
        guard let frame = window?.frame else { return }
        let new = DesktopLayout.mirrored(frame, on: screen.frame)
        if mirror != new { mirror = new; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let artwork, let image, image.size.width > 0, image.size.height > 0 else { return }
        let height = bounds.height - PetFeedback.headroom
        let scale = min(bounds.width / image.size.width, height / image.size.height) * artwork.scale
        let w = image.size.width * scale, h = image.size.height * scale
        let rect = NSRect(x: bounds.midX - w / 2, y: (height - h) / 2 + artwork.lift, width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high
        if mirror, let cg = NSGraphicsContext.current?.cgContext {
            cg.translateBy(x: bounds.width, y: 0)
            cg.scaleBy(x: -1, y: 1)
        }
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        if hasUnread {
            let dot = NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 21, y: bounds.maxY - 22, width: 10, height: 10))
            NSColor.systemRed.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            NSColor.white.setStroke()
            dot.stroke()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool { single?(); return true }

    private var acceptsPointer: Bool {
        #if TESTING
        if testOffscreen { return window != nil }
        #endif
        return window?.isVisible == true
    }

    private func pointerEvent(_ event: NSEvent) -> Bool {
        #if TESTING
        if testOffscreen { return true }
        #endif
        return event.trackingArea === pointerArea
    }

    override func mouseEntered(with event: NSEvent) {
        guard pointerEvent(event), acceptsPointer, press == nil,
              !dragging, pendingClick == nil, feedback == .resting else { return }
        respond(.hover)
    }

    override func mouseExited(with event: NSEvent) {
        if pointerEvent(event) && !dragging { respond(.resting) }
    }

    func resetPointer() {
        if press != nil { cancelGesture() }
        else { respond(.resting) }
    }

    func cancelGesture() {
        pendingClick?.cancel()
        pendingClick = nil
        press = nil
        doubleCandidate = false
        dragging = false
        respond(.resting)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        guard let window else { return }
        onPress?()
        let second = event.clickCount == 2 && pendingClick != nil
        cancelGesture()
        doubleCandidate = second
        press = (window.convertPoint(toScreen: event.locationInWindow), window.frame.origin)
        respond(.pressed)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - press.point.x, dy = point.y - press.point.y
        guard dragging || hypot(dx, dy) >= 4 else { return }
        if !dragging { dragging = true; respond(.drag) }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? window.screen else { return }
        let origin = NSPoint(x: press.origin.x + dx, y: press.origin.y + dy)
        window.setFrameOrigin(DesktopLayout.clamp(origin, in: screen.visibleFrame))
        orient(on: screen)
        moved?(screen, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil, let window else { return }
        press = nil
        if dragging {
            dragging = false
            respond(.resting)
            if let screen = window.screen { moved?(screen, true) }
            return
        }
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { respond(.resting); return }
        respond(.released)
        if doubleCandidate { double?(); return }
        guard event.clickCount == 1 else { return }
        // Defer one click so a double-click never opens the mini window first.
        let click = DispatchWorkItem { [weak self] in
            guard let self, self.acceptsPointer else { return }
            self.pendingClick = nil
            self.single?()
        }
        pendingClick = click
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: click)
    }

    override func rightMouseDown(with event: NSEvent) {
        onPress?()
        cancelGesture()
        #if TESTING
        if testOffscreen { testMenu = makeMenu?(); return }
        #endif
        if let menu = makeMenu?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}

// Each assistant owns its window, draft, read generation and receipt. There is no
// global "current target" that can change underneath an asynchronous operation.
@MainActor
private final class DesktopPet: NSObject {
    let id: PetID
    var selected: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? DesktopLayout.initial.contains(id) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
    private var enabledKey: String { "visible.\(id.rawValue)" }
    private var placementKey: String { "position.\(id.rawValue)" }
    private var selectionKey: String { "selectedChat.v1.\(id.rawValue)" }
    private var currentID: String?
    private var choices: [PetChat] = []
    private var drafts: [String: ChatPanel] = [:]
    private var openingTitle: String {
        currentID == nil || choices.contains(where: { $0.id == currentID && $0.isHome }) ? "主对话" : "当前对话"
    }
    private var receiptKey: String {
        let suffix = SHA256.hash(data: Data((currentID ?? "").utf8)).map { String(format: "%02x", $0) }.joined()
        return "receipt.v2.\(id.rawValue)." + suffix
    }
    private var receipt = ReplyReceipt() {
        didSet {
            #if !TESTING
            guard currentID != nil, receipt != oldValue, let data = try? JSONEncoder().encode(receipt) else { return }
            UserDefaults.standard.set(data, forKey: receiptKey)
            #endif
        }
    }
    private let window: NSPanel
    let view: PetView
    private var chat: ChatPanel?
    private var expanded: Bool { chat?.isVisible == true }
    private var visible = false
    private var asleep = false
    private var active: Bool { visible && !asleep }
    private let queue: OperationQueue
    private var scheduled: DispatchWorkItem?
    private var reading: BlockOperation?
    private var generation = 0
    private var needsRead = false
    private var snapshot: PetSnapshot = .pending
    private var refreshHome = false
    private var openedTurn: String?
    private var started: Date?
    private var longTask = false
    private var listening = false
    private var sending = false
    private var settings: ModelSettings?
    private var loadingModels: BlockOperation?
    private var retryModelsAfter = Date.distantPast
    private var applyingModel = false
    private static let settingsQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "PetDesk.ModelSettings"
        q.maxConcurrentOperationCount = 2
        return q
    }()
    var busyForUpdate: Bool {
        expanded || listening || sending || applyingModel || chat?.hasPendingInput == true ||
            drafts.values.contains(where: { $0.hasPendingInput })
    }
    private var openRequest: BlockOperation?
    private var openingNative = false
    private var statusNotice: (message: String, pose: PetPose)?
    private var clearNotice: DispatchWorkItem?
    var onSelect: ((DesktopPet) -> Void)?
    var onHide: ((DesktopPet) -> Void)?

    init(id: PetID, queue: OperationQueue) {
        self.id = id
        self.queue = queue
        view = PetView(id)
        window = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: true)
        super.init()
        #if !TESTING
        if let saved = UserDefaults.standard.string(forKey: selectionKey) { bind(saved) }
        #endif
        window.title = id.title + " · 桌宠"
        window.identifier = NSUserInterfaceItemIdentifier("desktop." + id.rawValue)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isFloatingPanel = true
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.animationBehavior = .none
        window.contentView = view
        view.single = { [weak self] in
            if let self { self.onSelect?(self) }
        }
        view.double = { [weak self] in self?.openHome() }
        view.makeMenu = { [weak self] in self?.contextMenu() ?? NSMenu() }
        view.moved = { [weak self] display, save in
            guard let self else { return }
            if self.expanded { self.chat?.reposition(anchor: self.window.frame) }
            guard save else { return }
            let record = DesktopLayout.Placement(display: display.petDisplay, origin: self.window.frame.origin,
                                                  in: display.visibleFrame)
            if let data = try? JSONEncoder().encode(record) {
                UserDefaults.standard.set(data, forKey: self.placementKey)
            }
        }
    }

    // Binding is per exact session. Retain drafts in memory and store no text
    // or chat titles in preferences. A stale selection must never fall home.
    private func bind(_ key: String) {
        guard !key.isEmpty, currentID != key else { return }
        let first = currentID == nil
        currentID = key
        settings = nil
        retryModelsAfter = .distantPast
        started = nil
        longTask = false
        #if !TESTING
        let defaults = UserDefaults.standard
        let legacy = first ? defaults.data(forKey: "receipt.v1." + id.rawValue) : nil
        let saved = defaults.data(forKey: receiptKey) ?? legacy
        receipt = saved.flatMap { try? JSONDecoder().decode(ReplyReceipt.self, from: $0) } ?? ReplyReceipt()
        defaults.set(key, forKey: selectionKey)
        #else
        if !first { receipt = ReplyReceipt() }
        #endif
    }

    func place(reset: Bool = false) {
        if reset { UserDefaults.standard.removeObject(forKey: placementKey) }
        guard visible, var screen = NSScreen.screens.first else { return }
        var origin = DesktopLayout.home(id, in: screen.visibleFrame)
        if let data = UserDefaults.standard.data(forKey: placementKey),
           let saved = try? JSONDecoder().decode(DesktopLayout.Placement.self, from: data),
           let match = NSScreen.screens.first(where: { $0.petDisplay == saved.display }) {
            screen = match
            origin = saved.restore(in: screen.visibleFrame)
        }
        window.setFrameOrigin(origin)
        view.orient(on: screen)
        if expanded { chat?.reposition(anchor: window.frame) }
    }

    func display(_ enabled: Bool) {
        guard visible != enabled else { return }
        visible = enabled
        if enabled {
            place()
            window.orderFrontRegardless()
        } else {
            view.cancelGesture()
            chat?.hide()
            window.orderOut(nil)
        }
        connectionChanged()
    }

    func sleep(_ flag: Bool) {
        asleep = flag
        if flag { view.cancelGesture(); chat?.hide() }
        connectionChanged()
    }

    func connectionChanged() {
        cancelNavigation()
        invalidateRead()
        snapshot = .pending
        refreshHome = expanded
        choices = []
        settings = nil
        started = nil
        longTask = false
        clearNotice?.cancel()
        statusNotice = nil
        guard active else { return }
        render()
        read()
    }

    private func invalidateRead() {
        loadingModels?.cancel()
        loadingModels = nil
        openedTurn = nil
        scheduled?.cancel()
        generation &+= 1
        reading?.cancel()
        needsRead = false
    }

    private func scheduleRefresh(afterClose: Bool = false) {
        scheduled?.cancel()
        guard active, !sending else { return }
        // Only active work and visible unread badges need frequent refreshes.
        let normal: TimeInterval = expanded ? 6 : (afterClose ? 12 : 17)
        let seconds: TimeInterval = snapshot.state == .working || receipt.isUnread(snapshot) ? 3 : normal
        let job = DispatchWorkItem { [weak self] in self?.read() }
        scheduled = job
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: job)
    }

    @objc private func read() {
        scheduled?.cancel()
        guard active, !sending else { return }
        guard reading == nil else { needsRead = true; return }
        let pet = id, epoch = generation, inputOpen = expanded, refresh = refreshHome || choices.isEmpty
        let route = currentID
        let op = BlockOperation()
        op.qualityOfService = inputOpen || refresh ? .userInitiated : .utility
        op.queuePriority = inputOpen || refresh ? .high : .normal
        op.addExecutionBlock { [weak self, weak op] in
            guard op?.isCancelled == false else { return }
            let result = OrcaBridge.read(pet, includeOutput: false, refreshHome: refresh, chatID: route)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, self.generation == epoch, self.expanded == inputOpen,
                      self.currentID == route else { return }
                self.receive(result)
            }
        }
        op.completionBlock = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading = nil
                guard self.active, !self.sending else { return }
                if self.needsRead {
                    self.needsRead = false
                    self.read()
                } else {
                    self.scheduleRefresh()
                }
            }
        }
        reading = op
        queue.addOperation(op)
    }

    private func receive(_ result: PetSnapshot) {
        let previously = snapshot.state
        let requested = refreshHome
        guard result.home == nil || currentID == nil || result.home == currentID else { return }
        if let list = result.chats { choices = list }
        else if requested && result.home == nil { choices = [] }
        if currentID == nil, let home = result.home { bind(home) }
        snapshot = result
        refreshHome = false
        receipt.observe(result, sawWorking: previously == .working)
        receipt.afterOpening(openedTurn, refreshed: result)
        openedTurn = nil
        if result.home == nil { settings = nil }
        let now = Date()
        if result.state == .working {
            started = started ?? now
            longTask = false
        } else if result.state != .done || previously != .done {
            longTask = result.state == .done && (started.map { now.timeIntervalSince($0) >= 90 } ?? false)
            started = nil
        }
        render()
        if expanded && result.home != nil && (requested || (settings == nil && now >= retryModelsAfter)) {
            loadSettings()
        }
    }

    private var current: (label: String, pose: PetPose) {
        if listening { return ("正在听写", .listening) }
        if sending { return ("正在发送", .thinking) }
        if openRequest != nil { return (openingNative ? "正在打开原生客户端" : "正在打开 Orca", .reading) }
        if let notice = statusNotice { return (notice.message, notice.pose) }
        return PetPose.presentation(snapshot, longTask: longTask, unread: receipt.isUnread(snapshot))
    }

    private var canSend: Bool {
        snapshot.home != nil && snapshot.home == currentID && !sending && !refreshHome && !applyingModel
    }

    private func render() {
        guard active else { return }
        let now = current
        if view.openTitle != openingTitle { view.openTitle = openingTitle }
        view.update(pose: now.pose, status: now.label, detail: snapshot.detail, unread: receipt.isUnread(snapshot))
        if expanded {
            updateContext()
            chat?.update(status: now.label, detail: snapshot.detail, canSend: canSend)
        }
    }

    private func acknowledge(_ key: String) {
        guard active else { return }
        let before = receipt
        receipt.acknowledge(key, current: snapshot)
        if before.unread && !receipt.unread && reading == nil { scheduleRefresh() }
        if receipt != before { render() }
    }

    private func notice(_ text: String, pose: PetPose) {
        clearNotice?.cancel()
        statusNotice = (text, pose)
        render()
        let next = DispatchWorkItem { [weak self] in
            self?.statusNotice = nil
            self?.render()
        }
        clearNotice = next
        DispatchQueue.main.asyncAfter(deadline: .now() + (pose == .oops ? 6 : 2), execute: next)
    }

    func closeChat() {
        guard expanded else { return }
        chat?.hide()
        didClose()
    }

    private func didClose() {
        listening = false
        refreshHome = false
        cancelNavigation()
        invalidateRead()
        render()
        scheduleRefresh(afterClose: true)
    }

    private func updateContext() {
        var context = ComposerContext(chatID: currentID, chats: choices.map { ($0.id, $0.title) },
                                      busy: refreshHome || sending || applyingModel || openRequest != nil)
        if let settings, settings.pet == id, settings.chatID == currentID, snapshot.home == currentID {
            context.models = settings.models.map { ($0.id, $0.title) }
            context.modelID = settings.modelID
            let model = settings.models.first { $0.id == settings.modelID }
            context.efforts = model?.efforts.map { ($0.id, $0.title) } ?? []
            context.effortID = settings.effortID
            context.canChangeModel = settings.editable && context.models.count > 1
            context.canChangeEffort = settings.editable && context.efforts.count > 1
            context.currentTitle = settings.currentTitle
            context.hint = settings.hint
        } else {
            context.hint = loadingModels != nil ? "正在读取模型选项" : "可在 Orca 查看当前设置"
        }
        chat?.updateContext(context)
    }

    private func loadSettings() {
        guard expanded, !applyingModel, loadingModels == nil, let route = currentID,
              snapshot.home == route else { return }
        let pet = id, epoch = generation
        let op = BlockOperation()
        op.qualityOfService = .userInitiated
        loadingModels = op
        updateContext()
        op.addExecutionBlock { [weak self, weak op] in
            guard op?.isCancelled == false else { return }
            let options = ModelControl.load(pet, chatID: route)
            DispatchQueue.main.async { [weak self, weak op] in
                guard let self, let op, self.loadingModels === op else { return }
                self.loadingModels = nil
                guard self.generation == epoch, self.expanded, self.currentID == route,
                      self.snapshot.home == route else { return }
                self.settings = options
                self.retryModelsAfter = options == nil ? Date().addingTimeInterval(60) : .distantPast
                self.updateContext()
            }
        }
        Self.settingsQueue.addOperation(op)
    }

    private func modifySettings(modelID: String? = nil, effortID: String? = nil) {
        guard active, expanded, !applyingModel, let ui = chat, ui.canSwitchContext,
              let settings, settings.pet == id, settings.chatID == currentID, snapshot.home == currentID else { return }
        let model = modelID ?? settings.modelID
        guard let efforts = settings.models.first(where: { $0.id == model })?.efforts else { return }
        let effort = effortID ?? (efforts.contains(where: { $0.id == settings.effortID }) ? settings.effortID : "default")
        guard let prompt = ModelControl.confirmation(settings, modelID: model, effortID: effort),
              ui.confirmContextChange(prompt), ui === chat, active, expanded,
              settings == self.settings, snapshot.home == settings.chatID else { return }
        applyingModel = true
        loadingModels?.cancel()
        loadingModels = nil
        render()
        let panel = ObjectIdentifier(ui)
        Self.settingsQueue.addOperation { [weak self] in
            let result = ModelControl.apply(settings, modelID: model, effortID: effort)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.applyingModel = false
                self.settings = nil
                if let ui = self.chat, ObjectIdentifier(ui) == panel, self.currentID == settings.chatID {
                    ui.contextFeedback(result)
                }
                self.render()
                self.loadSettings()
            }
        }
    }

    private func selectConversation(_ newID: String) {
        guard active, expanded, currentID != newID, !sending, !applyingModel,
              let ui = chat, ui.canSwitchContext, choices.contains(where: { $0.id == newID }) else { return }
        switchComposer(from: ui, to: newID)
        toggleChat()
    }

    private func switchComposer(from ui: ChatPanel, to newID: String) {
        cancelNavigation()
        invalidateRead()
        ui.hide()
        if let prior = currentID, ui.hasPendingInput { drafts[prior] = ui }
        chat = drafts.removeValue(forKey: newID)
        bind(newID)
        snapshot = .pending
        clearNotice?.cancel()
        statusNotice = nil
    }

    private func refreshConversations() {
        guard active, expanded, chat?.canSwitchContext == true else { return }
        invalidateRead()
        refreshHome = true
        settings = nil
        render()
        read()
    }

    private func wire(_ ui: ChatPanel) {
        ui.onClose = { [weak self, weak ui] in
            guard let self, let ui, ui === self.chat else { return }
            self.didClose()
        }
        ui.onListening = { [weak self, weak ui] listening in
            guard let self, let ui, ui === self.chat else { return }
            self.listening = listening
            self.render()
        }
        ui.onSend = { [weak self, weak ui] text in
            guard let self, let ui, ui === self.chat else { return }
            self.send(text)
        }
        ui.onOpen = { [weak self, weak ui] in if ui === self?.chat { self?.openHome() } }
        ui.onNewChat = { [weak self, weak ui] in
            guard let self, let ui, ui === self.chat, ui.canSwitchContext else { return }
            ui.contextFeedback("在 Orca 聊天标签栏点＋，选 \(self.id.title) 的独立对话和智能体，再回来刷新")
            self.openHome()
        }
        ui.onSelectChat = { [weak self, weak ui] key in if ui === self?.chat { self?.selectConversation(key) } }
        ui.onRefreshChats = { [weak self, weak ui] in if ui === self?.chat { self?.refreshConversations() } }
        ui.onSelectModel = { [weak self, weak ui] model in
            if ui === self?.chat { self?.modifySettings(modelID: model) }
        }
        ui.onSelectEffort = { [weak self, weak ui] effort in
            if ui === self?.chat { self?.modifySettings(effortID: effort) }
        }
    }

    private func ensurePanel() -> ChatPanel {
        if let chat { return chat }
        let ui = ChatPanel()
        wire(ui)
        chat = ui
        return ui
    }

    func toggleChat() {
        guard active else { return }
        if expanded { closeChat(); return }
        let ui = ensurePanel()
        invalidateRead()
        refreshHome = true
        ui.show(name: id.title, avatar: view.avatar, anchor: window.frame)
        render()
        read()
    }

    private func send(_ text: String) {
        guard !sending else { return }
        guard active, expanded, canSend, let home = snapshot.home, !home.isEmpty, let ui = chat else {
            chat?.delivery(message: "请等当前对话连接后再发送", accepted: false)
            return
        }
        sending = true
        invalidateRead()
        render()
        let destination = id, panel = ObjectIdentifier(ui)
        let op = BlockOperation { [weak self] in
            let receipt = OrcaBridge.send(text, to: destination, home: home, chatID: home)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sending = false
                guard let ui = self.chat, ObjectIdentifier(ui) == panel, self.currentID == home else { return }
                self.finishSend(receipt)
            }
        }
        op.qualityOfService = .userInitiated
        op.queuePriority = .veryHigh
        queue.addOperation(op)
    }

    private func finishSend(_ result: Delivery) {
        let message: String, accepted: Bool
        switch result {
        case .accepted(let text), .queued(let text): message = text; accepted = true
        case .rejected(let text), .uncertain(let text): message = text; accepted = false
        }
        // Deliver only to this instance, even if a different assistant is now on screen.
        chat?.delivery(message: message, accepted: accepted)
        guard active else { return }
        notice(message, pose: accepted ? .thinking : .oops)
        read()
    }

    func cancelNavigation() {
        view.cancelGesture()
        guard let request = openRequest else { return }
        request.cancel()
        openRequest = nil
        openingNative = false
        render()
    }

    @objc private func openNative() {
        guard active, openRequest == nil else { return }
        let op = BlockOperation(), target = id, route = currentID
        openingNative = true
        openRequest = op
        render()
        op.addExecutionBlock { [weak self, weak op] in
            guard op?.isCancelled == false else { return }
            let message = NativeOpen.open(target, chatID: route)
            DispatchQueue.main.async { [weak self, weak op] in
                guard let self, let op, self.openRequest === op else { return }
                self.openRequest = nil
                self.openingNative = false
                guard self.active else { return }
                if let message, !message.isEmpty { self.notice(message, pose: .reading) }
                else { self.render() }
            }
        }
        op.qualityOfService = .userInitiated
        op.queuePriority = .veryHigh
        queue.addOperation(op)
    }

    @objc private func openHome() {
        guard active, openRequest == nil else { return }
        let op = BlockOperation()
        openRequest = op
        render()
        let target = id, turn = ReplyReceipt.turn(snapshot), home = snapshot.home, route = currentID
        op.addExecutionBlock { [weak self, weak op] in
            guard op?.isCancelled == false else { return }
            let success = OrcaBridge.open(target, chatID: route)
            DispatchQueue.main.async { [weak self, weak op] in
                guard let self, let op, self.openRequest === op else { return }
                self.openRequest = nil
                guard self.active else { return }
                if success {
                    self.closeChat()
                    self.invalidateRead()
                    self.refreshHome = true
                    if home == self.snapshot.home { self.openedTurn = turn }
                    self.render()
                } else {
                    self.notice("无法打开当前对话，请检查 Orca", pose: .oops)
                }
                self.read()
            }
        }
        op.qualityOfService = .userInitiated
        op.queuePriority = .veryHigh
        queue.addOperation(op)
    }

    @objc private func toggleFromMenu() { onSelect?(self) }
    @objc private func hideFromMenu() { onHide?(self) }
    @objc private func resetOrigin() { place(reset: true) }
    @objc private func markRead(_ item: NSMenuItem) {
        if let turn = item.representedObject as? String { acknowledge(turn) }
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ selector: Selector? = nil) {
            let row = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            row.target = self
            row.isEnabled = selector != nil
        }
        add("在 Orca 中打开" + openingTitle, openRequest != nil ? nil : #selector(openHome))
        add(NativeOpen.title(for: id), openRequest != nil ? nil : #selector(openNative))
        menu.addItem(.separator())
        add(expanded ? "收起输入框" : "打开输入框", #selector(toggleFromMenu))
        if receipt.isUnread(snapshot), let turn = receipt.key {
            add("标为已读", #selector(markRead(_:)))
            menu.items.last?.representedObject = turn
        }
        add("刷新状态", #selector(read))
        menu.addItem(.separator())
        add("重置位置", #selector(resetOrigin))
        add("隐藏 " + id.title, #selector(hideFromMenu))
        return menu
    }
}

#if TESTING
private extension DesktopPet {
    // Exercise the real draft store and callback wiring without showing a
    // window or putting any operation on the live transport queue.
    func composeOffline(_ key: String, _ result: PetSnapshot) -> (ChatPanel, String, String, Bool) {
        precondition(!active && !expanded)
        if let ui = chat, currentID != key { switchComposer(from: ui, to: key) }
        let ui = ensurePanel()
        receive(result)
        updateContext()
        ui.update(status: current.label, detail: snapshot.detail, canSend: canSend)
        precondition(!ui.isVisible && queue.operationCount == 0)
        return (ui, receiptKey, contextMenu().items[0].title, receipt.isUnread(snapshot))
    }
}

@MainActor enum DesktopFixture {
    static func withRoutes(_ run: ((String, PetSnapshot) -> (ChatPanel, String, String, Bool)) -> Void) {
        let fixture = DesktopPet(id: .gpt, queue: OperationQueue())
        run(fixture.composeOffline)
    }

    static func withView(_ run: (PetView) -> Void) {
        let fixture = DesktopPet(id: .gpt, queue: OperationQueue())
        fixture.view.testOffscreen = true
        fixture.view.moved = nil
        withExtendedLifetime(fixture) { run(fixture.view) }
    }
}
#endif

@MainActor
private final class Desktop: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let queue = OperationQueue()
    private var pets: [DesktopPet] = []
    private var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "showDesktopPets") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showDesktopPets") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        queue.name = "PetDesk.Orca"
        queue.maxConcurrentOperationCount = 2
        pets = PetID.allCases.map { id in
            let pet = DesktopPet(id: id, queue: queue)
            // The newest press wins when moving rapidly between different pets.
            pet.view.onPress = { [weak self, weak pet] in
                guard let self, let pet else { return }
                for other in self.pets where other !== pet {
                    other.cancelNavigation()
                    other.closeChat()
                }
            }
            pet.onSelect = { [weak self] chosen in
                guard let self else { return }
                for other in self.pets where other !== chosen {
                    other.cancelNavigation()
                    other.closeChat()
                }
                chosen.toggleChat()
            }
            pet.onHide = { [weak self] chosen in
                chosen.selected = false
                self?.applyVisibility()
            }
            return pet
        }
        let image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "桌宠助手")
        image?.isTemplate = true
        status.button?.image = image
        status.button?.setAccessibilityLabel("桌宠助手")
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(connectionChange), name: name, object: nil)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            center.addObserver(self, selector: #selector(sleepChange), name: name, object: nil)
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(self, selector: #selector(resetPointers), name: name, object: nil)
        }
        applyVisibility()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        for pet in pets { pet.place() }
    }

    @objc private func resetPointers(_ note: Notification) {
        for pet in pets { pet.view.resetPointer() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Only the coordinated updater creates this lock. Do not interrupt a
        // conversation, speech recognition, a pending send, or a collapsed draft.
        let update = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("桌宠助手源码/.build/.update.lock")
        if FileManager.default.fileExists(atPath: update.path), pets.contains(where: { $0.busyForUpdate }) {
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        for pet in pets { pet.display(false) }
        queue.cancelAllOperations()
    }

    @objc private func connectionChange(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.stablyai.orca" else { return }
        for pet in pets { pet.connectionChanged() }
    }

    @objc private func sleepChange(_ note: Notification) {
        for pet in pets { pet.sleep(note.name == NSWorkspace.willSleepNotification) }
    }

    private func applyVisibility() {
        for pet in pets { pet.display(enabled && pet.selected) }
        let names = pets.filter { enabled && $0.selected }.map { $0.id.title }
        status.button?.toolTip = names.isEmpty ? "桌宠助手 · 已隐藏" : names.joined(separator: " · ")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func toggle(_ label: String, _ selected: Bool, _ action: Selector, pet: DesktopPet? = nil) {
            let item = menu.addItem(withTitle: label, action: action, keyEquivalent: "")
            item.state = selected ? .on : .off
            item.target = self
            item.representedObject = pet
        }
        toggle("显示桌宠", enabled, #selector(toggleAll))
        menu.addItem(.separator())
        for pet in pets {
            toggle(pet.id.title, pet.selected, #selector(toggleOne), pet: pet)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "重置桌宠位置", action: #selector(resetPositions), keyEquivalent: "").target = self
        menu.addItem(withTitle: "退出桌宠助手", action: #selector(quit), keyEquivalent: "").target = self
    }

    @objc private func toggleAll() {
        enabled.toggle()
        if enabled && !pets.contains(where: { $0.selected }) {
            for pet in pets { pet.selected = DesktopLayout.initial.contains(pet.id) }
        }
        applyVisibility()
    }
    @objc private func toggleOne(_ sender: NSMenuItem) {
        guard let pet = sender.representedObject as? DesktopPet else { return }
        pet.selected.toggle()
        applyVisibility()
    }
    @objc private func resetPositions() { for pet in pets { pet.place(reset: true) } }
    @objc private func quit() { NSApp.terminate(nil) }
}

struct DesktopHealth: Encodable {
    let reachable: Bool
    let state: String
    let hasReply: Bool

    init(_ snapshot: PetSnapshot) {
        reachable = snapshot.home?.isEmpty == false
        state = snapshot.state.rawValue
        hasReply = ReplyReceipt.turn(snapshot) != nil
    }

    static func report(read: (PetID) -> PetSnapshot) -> String {
        let rows = Dictionary(uniqueKeysWithValues: DesktopLayout.initial.map { ($0.title, DesktopHealth(read($0))) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(rows) else { return "{}" }
        return String(decoding: bytes, as: UTF8.self)
    }
}

#if !TESTING
@main
struct PetDeskMain {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--health-check") {
            print(DesktopHealth.report { OrcaBridge.read($0, includeOutput: false) })
            return
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let owner = Desktop()
        application.delegate = owner
        withExtendedLifetime(owner) { application.run() }
    }
}
#endif
