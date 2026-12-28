import Foundation
import SQLite3

/// Only called for a validated local owner Home Chat. Its status is obtained
/// separately by OrcaBridge. Never read tool arguments, messages or reasoning.
enum PetActivity: String, Sendable {
    case thinking, reading, writing, searching, delegating
    enum Outcome: String, Sendable { case failed, cancelled }

    static func current(home: String) -> PetActivity? {
        withJournal(home: home) { active(in: $0, home: home) }
    }

    static func outcome(home: String, observedAt: Int64? = nil) -> Outcome? {
        withJournal(home: home) { terminal(in: $0, home: home, observedAt: observedAt) }
    }

    private static func valid(_ home: String) -> Bool {
        home.utf8.count <= 220 && !home.hasPrefix("bot-group-") &&
        home.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_-]*\z"#, options: .regularExpression) != nil
    }

    private static func withJournal<T>(home: String, query: (OpaquePointer) -> T?) -> T? {
        guard valid(home) else { return nil }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Orca/agent-session-domain.db")
        func exists(_ suffix: String) -> Bool { FileManager.default.fileExists(atPath: url.path + suffix) }
        let wal = exists("-wal")
        // A partial sidecar set can mean a checkpoint is racing us. Do not
        // create a sidecar or bypass an active WAL by opening it immutable.
        guard exists(""), wal == exists("-shm"), !exists("-journal") else { return nil }
        let uri = url.absoluteString + "?mode=ro&cache=private" + (wal ? "" : "&immutable=1")
        var connection: OpaquePointer?
        defer { if let connection { sqlite3_close(connection) } }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_PRIVATECACHE
        guard sqlite3_open_v2(uri, &connection, flags, nil) == SQLITE_OK,
              let db = connection, sqlite3_db_readonly(db, "main") == 1 else { return nil }
        let value = query(db)
        guard wal == exists("-wal"), wal == exists("-shm"), !exists("-journal") else { return nil }
        return value
    }

    // Select the newest boundary BEFORE testing whether it can describe an
    // activity. A clear, interruption or blank turn must hide all prior work.
    // Only the boundary has a turn_id. Its children use turn_item_id instead.
    private static let currentTurn = """
        WITH head AS (
            SELECT session_id, epoch, derived_turn_item_id, last_sequence, highest_fence
              FROM journal_chat_state
             WHERE session_id = ?1 AND epoch IS NOT NULL
               AND (SELECT user_version FROM pragma_user_version) = 2
        ), boundary AS (
            SELECT i.item_id, i.epoch, i.sequence, i.sequence_index, i.ordinal, i.owner_fence,
                   i.kind, i.lifecycle_state, i.turn_completed_at, i.context_clear, i.turn_id,
                   i.root, i.unverified_end
              FROM journal_items AS i INDEXED BY journal_items_turn_marker
             WHERE i.session_id = ?1 AND i.epoch = (SELECT epoch FROM head)
               AND i.hidden = 0 AND i.turn_marker = 1
             ORDER BY i.sequence DESC, i.sequence_index DESC, i.ordinal DESC LIMIT 1
        ), turn AS (
            SELECT b.*, h.highest_fence, h.last_sequence FROM boundary b, head h
             WHERE b.root = 1 AND b.kind IN ('turn','status')
               AND b.turn_id IS NOT NULL AND b.context_clear = 0 AND b.unverified_end = 0
               AND b.sequence <= h.last_sequence
               AND (h.derived_turn_item_id IS NULL OR h.derived_turn_item_id = b.item_id)
               AND NOT EXISTS (
                   SELECT 1 FROM journal_items q INDEXED BY journal_items_root_position
                    WHERE q.session_id = ?1 AND q.epoch = b.epoch AND q.hidden = 0 AND q.root = 1
                      AND (q.sequence,q.sequence_index,q.ordinal) > (b.sequence,b.sequence_index,b.ordinal)
                      AND q.prompt = 1 AND (q.turn_item_id IS NULL OR q.turn_item_id <> b.item_id)
               )
        )
        """

    private static let activitySQL = currentTurn + """

        SELECT w.kind, w.message_role, w.lifecycle_state, w.subagent_row, w.live_work,
               CASE WHEN w.kind = 'tool-call' AND w.lifecycle_state = 'running'
                    THEN json_extract(w.payload_json,'$.body.name') END
          FROM turn t CROSS JOIN journal_items w INDEXED BY journal_items_turn_work_position
         WHERE t.lifecycle_state = 'running' AND t.turn_completed_at IS NULL
           AND w.session_id = ?1 AND w.epoch = t.epoch
           AND w.hidden = 0 AND w.turn_item_id IS NOT NULL AND w.turn_item_id = t.item_id
           AND w.kind IN ('message','tool-call','diff') AND w.unverified_end = 0
           AND w.sequence <= t.last_sequence AND w.owner_fence = t.highest_fence
           AND (w.root = 1 OR w.subagent_row = 1)
           AND (w.lifecycle_state IN ('running','streaming','in_progress') OR w.live_work = 1)
         ORDER BY w.sequence DESC, w.sequence_index DESC, w.ordinal DESC LIMIT 1
        """

    private static let outcomeSQL = currentTurn + """

        SELECT t.lifecycle_state, t.turn_completed_at,
               CASE t.kind WHEN 'turn' THEN json_extract(i.payload_json,'$.body.outcome')
                           WHEN 'status' THEN json_extract(i.payload_json,'$.body.turnLifecycle.outcome') END
          FROM turn t CROSS JOIN journal_items i
         WHERE i.session_id = ?1 AND i.epoch = t.epoch AND i.item_id = t.item_id
           AND t.lifecycle_state IN ('completed','interrupted','failed','cancelled')
           AND t.turn_completed_at IS NOT NULL
        """

    private static func first<T>(_ db: OpaquePointer, _ sql: String, home: String,
                                 decode: (OpaquePointer) -> T?) -> T? {
        guard valid(home) else { return nil }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let row = query,
              sqlite3_stmt_readonly(row) == 1,
              sqlite3_bind_text(row, 1, home, -1, transient) == SQLITE_OK,
              sqlite3_step(row) == SQLITE_ROW else { return nil }
        return decode(row)
    }

    private static func label(_ row: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(row, index) == SQLITE_TEXT,
              sqlite3_column_bytes(row, index) <= 100,
              let text = sqlite3_column_text(row, index) else { return nil }
        return String(cString: text)
    }

    static func active(in db: OpaquePointer, home: String) -> PetActivity? {
        first(db, activitySQL, home: home) { row -> PetActivity? in
            guard let kind = label(row, 0) else { return nil }
            let lifecycle = label(row, 2)
            let running = lifecycle == "running" || lifecycle == "streaming" || lifecycle == "in_progress"
            if sqlite3_column_int(row, 3) == 1 {
                return running || sqlite3_column_int(row, 4) == 1 ? .delegating : nil
            }
            guard running else { return nil }
            if kind == "message" {
                switch label(row, 1) {
                case "reasoning": return .thinking
                case "assistant" where sqlite3_column_int(row, 4) == 0: return .writing
                default: return nil
                }
            }
            guard kind == "tool-call", lifecycle == "running", let name = label(row, 5) else { return nil }
            // Exact tool names only. In particular, shell, task, command and
            // background-work events give us no evidence of the user's action.
            switch name.lowercased() {
            case "read", "read_file", "readfile", "read_many_files", "read_text_file",
                 "view_file", "view_file_outline", "view_code_item", "file_read", "get_file_contents":
                return .reading
            case "write", "write_file", "writefile", "write_to_file", "create_file", "edit",
                 "multiedit", "edit_file", "apply_patch", "file_write", "replace_file_content",
                 "multi_replace_file_content", "multi_edit":
                return .writing
            case "search", "web_search", "websearch", "search_web", "web_fetch", "webfetch",
                 "grep", "glob", "grep_search", "find_by_name", "file_search", "search_files",
                 "search_code", "search_documents", "search_in_files", "search_engine":
                return .searching
            case "spawn_agent", "spawnagent", "spawn_subagent", "create_subagent", "run_subagent",
                 "delegate_task", "delegate", "start_agent", "start_subagent", "dispatch_agent",
                 "collaboration.spawn_agent", "agent":
                return .delegating
            default: return nil
            }
        }
    }

    static func terminal(in db: OpaquePointer, home: String, observedAt: Int64?) -> Outcome? {
        first(db, outcomeSQL, home: home) { row -> Outcome? in
            let end = sqlite3_column_int64(row, 1)
            guard end > 0, observedAt == nil || observedAt == end else { return nil }
            switch label(row, 2) {
            case "failure": return .failed
            case "cancellation": return .cancelled
            case nil where label(row, 0) == "failed": return .failed
            case nil where label(row, 0) == "cancelled": return .cancelled
            default: return nil
            }
        }
    }
}

