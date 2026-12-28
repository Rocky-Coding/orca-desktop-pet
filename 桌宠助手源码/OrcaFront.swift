import AppKit
import CoreGraphics
import Foundation

/// Explicit menu/navigation actions only. Never call this from a background poll.
struct DesktopClient {
    let name: String
    let identifier: String
    var url: URL { URL(fileURLWithPath: "/Applications/\(name).app", isDirectory: true) }
    private var binary: URL { url.appendingPathComponent("Contents/MacOS/" + name) }

    private func matches(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && app.bundleIdentifier == identifier &&
        app.bundleURL?.standardizedFileURL.path == url.path &&
        app.executableURL?.standardizedFileURL.path == binary.path
    }

    /// [] means the expected application is installed and stopped.
    /// nil means the identity is ambiguous or installation is missing.
    func instances() -> [NSRunningApplication]? {
        guard url.resolvingSymlinksInPath().path == url.path,
              binary.resolvingSymlinksInPath().path == binary.path,
              Bundle(url: url)?.bundleIdentifier == identifier,
              FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { !$0.isTerminated }
        return apps.count <= 1 && apps.allSatisfy(matches) ? apps : nil
    }

    private final class Request: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var opened: NSRunningApplication?
        func finish(_ app: NSRunningApplication?, _ error: Error?) {
            if error == nil { opened = app }
            done.signal()
        }
    }

    /// The caller is a worker. AppKit always gets the main queue, and the target
    /// path is explicit even when several applications claim the same URL scheme.
    func request(_ link: URL? = nil) -> NSRunningApplication? {
        guard !Thread.isMainThread, instances() != nil else { return nil }
        let request = Request()
        DispatchQueue.main.async {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.allowsRunningApplicationSubstitution = false
            configuration.promptsUserIfNeeded = false
            configuration.addsToRecentItems = false
            if let link {
                NSWorkspace.shared.open([link], withApplicationAt: self.url,
                    configuration: configuration, completionHandler: request.finish)
            } else {
                NSWorkspace.shared.openApplication(at: self.url, configuration: configuration,
                    completionHandler: request.finish)
            }
        }
        guard request.done.wait(timeout: .now() + 12) == .success,
              let app = request.opened, matches(app) else { return nil }
        return app
    }

    private func regularWindow(_ app: NSRunningApplication) -> Bool {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        return rows.contains { row in
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = row[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (bounds["Width"] ?? 0) >= 300 && (bounds["Height"] ?? 0) >= 180
        }
    }

    func waitForLaunch(_ app: NSRunningApplication) -> Bool {
        for _ in 0..<100 {
            guard matches(app) else { return false }
            if app.isFinishedLaunching && regularWindow(app) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func inFront(_ app: NSRunningApplication) -> Bool {
        matches(app) && app.isFinishedLaunching && !app.isHidden &&
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier && regularWindow(app)
    }

    /// Require a real, restored client window. A "focused" chat in a minimized
    /// Electron window is insufficient. Never unminimize via synthetic keys.
    func foreground(_ app: NSRunningApplication, canReopen: Bool) -> Bool {
        guard !Thread.isMainThread, matches(app) else { return false }
        if !inFront(app) {
            DispatchQueue.main.sync {
                if app.isHidden { _ = app.unhide() }
                _ = app.activate(options: [.activateAllWindows])
            }
        }
        var consecutive = 0
        for step in 0..<38 {
            guard matches(app) else { return false }
            if step == 6 && canReopen && !inFront(app) {
                guard instances()?.first?.processIdentifier == app.processIdentifier,
                      request()?.processIdentifier == app.processIdentifier else { return false }
            }
            consecutive = inFront(app) ? consecutive + 1 : 0
            if consecutive >= 2 { return true }
            Thread.sleep(forTimeInterval: 0.08)
        }
        return false
    }
}

enum OrcaFront {
    static func open(_ focus: () -> Bool) -> Bool {
        guard !Thread.isMainThread else { return false }
        let client = DesktopClient(name: "Orca", identifier: "com.stablyai.orca")
        guard let instances = client.instances() else { return false }
        let app: NSRunningApplication
        if let running = instances.first, running.isFinishedLaunching {
            app = running
        } else {
            guard let started = instances.first ?? client.request(), client.waitForLaunch(started) else { return false }
            app = started
            // Allow Orca to bind its local control channel after window creation.
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard client.instances()?.first?.processIdentifier == app.processIdentifier, focus() else { return false }
        return client.foreground(app, canReopen: true)
    }
}

#if ORCA_FRONT_QA
@main private struct FrontCheck {
    @MainActor static func main() {
        guard CommandLine.arguments.count == 2, let pet = PetID.allCases.first(where: {
            $0.title == CommandLine.arguments[1]
        }) else { exit(2) }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = OrcaBridge.open(pet)
            print(ok ? "主会话定位及前台窗口已核实" : "未能确认主会话或前台窗口")
            exit(ok ? 0 : 1)
        }
        application.run()
    }
}
#endif
