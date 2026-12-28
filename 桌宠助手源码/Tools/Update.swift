import AppKit
import CoreGraphics
import Darwin

// A one-shot updater. Never change preferences or terminate processes by name.
let fm = FileManager.default
let source = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
let target = source.deletingLastPathComponent().appendingPathComponent("桌宠助手.app")
let work = source.appendingPathComponent(".build")
let stage = work.appendingPathComponent("Package.app")
let identifier = "local.orca.petdesk"
let executable = "Contents/MacOS/PetDesk"
let roles = ["gpt", "gemini", "deepseek", "claude"]
let mode = CommandLine.arguments.dropFirst().first ?? "--check"

struct Problem: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

struct Build: Equatable {
    let version: String
    let signature: String
    var label: String { "\(version) · \(signature.prefix(12))" }
}

func codesign(_ arguments: [String]) throws -> String {
    let tool = Process(), pipe = Pipe()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    tool.arguments = arguments
    tool.standardOutput = pipe
    tool.standardError = pipe
    try tool.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw Problem("签名验证失败。\(output)") }
    return output
}

func verified(_ app: URL) throws -> Build {
    let info = app.appendingPathComponent("Contents/Info.plist")
    let binary = app.appendingPathComponent(executable)
    guard [app, info, binary].allSatisfy({ $0.path == $0.resolvingSymlinksInPath().path }),
          fm.isExecutableFile(atPath: binary.path),
          let data = try? Data(contentsOf: info),
          let meta = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          meta["CFBundleIdentifier"] as? String == identifier,
          meta["CFBundleExecutable"] as? String == "PetDesk",
          let version = meta["CFBundleShortVersionString"] as? String, !version.isEmpty,
          let number = meta["CFBundleVersion"] as? String, !number.isEmpty else {
        throw Problem("应用路径、标识、版本或可执行文件不符。\(app.path)")
    }
    _ = try codesign(["--verify", "--deep", "--strict", app.path])
    let lines = try codesign(["--display", "--verbose=4", app.path]).components(separatedBy: "\n")
    guard lines.contains("Identifier=" + identifier),
          let code = lines.first(where: { $0.hasPrefix("CDHash=") }), code.count > 18 else {
        throw Problem("无法核对应用签名标识。")
    }
    return Build(version: "\(version) (\(number))", signature: String(code.dropFirst(7)))
}

func prepared() throws -> Build {
    let build = try verified(stage)
    let output = stage.appendingPathComponent(executable)
    let built = try output.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    let tests = ["BridgeTests", "ChatPanelTests", "DesktopTests", "NativeOpenTests", "ModelControlTests", "PetActivityTests"]
    let files = ["ChatPanel.swift", "Desktop.swift", "OrcaBridge.swift", "Voice.swift", "Info.plist",
                 "OrcaFront.swift", "PetActivity.swift", "NativeOpen.swift", "ModelControl.swift", "build.sh"] + tests.map { $0 + ".swift" }
    for file in files {
        let modified = try source.appendingPathComponent(file).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard let built, let modified, modified <= built else {
            throw Problem("暂存包早于 \(file)，请直接执行 ./update.sh 重新构建。")
        }
    }
    guard fm.contentsEqual(atPath: "Info.plist", andPath: stage.appendingPathComponent("Contents/Info.plist").path),
          tests.allSatisfy({ fm.isExecutableFile(atPath: work.appendingPathComponent($0).path) }) else {
        throw Problem("暂存包不完整，请执行 ./update.sh 重新构建。")
    }
    return build
}

func matchingApp() throws -> NSRunningApplication? {
    let matches = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { !$0.isTerminated }
    guard matches.count <= 1, matches.allSatisfy({
        $0.bundleURL?.standardizedFileURL.path == target.path &&
        $0.executableURL?.standardizedFileURL.path == target.appendingPathComponent(executable).path
    }) else { throw Problem("发现同标识的其他副本，无法唯一确定目标。未操作其他进程。") }
    return matches.first
}

struct Windows {
    var pets = 0
    var chat = false
    init(_ app: NSRunningApplication) throws {
        guard let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] else {
            throw Problem("暂时无法检查桌宠窗口。")
        }
        for w in all where (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = b["Width"], let height = b["Height"],
                  (w[kCGWindowLayer as String] as? NSNumber)?.int32Value == CGWindowLevelForKey(.floatingWindow) else { continue }
            if abs(width - 122) <= 1 && abs(height - 122) <= 1 { pets += 1 }
            if width >= 240 && height >= 110 { chat = true }
        }
    }
}

struct Layout {
    let preferences: NSDictionary
    let count: Int
    init() {
        let values = UserDefaults.standard.persistentDomain(forName: identifier) ?? [:]
        let keys = ["showDesktopPets"] + roles.flatMap { ["visible." + $0, "position." + $0] }
        preferences = values.filter { keys.contains($0.key) } as NSDictionary
        let visible = roles.filter { values["visible." + $0] as? Bool ?? ($0 != "claude") }
        count = values["showDesktopPets"] as? Bool == false ? 0 : visible.count
    }
}

@MainActor func quitIfSafe(_ app: NSRunningApplication) async throws {
    guard try matchingApp()?.processIdentifier == app.processIdentifier else {
        throw Problem("进程已变化，请稍后重试。")
    }
    guard try !Windows(app).chat else {
        throw Problem("聊天窗仍在使用，已保留原应用。请先结束听写、处理草稿并收起聊天窗。")
    }
    guard app.terminate() else { throw Problem("应用暂时无法安全退出。请检查草稿、听写和待回执消息。") }
    for _ in 0..<64 {
        try await Task.sleep(nanoseconds: 125_000_000)
        if app.isTerminated, try matchingApp() == nil { return }
    }
    throw Problem("应用未同意退出。请检查收起窗口中的草稿、听写及待回执消息。未强制终止。")
}

@MainActor func startAndCheck(_ expected: Build, _ layout: Layout) async throws {
    guard try verified(target) == expected, try matchingApp() == nil else {
        throw Problem("启动前应用版本或进程发生变化。")
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.allowsRunningApplicationSubstitution = false
    config.promptsUserIfNeeded = false
    let app = try await NSWorkspace.shared.openApplication(at: target, configuration: config)
    var stable = 0
    for _ in 0..<60 {
        try await Task.sleep(nanoseconds: 200_000_000)
        if app.isTerminated { throw Problem("启动时进程已退出。") }
        guard app.isFinishedLaunching, try matchingApp()?.processIdentifier == app.processIdentifier else { continue }
        let windows = try Windows(app)
        stable = windows.pets == layout.count ? stable + 1 : 0
        if stable >= 5 {
            guard Layout().preferences == layout.preferences else { throw Problem("显隐或位置设置出现变化。") }
            guard try verified(target) == expected else { throw Problem("运行版本与签名不符。") }
            print("已核对 \(expected.label)，进程 \(app.processIdentifier)，可见角色 \(windows.pets) 个，四位助手的位置及显隐偏好保持一致。")
            return
        }
    }
    throw Problem("桌宠没有在预期时间内恢复 \(layout.count) 个可见角色窗口。")
}

func swap(_ slot: URL) throws {
    guard try matchingApp() == nil else { throw Problem("目标应用仍在运行。") }
    guard renamex_np(target.path, slot.path, UInt32(RENAME_SWAP)) == 0 else {
        throw Problem("无法原子交换应用包。\(String(cString: strerror(errno)))")
    }
}

@MainActor func run() async throws {
    let required = ["Info.plist", "build.sh", "OrcaBridge.swift"]
    guard required.allSatisfy({ fm.fileExists(atPath: source.appendingPathComponent($0).path) }),
          source.resolvingSymlinksInPath().path == source.path, work.resolvingSymlinksInPath().path == work.path else {
        throw Problem("仅允许在完整的桌宠助手源码目录内运行。")
    }
    let original = try verified(target)
    let running = try matchingApp()
    let layout = Layout()
    print("已安装 \(original.label)，偏好显示 \(layout.count) 个角色。")
    if let app = running {
        let status = try Windows(app)
        print("进程 \(app.processIdentifier)，可见角色 \(status.pets) 个，聊天窗\(status.chat ? "已打开" : "已收起")。")
    }
    if mode == "--check" { return }
    let candidate = try prepared()
    print("待更新 \(candidate.label)。")
    if mode == "--verify" { return }
    guard mode == "--install", fm.fileExists(atPath: work.appendingPathComponent(".update.lock").path) else {
        throw Problem("请使用 ./update.sh 执行更新。")
    }
    let backup = work.appendingPathComponent("Previous-\(Int(Date().timeIntervalSince1970))-\(getpid()).app")
    var exchanged = false
    if let app = running {
        let state = try Windows(app)
        guard state.pets == layout.count else { throw Problem("可见角色和偏好尚未同步，暂缓更新。") }
        try await quitIfSafe(app)
    }
    do {
        guard try matchingApp() == nil, try verified(target) == original else { throw Problem("应用已变化，停止更新。") }
        try fm.copyItem(at: stage, to: backup)
        guard try verified(backup) == candidate else { throw Problem("待更新文件已变动。") }
        try swap(backup)
        exchanged = true
        print("上一版保存在 \(backup.path)")
        try await startAndCheck(candidate, layout)
    } catch {
        let reason = error
        do {
            if exchanged {
                if let newApp = try matchingApp() { try await quitIfSafe(newApp) }
                guard try verified(backup) == original else { throw Problem("上一版签名不符。") }
                try swap(backup)
            }
            if running != nil { try await startAndCheck(original, layout) }
        } catch {
            throw Problem("更新失败。\(reason) 自动恢复未完成。\(error) 未强制退出。请核对 \(target.path) 与 \(backup.path)。")
        }
        throw Problem("更新失败，已恢复原版本。\(reason)")
    }
}

do { try await run() }
catch {
    FileHandle.standardError.write(Data("桌宠更新未完成。\(error)\n".utf8))
    exit(1)
}
