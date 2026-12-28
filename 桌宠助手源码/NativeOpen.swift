import AppKit
import Foundation
import SQLite3

/// The native menu action is separate from Orca focus, read receipts and delivery.
enum NativeOpen {
    static func client(for pet: PetID) -> DesktopClient {
        switch pet {
        case .gpt: return DesktopClient(name: "ChatGPT", identifier: "com.openai.codex")
        case .gemini, .claude: return DesktopClient(name: "Antigravity", identifier: "com.google.antigravity")
        case .deepseek: return DesktopClient(name: "DeepSeek Harness", identifier: "com.deepseek.dsh")
        }
    }

    static func title(for pet: PetID) -> String {
        switch pet {
        case .gpt: return "在 ChatGPT 中定位对话（未匹配仅打开应用）"
        case .gemini, .claude: return "仅打开 Antigravity（\(pet.title)）"
        case .deepseek: return "仅打开 DeepSeek Harness"
        }
    }

    /// Returns nil only for an accepted, exact thread link and a foreground client.
    static func open(_ pet: PetID, chatID: String? = nil) -> String? {
        let app = client(for: pet)
        guard !Thread.isMainThread, app.instances() != nil else { return "未找到唯一的 \(app.name) 客户端" }
        var link: URL?
        if pet == .gpt,
           let types = Bundle(url: app.url)?.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
           types.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains("codex") == true }) {
            let selected = OrcaBridge.read(pet, includeOutput: false, refreshHome: true, chatID: chatID).home
            if chatID == nil || chatID == selected { link = NativeThread.link(owner: selected) }
        }
        // DeepSeek Harness's dsh://open focuses only its main window. Neither
        // Antigravity role has a confirmed native route to its Orca conversation.
        guard let launched = app.request(link) else { return "未能打开 \(app.name)，请检查客户端" }
        guard app.foreground(launched, canReopen: link == nil) else { return "未确认 \(app.name) 已在前台" }
        if link == nil { return "仅打开 \(app.name)，未定位 \(pet.title) 对话" }
        return nil
    }
}

/// Fail closed on stale, remote, shared, ambiguous or reassigned sessions.
/// Never read transcript, prompt, token, title or credential fields.
enum NativeThread {
    private static let homeSQL = """
    SELECT DISTINCT json_extract(h.value,'$.handle.threadId') AS thread
    FROM agent_session_records AS r, json_each(r.record_json,'$.providerHandleChain') AS h
    WHERE r.session_id = ?1 AND json_extract(r.record_json,'$.sessionId') = ?1
      AND json_extract(r.record_json,'$.provider') = 'codex'
      AND json_extract(r.record_json,'$.location.executionHostId') = 'local'
      AND json_extract(r.record_json,'$.accountHome.variable') = 'CODEX_HOME'
      AND json_extract(r.record_json,'$.accountHome.path') = ?2
      AND json_extract(r.record_json,'$.stagedTargetSelection') IS NULL
      AND json_type(r.record_json,'$.providerHandleChain') = 'array'
      AND NOT EXISTS (
        SELECT 1 FROM json_each(r.record_json,'$.providerHandleChain') AS c
        WHERE json_extract(c.value,'$.handle.provider') IS NOT 'codex'
           OR json_type(c.value,'$.handle.threadId') IS NOT 'text'
           OR json_extract(c.value,'$.handle.threadId') IS NOT json_extract(h.value,'$.handle.threadId')
      )
      AND NOT EXISTS (
        SELECT 1 FROM agent_session_records AS s, json_each(s.record_json,'$.providerHandleChain') AS u
        WHERE s.session_id <> ?1
          AND json_extract(u.value,'$.handle.threadId') = json_extract(h.value,'$.handle.threadId')
      )
    LIMIT 2
    """
    private static let indexSQL = """
    SELECT rollout_path FROM threads WHERE id = ?1 AND archived = 0
      AND originator = 'orca_desktop' AND model_provider = 'openai' LIMIT 2
    """

    private static func query(_ db: OpaquePointer, _ sql: String, _ values: [String]) -> String? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement,
              sqlite3_stmt_readonly(statement) == 1 else { return nil }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, copy) == SQLITE_OK else { return nil }
        }
        guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_type(statement, 0) == SQLITE_TEXT,
              let text = sqlite3_column_text(statement, 0) else { return nil }
        let result = String(cString: text)
        guard result.utf8.count == sqlite3_column_bytes(statement, 0),
              sqlite3_step(statement) == SQLITE_DONE else { return nil }
        return result
    }

    private static func read(_ file: URL, _ sql: String, _ arguments: [String]) -> String? {
        let files = FileManager.default
        func exists(_ suffix: String) -> Bool { files.fileExists(atPath: file.path + suffix) }
        let wal = exists("-wal")
        // On macOS, the Orca data directory may be lowercase ("orca").
        // Resolve the filesystem's canonical case without accepting symlinks.
        guard file.resolvingSymlinksInPath().path.caseInsensitiveCompare(file.path) == .orderedSame,
              exists(""), !exists("-journal"),
              wal == exists("-shm") else { return nil }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        let uri = file.absoluteString + "?mode=ro&cache=private" + (wal ? "" : "&immutable=1")
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_PRIVATECACHE
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db,
              sqlite3_db_readonly(db, "main") == 1,
              let result = query(db, sql, arguments), !exists("-journal"),
              exists("-wal") == wal, exists("-shm") == wal else { return nil }
        return result
    }

    static func link(owner: String?) -> URL? {
        let base = FileManager.default.homeDirectoryForCurrentUser
        let codex = base.appendingPathComponent(".codex", isDirectory: true)
        let orca = base.appendingPathComponent("Library/Application Support/Orca/agent-session-domain.db")
        let index = codex.appendingPathComponent("state_5.sqlite")
        return resolve(owner: owner, codex: codex,
            lookup: { read(orca, homeSQL, [$0, codex.path]) },
            rollout: { read(index, indexSQL, [$0]) },
            localFile: { url in
                url.resolvingSymlinksInPath().path == url.path &&
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            })
    }

    static func resolve(owner: String?, codex: URL, lookup: (String) -> String?,
                        rollout: (String) -> String?, localFile: (URL) -> Bool) -> URL? {
        guard let owner, UUID(uuidString: owner)?.uuidString.lowercased() == owner,
              let thread = lookup(owner), UUID(uuidString: thread)?.uuidString.lowercased() == thread,
              let path = rollout(thread) else { return nil }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        guard path == file.path, path.hasPrefix(codex.path + "/sessions/"),
              file.lastPathComponent.hasPrefix("rollout-"), file.lastPathComponent.hasSuffix("-" + thread + ".jsonl"),
              localFile(file), lookup(owner) == thread else { return nil }
        return URL(string: "codex://threads/" + thread)
    }

    #if TESTING
    static func lookupForTests(_ db: OpaquePointer, _ owner: String, _ codex: String) -> String? {
        query(db, homeSQL, [owner, codex])
    }
    static func rolloutForTests(_ db: OpaquePointer, _ thread: String) -> String? {
        query(db, indexSQL, [thread])
    }
    #endif
}
