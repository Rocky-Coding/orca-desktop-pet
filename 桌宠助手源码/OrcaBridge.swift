import Foundation
import AppKit
import Darwin
import CryptoKit
import SQLite3

enum PetID: String, CaseIterable, Codable, Sendable {
    case gpt, gemini, deepseek, claude

    var title: String {
        switch self {
        case .gpt: return "GPT"
        case .gemini: return "Gemini"
        case .deepseek: return "DeepSeek"
        case .claude: return "Claude"
        }
    }

    var model: String {
        switch self {
        case .gpt: return "Codex"
        case .gemini: return "Gemini Neon"
        case .deepseek: return "DeepSeek Harness"
        case .claude: return "Claude Sonnet 5.5 · Antigravity"
        }
    }

    var names: [String] {
        #if !TESTING
        if let custom = UserDefaults.standard.string(forKey: "botName.\(rawValue)")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return [custom]
        }
        #endif
        switch self {
        case .gpt: return ["GPT", "白龙"]
        default: return [title]
        }
    }
}

enum PetState: String, Sendable {
    case unknown, idle, working, waiting, blocked, done

    var title: String {
        switch self {
        case .unknown: return "状态未知"
        case .idle: return "空闲"
        case .working: return "工作中"
        case .waiting: return "等你回复"
        case .blocked: return "需要处理"
        case .done: return "本轮结束"
        }
    }
}

struct PetChat: Equatable, Sendable {
    let id: String
    let title: String
    let isHome: Bool
}

struct PetSnapshot: Sendable {
    let state: PetState
    let home: String?
    let output: String?
    let detail: String
    // nil means this turn has no reliable Orca read mark. It is not "read".
    let unread: Bool?
    let replyKey: String?
    let activity: PetActivity?
    let outcome: PetActivity.Outcome?
    // nil means this poll did not request a chat list. Never infer a selection.
    let chats: [PetChat]?

    init(state: PetState, home: String?, output: String?, detail: String,
         unread: Bool? = nil, replyKey: String? = nil, activity: PetActivity? = nil,
         outcome: PetActivity.Outcome? = nil, chats: [PetChat]? = nil) {
        self.state = state
        self.home = home
        self.output = output
        self.detail = detail
        self.unread = unread
        self.replyKey = replyKey
        self.activity = state == .working ? activity : nil
        self.outcome = state == .done && replyKey == nil ? outcome : nil
        self.chats = chats
    }

    static let pending = PetSnapshot(state: .unknown, home: nil, output: nil, detail: "正在连接主对话")
}

enum Delivery: Sendable, Equatable {
    case accepted(String), queued(String), rejected(String), uncertain(String)
}

// All calls are synchronous. The UI runs them on background queues.
// Only the user's Send button invokes send. No timed retries or auto-approvals.
struct OrcaBridge {
    private static let client = PetBridgeClient(online: { OrcaProcess.running }, invoke: OrcaProcess.invoke,
                                               owned: OwnerChatProof.current,
                                               activity: { home in
                                                   guard !Thread.isMainThread else { return nil }
                                                   return PetActivity.current(home: home)
                                               }, outcome: { home, stamp in
                                                   guard !Thread.isMainThread else { return nil }
                                                   return PetActivity.outcome(home: home, observedAt: stamp)
                                               }, readMark: OrcaReadMarks.current)
    static var running: Bool { OrcaProcess.running }
    static func read(_ pet: PetID, includeOutput: Bool, refreshHome: Bool = false, chatID: String? = nil) -> PetSnapshot {
        client.read(pet, includeOutput: includeOutput, refreshHome: refreshHome, chatID: chatID)
    }
    static func chats(_ pet: PetID) -> [PetChat]? { client.chats(pet) }
    static func send(_ text: String, to pet: PetID, home: String, chatID: String? = nil) -> Delivery {
        client.send(text, to: pet, home: home, chatID: chatID)
    }
    static func open(_ pet: PetID, chatID: String? = nil) -> Bool {
        OrcaFront.open { client.open(pet, chatID: chatID) }
    }
}

// Orca lists teammates' side chats as well. Only accept a local owner's
// unshared session with an explicit matching owner stamp. No message queries.
enum OwnerChatProof {
    static func matches(_ db: OpaquePointer, session: String) -> Bool {
        let query = """
            SELECT CASE WHEN json_valid(acts_for)
                AND json_type(acts_for) = 'array' AND json_array_length(acts_for) = 1
                AND json_extract(acts_for,'$[0].kind') = 'owner'
                AND list_holder IS NULL AND triggered_by IS NULL THEN 1 ELSE 0 END
            FROM bot_conversation_acts_for WHERE session_id = ?1
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK, let statement,
              sqlite3_stmt_readonly(statement) == 1,
              sqlite3_bind_text(statement, 1, session, -1, copyText) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_int(statement, 0) == 1,
              sqlite3_step(statement) == SQLITE_DONE else { return false }
        return true
    }

    static func current(_ sessions: Set<String>) -> Set<String> {
        guard !sessions.isEmpty else { return [] }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Orca/orchestration.db")
        func exists(_ suffix: String) -> Bool { FileManager.default.fileExists(atPath: file.path + suffix) }
        let wal = exists("-wal")
        guard file.resolvingSymlinksInPath().path.caseInsensitiveCompare(file.path) == .orderedSame,
              exists(""), !exists("-journal"), wal == exists("-shm") else { return [] }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        let uri = file.absoluteString + "?mode=ro&cache=private" + (wal ? "" : "&immutable=1")
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_PRIVATECACHE
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db,
              sqlite3_db_readonly(db, "main") == 1 else { return [] }
        let result = sessions.filter {
            UUID(uuidString: $0)?.uuidString.lowercased() == $0 && matches(db, session: $0)
        }
        guard exists("-wal") == wal, exists("-shm") == wal, !exists("-journal") else { return [] }
        return result
    }
}

// The bundled CLI exposes a structured pane key, but no Home Chat read flag.
// Restrict the local lookup to the two JSON values for that exact owner pane.
enum OrcaReadMarks {
    static func unread(turn: Int64, acknowledged: Int64?, manual: Int64?) -> Bool? {
        guard turn > 0 else { return nil }
        if let acknowledged { return acknowledged < turn }
        return manual == turn ? true : nil
    }

    static func current(pane: String, turn: Int64) -> Bool? {
        guard turn > 0, pane.utf8.count <= 300,
              pane.range(of: #"\Astructured-agent-session-[A-Za-z0-9_-]+:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z"#,
                         options: .regularExpression) != nil else { return nil }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Orca/profiles/local-default/profile-state.db")
        let files = FileManager.default
        func exists(_ suffix: String) -> Bool { files.fileExists(atPath: url.path + suffix) }
        let wal = exists("-wal")
        guard exists(""), !exists("-journal"), wal == exists("-shm") else { return nil }
        // Never create a sidecar. When a live WAL already has its SHM, SQLite
        // must include its committed frames; immutable would silently miss them.
        let uri = url.absoluteString + "?mode=ro&cache=private" + (wal ? "" : "&immutable=1")
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_PRIVATECACHE
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db,
              sqlite3_db_readonly(db, "main") == 1 else { return nil }
        let sql = """
            SELECT json_extract(payload, ?1), json_extract(payload, ?2),
                   json_type(payload, ?1), json_type(payload, ?2)
              FROM profile_state_documents
             WHERE domain = 'ui' AND domain_version = 1
               AND json_type(payload, '$.acknowledgedAgentsByPaneKey') = 'object'
               AND json_type(payload, '$.manuallyUnreadTurnsByPaneKey') = 'object'
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, "$.acknowledgedAgentsByPaneKey.\"\(pane)\"", -1, copyText) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, "$.manuallyUnreadTurnsByPaneKey.\"\(pane)\"", -1, copyText) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return nil }
        var marks: [Int64?] = []
        for i in Int32(0)...1 {
            guard let type = sqlite3_column_text(statement, i + 2) else { marks.append(nil); continue }
            guard String(cString: type) == "integer", sqlite3_column_type(statement, i) == SQLITE_INTEGER,
                  sqlite3_column_int64(statement, i) >= 0 else { return nil }
            marks.append(sqlite3_column_int64(statement, i))
        }
        guard sqlite3_step(statement) == SQLITE_DONE,
              exists("-wal") == wal, exists("-shm") == wal, !exists("-journal") else { return nil }
        return unread(turn: turn, acknowledged: marks[0], manual: marks[1])
    }
}

// Only allow the Orca installation this companion is for. The command receives
// arguments verbatim, with no interpolated shell, paired host, or inherited bot identity.
enum OrcaProcess {
    static let url = URL(fileURLWithPath: "/Applications/Orca.app", isDirectory: true)
    static let identifier = "com.stablyai.orca"
    static let executable = url.appendingPathComponent("Contents/Resources/bin/orca")
    static var running: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == url.path
        }
    }

    static func invoke(_ args: [String]) -> Data? {
        guard running, Bundle(url: url)?.bundleIdentifier == identifier,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        let p = Process(), pipe = Pipe(), done = DispatchSemaphore(value: 0)
        p.executableURL = executable
        p.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        p.arguments = args + ["--json"]
        p.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "LANG": "en_US.UTF-8",
                         "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory()]
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardOutput = pipe
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        try? pipe.fileHandleForWriting.close()
        defer {
            try? pipe.fileHandleForReading.close()
            if p.isRunning {
                p.terminate()
                if done.wait(timeout: .now() + .milliseconds(250)) == .timedOut && p.isRunning {
                    _ = Darwin.kill(p.processIdentifier, SIGKILL)
                }
            }
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        let configuration = args.starts(with: ["agent", "models"]) || args.starts(with: ["bot", "set"])
        let deadline = DispatchTime.now() + .seconds(configuration ? 30 : (args.starts(with: ["agent", "send"]) ? 16 : 7))
        var bytes = Data(), chunk = [UInt8](repeating: 0, count: 16384)
        while DispatchTime.now() < deadline {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
            let ready = poll(&descriptor, 1, 120)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return nil }
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n == 0 {
                guard done.wait(timeout: deadline) == .success else { return nil }
                // Orca also writes structured errors to stdout on nonzero exit.
                return p.terminationStatus == 0 || args.starts(with: ["agent", "send"]) ? bytes : nil
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0, bytes.count + n <= 4 * 1024 * 1024 else { return nil }
            bytes.append(contentsOf: chunk.prefix(n))
        }
        return nil
    }
}

private struct Envelope<T: Decodable>: Decodable {
    struct Failure: Decodable { let code: String }
    let result: T?
    let error: Failure?
}

private struct Roster: Decodable {
    struct Bot: Decodable {
        let name, id: String
        struct Server: Decodable {}
        let server: Server?
    }
    let bots: [Bot]
}

private let wantsReply = CodingUserInfoKey(rawValue: "ownerReply")!

private struct Chats: Decodable {
    struct Chat: Decodable {
        let id: String
        let ownerHome: Bool
        let candidate: Bool
        let title: String
        let output: String?
        let lastActivityAt: Int64?
        enum Key: CodingKey { case id, home, homeOf, closed, title, lastSaid, lastActivityAt, shared, group, worker, isGroup, isShared }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            id = try c.decode(String.self, forKey: .id)
            let home = try c.decode(Bool.self, forKey: .home)
            let closed = try c.decode(Bool.self, forKey: .closed)
            // A teammate's homeOf is an object. Legacy Orca omitted this key on owner homes.
            let owner = !c.contains(.homeOf) || (try? c.decode(String.self, forKey: .homeOf)) == "owner"
            let excluded = [Key.shared, .isShared, .worker, .group, .isGroup].contains {
                c.contains($0) && (try? c.decode(Bool.self, forKey: $0)) != false
            }
            candidate = !closed && owner && !excluded
            ownerHome = home && candidate
            let raw = (try? c.decode(String.self, forKey: .title)) ?? ""
            let clean = raw.components(separatedBy: .controlCharacters).joined(separator: " ")
            title = String(clean.prefix(100)).trimmingCharacters(in: .whitespacesAndNewlines)
            lastActivityAt = candidate ? try? c.decode(Int64.self, forKey: .lastActivityAt) : nil
            output = candidate && decoder.userInfo[wantsReply] as? Bool == true
                ? try? c.decode(String.self, forKey: .lastSaid) : nil
        }
    }
    let bot: String
    let chats: [Chat]
}

private struct Status: Decodable {
    struct Place: Decodable {
        let orcaSessionId: String?
        let state: String?
        let updatedAt: Int64?
        let paneKey: String?
    }
    let orcaSessionId, kind: String
    let places: [Place]
}

private struct ChatPage: Decodable {
    struct Entry: Decodable {
        let reply: String?
        let shortened: Bool
        let assistant: Bool
        enum Key: CodingKey { case kind, role, text, shortened }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            assistant = (try? c.decode(String.self, forKey: .kind)) == "message"
                && (try? c.decode(String.self, forKey: .role)) == "assistant"
            guard assistant, decoder.userInfo[wantsReply] as? Bool == true else {
                reply = nil
                shortened = false
                return
            }
            reply = try? c.decode(String.self, forKey: .text)
            shortened = (try? c.decode(Bool.self, forKey: .shortened)) ?? false
        }
    }
    let orcaSessionId, kind, source: String
    let entries: [Entry]
    let state: String?
}

private struct Focus: Decodable {
    let bot, chatId: String
    let focused: Bool
}

private struct Sent: Decodable {
    struct Receipt: Decodable { let kind, orcaSessionId, requestId, delivery: String }
    let status: String
    let receipt: Receipt?
}

// Caches contain only identifiers, never prompts or replies. A fresh owner-home
// lookup is mandatory before every Send/Open and when opening the input panel.
final class PetBridgeClient: @unchecked Sendable {
    private typealias OwnerChat = (home: String, reply: String?, activity: Int64?)
    private typealias Probe = (state: PetState, observed: Int64?, pane: String?)
    private let online: () -> Bool
    private let invoke: ([String]) -> Data?
    private let owned: (Set<String>) -> Set<String>
    private let activity: (String) -> PetActivity?
    private let outcome: (String, Int64?) -> PetActivity.Outcome?
    private let readMark: (String, Int64) -> Bool?
    private let lock = NSLock()
    private var pinned: [PetID: String] = [:]
    private var recentHomes: [PetID: (id: String, until: DispatchTime)] = [:]
    private var nextRosterRefresh: DispatchTime = .now()
    private var verified: [PetID: String] = [:]
    private typealias Confirmation = (home: String, key: String, observed: Int64?, turn: Int64)
    private var confirmed: [PetID: Confirmation] = [:]

    init(online: @escaping () -> Bool, invoke: @escaping ([String]) -> Data?,
         owned: @escaping (Set<String>) -> Set<String> = { _ in [] },
         activity: @escaping (String) -> PetActivity? = { _ in nil },
         outcome: @escaping (String, Int64?) -> PetActivity.Outcome? = { _, _ in nil },
         readMark: @escaping (String, Int64) -> Bool? = { _, _ in nil }) {
        self.online = online
        self.invoke = invoke
        self.owned = owned
        self.activity = activity
        self.outcome = outcome
        self.readMark = readMark
    }

    private func fetch<T: Decodable>(_ type: T.Type, _ args: [String], output: Bool = false) -> T? {
        let decoder = JSONDecoder()
        decoder.userInfo[wantsReply] = output
        guard let data = invoke(args), let env = try? decoder.decode(Envelope<T>.self, from: data),
              env.error == nil else { return nil }
        return env.result
    }

    private static func identifier(_ id: String) -> Bool {
        id.utf8.count <= 220 && id.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_-]*\z"#, options: .regularExpression) != nil
    }

    private static func session(_ raw: String) -> String? {
        var id = raw
        for prefix in ["chat:", "orca_session_id:"] where id.hasPrefix(prefix) { id.removeFirst(prefix.count) }
        return identifier(id) && !id.hasPrefix("bot-group-") ? id : nil
    }

    private func address(_ pet: PetID, fresh: Bool = false) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if fresh || DispatchTime.now() >= nextRosterRefresh {
            verified.removeAll()
            let bots = fetch(Roster.self, ["bot", "list"])?.bots.filter { $0.server == nil } ?? []
            for target in PetID.allCases {
                let matches = bots.filter { target.names.contains($0.name) }
                guard matches.count == 1, let bot = matches.first, Self.identifier(bot.id),
                      bots.filter({ $0.id == bot.id }).count == 1,
                      pinned[target] == nil || pinned[target] == bot.id else { continue }
                pinned[target] = bot.id
                verified[target] = bot.id
            }
            nextRosterRefresh = .now() + .seconds(bots.isEmpty ? 4 : 60)
        }
        return verified[pet]
    }

    private struct Catalog {
        let choices: [PetChat]
        let rows: [String: Chats.Chat]
        func resolve(_ chatID: String?) -> OwnerChat? {
            guard let target = chatID ?? choices.first?.id, let row = rows[target] else { return nil }
            return (target, row.output, row.lastActivityAt)
        }
    }

    private func catalog(_ pet: PetID, id: String, output: Bool, sides: Bool) -> Catalog? {
        let rows = fetch(Chats.self, ["bot", "chats", "--bot", id], output: output)
        let owner = rows?.chats.filter(\.ownerHome) ?? []
        let grouped = Dictionary(grouping: rows?.chats ?? [], by: { Self.session($0.id) })
        guard let rows, pet.names.contains(rows.bot), owner.count == 1,
              let first = owner.first, let home = Self.session(first.id), grouped[home]?.count == 1 else {
            lock.lock()
            recentHomes[pet] = nil
            nextRosterRefresh = .now()
            lock.unlock()
            return nil
        }
        lock.lock()
        recentHomes[pet] = (home, .now() + .seconds(18))
        lock.unlock()
        var choices = [PetChat(id: home, title: "主对话", isHome: true)]
        var verified = [home: first]
        if sides {
            let candidates = rows.chats.compactMap { row -> String? in
                guard row.candidate, !row.ownerHome, let key = Self.session(row.id),
                      grouped[key]?.count == 1 else { return nil }
                return key
            }
            let valid = owned(Set(candidates))
            var used = Set(["主对话"])
            for key in candidates where valid.contains(key) {
                guard let row = grouped[key]?.first else { continue }
                let base = row.title.isEmpty ? "未命名对话" : row.title
                var title = base, n = 1
                while !used.insert(title).inserted { n += 1; title = "\(base)（\(n)）" }
                choices.append(PetChat(id: key, title: title, isHome: false))
                verified[key] = row
            }
        }
        return Catalog(choices: choices, rows: verified)
    }

    func chats(_ pet: PetID) -> [PetChat]? {
        guard online(), let bot = address(pet, fresh: true) else { return nil }
        return catalog(pet, id: bot, output: false, sides: true)?.choices
    }

    private func resolve(_ pet: PetID, id: String, chatID: String? = nil) -> OwnerChat? {
        catalog(pet, id: id, output: false, sides: chatID != nil)?.resolve(chatID)
    }

    private func recent(_ pet: PetID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let cached = recentHomes[pet], cached.until > .now() else { return nil }
        return cached.id
    }

    private func state(_ home: String) -> Probe {
        guard let info = fetch(Status.self, ["agent", "show", "orca_session_id:" + home]),
              info.kind == "chat", Self.session(info.orcaSessionId) == home,
              !info.places.isEmpty else { return (.unknown, nil, nil) }
        let states = info.places.map { place -> PetState in
            if let id = place.orcaSessionId, Self.session(id) != home { return .unknown }
            return PetState(rawValue: place.state ?? "") ?? .unknown
        }
        guard let first = states.first, states.allSatisfy({ $0 == first }) else { return (.unknown, nil, nil) }
        // Orca can show a resumed chat more than once. An ambiguous pane must
        // never borrow another tab's read state.
        let panes = Set(info.places.map(\.paneKey))
        let pane = panes.count == 1 ? info.places.first?.paneKey : nil
        return (first, info.places.compactMap(\.updatedAt).max(), pane)
    }

    private func page(_ home: String, preview: Bool) -> ChatPage? {
        let args = ["agent", "read", "orca_session_id:" + home, "--limit", preview ? "8" : "1"]
        guard let page = fetch(ChatPage.self, args, output: preview),
              page.kind == "chat", page.source == "chat", Self.session(page.orcaSessionId) == home else {
            return nil
        }
        return page
    }

    private static func turnKey(bot: String, chat: OwnerChat) -> String? {
        // lastActivityAt is the stored turn's time. Never key on the volatile
        // agent.show observation time or the message (identical replies recur).
        guard let stamp = chat.activity, stamp > 0 else { return nil }
        let version = "v1\u{0}" + bot + "\u{0}" + chat.home + "\u{0}" + String(stamp)
        return SHA256.hash(data: Data(version.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func lastConfirmation(_ pet: PetID) -> Confirmation? {
        lock.lock()
        defer { lock.unlock() }
        return confirmed[pet]
    }

    private func confirm(_ pet: PetID, home: String, key: String, observed: Int64?, turn: Int64) {
        lock.lock()
        confirmed[pet] = (home, key, observed, turn)
        lock.unlock()
    }

    private static func preview(_ text: String?, clipped: Bool) -> String? {
        guard var value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: #"(?is)<(think|thinking|reasoning|analysis)\b[^>]*>.*?(?:</\1\s*>|\z)"#,
                                           with: "", options: .regularExpression)
                     .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value.range(of: #"(?i)</?(?:think|thinking|reasoning|analysis)\b"#, options: .regularExpression) == nil else { return nil }
        return clipped || value.count > 1200 ? String(value.prefix(1200)) + "…\n完整回复请在 Orca 查看" : value
    }

    func read(_ pet: PetID, includeOutput: Bool, refreshHome: Bool = false, chatID: String? = nil) -> PetSnapshot {
        var choices: [PetChat]?
        func unavailable(_ detail: String) -> PetSnapshot {
            PetSnapshot(state: .unknown, home: nil, output: nil, detail: detail, chats: choices)
        }
        guard online() else { return unavailable("Orca 未运行") }
        guard let bot = address(pet, fresh: refreshHome) else { return unavailable("未找到唯一的本机助手") }
        var chat: OwnerChat
        // Opening the input panel needs a current destination, never a preview.
        let recentlyVerified = includeOutput || refreshHome ? nil : recent(pet)
        let cached = chatID == nil || chatID == recentlyVerified ? recentlyVerified : nil
        if let home = cached { chat = (home, nil, nil) }
        else {
            let list = catalog(pet, id: bot, output: includeOutput, sides: refreshHome || chatID != nil)
            if refreshHome || chatID != nil { choices = list?.choices }
            guard let resolved = list?.resolve(chatID) else {
                return unavailable(chatID == nil ? "暂时无法确认本人主对话" : "当前对话不可用，请刷新或切回主对话")
            }
            chat = resolved
        }
        let probe = state(chat.home), status = probe.state
        let previous = lastConfirmation(pet)
        var key: String?
        if status == .done, cached != nil {
            // A cached address is not a turn. Reuse proof only during the short
            // address TTL and only when Orca reports the very same observation.
            if let previous, previous.home == chat.home, previous.observed != nil,
               probe.observed == previous.observed {
                key = previous.key
                chat.activity = previous.turn
            } else if let fresh = resolve(pet, id: bot), fresh.home == chat.home {
                chat = fresh
            } else {
                return unavailable("主对话可能已变更，正在刷新")
            }
        }

        // Orca clips lastSaid at 280 UTF-16 units (or 279 at a surrogate pair).
        let clipped = (chat.reply?.utf16.count ?? 0) >= 279
        let empty = chat.reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        let wantsPage = includeOutput && (clipped || empty || status == .working)
        let candidate = status == .done ? Self.turnKey(bot: bot, chat: chat) : nil
        let needsProof = candidate != nil && candidate != previous?.key
        let tail = wantsPage || needsProof ? page(chat.home, preview: wantsPage) : nil
        if let candidate, let turn = chat.activity {
            // agent.show also ends failed and cancelled turns with "done".
            // agent.read only reports done for a successful final assistant message.
            if candidate == previous?.key || (tail?.state == "done" && tail?.entries.last?.assistant == true) {
                key = candidate
                confirm(pet, home: chat.home, key: candidate, observed: probe.observed, turn: turn)
            }
        }
        var reply: String?
        if includeOutput {
            if let entry = tail?.entries.last(where: { $0.reply != nil }) {
                reply = Self.preview(entry.reply, clipped: entry.shortened)
            } else {
                reply = Self.preview(chat.reply, clipped: clipped)
            }
        }
        let detail: String
        let name = chatID == nil || choices?.first?.id == chat.home ? "主对话" : "当前对话"
        switch status {
        case .unknown: detail = "已找到\(name)，Orca 暂未报告状态"
        case .blocked, .waiting: detail = "请到 Orca 查看待确认事项"
        default: detail = includeOutput && reply == nil ? "\(name)暂无可显示的回复" : "Orca " + name
        }
        // A settled bot chat's lastActivityAt and its turnDone.at both come
        // from statusStartedAt. Acknowledgements may change while it stays done.
        var unread: Bool?
        if key != nil, let pane = probe.pane, let turn = chat.activity {
            unread = readMark(pane, turn)
        }
        let action = status == .working ? activity(chat.home) : nil
        let terminal = status == .done && key == nil ? outcome(chat.home, chat.activity) : nil
        return PetSnapshot(state: status, home: chat.home, output: reply, detail: detail,
                           unread: unread, replyKey: key, activity: action, outcome: terminal, chats: choices)
    }

    func open(_ pet: PetID, chatID: String? = nil) -> Bool {
        guard online(), let bot = address(pet, fresh: true), let chat = resolve(pet, id: bot, chatID: chatID),
              let focus = fetch(Focus.self, ["bot", "chats", "open", chat.home, "--bot", bot, "--focus"]) else { return false }
        return focus.focused && pet.names.contains(focus.bot) && Self.session(focus.chatId) == chat.home
    }

    func send(_ text: String, to pet: PetID, home: String, chatID: String? = nil) -> Delivery {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.utf8.contains(0) else { return .rejected("请输入有效文本") }
        guard text.utf8.count <= 64 * 1024 else { return .rejected("消息过长，请在 Orca 中发送") }
        guard !["/clear", "/new", "/compact"].contains(trimmed.lowercased()) else {
            return .rejected("会话命令请在 Orca 中操作")
        }
        guard online() else { return .rejected("Orca 未运行，未发送") }
        guard let bot = address(pet, fresh: true), let chat = resolve(pet, id: bot, chatID: chatID), chat.home == home else {
            return .rejected("当前对话已变更或不可用，未发送。请刷新")
        }
        // --text= captures the whole value as one argument, including a leading
        // "--", quotes and line breaks. Never steer, retry, or auto-answer a prompt.
        let args = ["agent", "send", "--id=orca_session_id:" + home, "--text=" + text]
        let unknown = Delivery.uncertain("回执未确认，请先到 Orca 核对，避免重复发送")
        guard let bytes = invoke(args), let env = try? JSONDecoder().decode(Envelope<Sent>.self, from: bytes) else {
            return unknown
        }
        if let failure = env.error {
            switch failure.code {
            case "invalid_argument", "agent_unknown", "agent_invalid_id", "agent_unavailable", "agent_send_unkeyed",
                 "agent_provider_id", "agent_terminal_handle", "agent_terminal_unsupported", "method_not_found",
                 "runtime_access_denied", "structured_agent_session_unsupported":
                return .rejected("Orca 未接受消息，请检查主对话")
            default: return unknown
            }
        }
        if env.result?.status == "refused" { return .rejected("Orca 已拒绝本次发送") }
        guard env.result?.status == "accepted", let receipt = env.result?.receipt,
              receipt.kind == "chat", !receipt.requestId.isEmpty,
              Self.session(receipt.orcaSessionId) == home else { return unknown }
        switch receipt.delivery {
        case "admitted_queued": return .queued("已排队，当前任务结束后处理")
        case "admitted_submitted": return .accepted("Orca 已接收")
        default: return unknown
        }
    }
}
