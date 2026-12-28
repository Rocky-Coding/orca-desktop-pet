#if TESTING
import Foundation
import SQLite3

/// A single in-memory fixture. No installed app, actual chat or filesystem database.
@main struct PetActivityTests {
    static func main() {
        var ptr: OpaquePointer?
        precondition(sqlite3_open(":memory:", &ptr) == SQLITE_OK)
        let db = ptr!
        defer { sqlite3_close(db) }
        func sql(_ query: String) {
            precondition(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK,
                         String(cString: sqlite3_errmsg(db)))
        }
        sql("""
            PRAGMA user_version = 2;
            CREATE TABLE journal_chat_state(session_id TEXT PRIMARY KEY, epoch TEXT,
                derived_turn_item_id TEXT, last_sequence INTEGER, highest_fence INTEGER);
            CREATE TABLE journal_items(session_id TEXT, epoch TEXT, item_id TEXT, turn_item_id TEXT,
                ordinal INTEGER DEFAULT 0, sequence INTEGER, sequence_index INTEGER DEFAULT 0,
                owner_fence INTEGER DEFAULT 1, hidden INTEGER DEFAULT 0, root INTEGER DEFAULT 1,
                subagent_row INTEGER DEFAULT 0, turn_marker INTEGER DEFAULT 0, kind TEXT,
                message_role TEXT, turn_id TEXT, context_clear INTEGER DEFAULT 0,
                lifecycle_state TEXT, live_work INTEGER DEFAULT 0, unverified_end INTEGER DEFAULT 0,
                turn_completed_at REAL, prompt INTEGER DEFAULT 0, payload_json TEXT DEFAULT '{}',
                PRIMARY KEY(session_id,epoch,item_id));
            CREATE INDEX journal_items_turn_marker ON journal_items(session_id,epoch,sequence,sequence_index,ordinal)
                WHERE hidden=0 AND turn_marker=1;
            CREATE INDEX journal_items_root_position ON journal_items(session_id,epoch,sequence,sequence_index,ordinal)
                WHERE hidden=0 AND root=1;
            CREATE INDEX journal_items_turn_work_position ON journal_items(session_id,epoch,turn_item_id,sequence,sequence_index,ordinal)
                WHERE hidden=0 AND turn_item_id IS NOT NULL AND kind IN ('message','tool-call','diff');
            """)
        for home in ["a","b","c","d"] {
            sql("""
                INSERT INTO journal_chat_state VALUES ('\(home)','live','turn',42,1);
                INSERT INTO journal_items(session_id,epoch,item_id,turn_id,sequence,turn_marker,kind,lifecycle_state)
                  VALUES ('\(home)','live','turn','t',20,1,'turn','running');
                INSERT INTO journal_items(session_id,epoch,item_id,turn_item_id,sequence,kind,lifecycle_state,payload_json)
                  VALUES ('\(home)','live','op','turn',25,'tool-call','running','{"body":{"name":"read"}}');
                """)
        }
        var count = 0
        func expect(_ value: Bool, _ note: String) { precondition(value, note); count += 1 }
        func activity(_ home: String = "a") -> PetActivity? { PetActivity.active(in:db,home:home) }
        func outcome(_ stamp: Int64? = 5000) -> PetActivity.Outcome? {
            PetActivity.terminal(in:db,home:"a",observedAt:stamp)
        }
        func op(_ change: String, home: String = "a") {
            sql("UPDATE journal_items SET \(change) WHERE session_id='\(home)' AND item_id='op'")
        }
        func turn(_ change: String) {
            sql("UPDATE journal_items SET \(change) WHERE session_id='a' AND item_id='turn'")
        }
        func scope(_ change: String) {
            sql("UPDATE journal_chat_state SET \(change) WHERE session_id='a'")
        }
        expect(activity() == .reading, "read tool")
        expect(outcome() == nil, "no terminal outcome while running")
        op("kind='message', message_role='reasoning'",home:"b")
        op("kind='message', message_role='assistant', lifecycle_state='streaming'",home:"c")
        op("payload_json='{\"body\":{\"name\":\"spawn_agent\"}}'",home:"d")
        expect([activity("a"),activity("b"),activity("c"),activity("d")] ==
               [.reading,.thinking,.writing,.delegating], "isolate four owners")
        expect(activity("missing") == nil && activity("a' OR 1=1") == nil, "reject unknown or malformed")
        expect(activity("bot-group-x") == nil && activity("") == nil, "forbid groups")
        op("payload_json='{\"body\":{\"name\":\"search_web\"}}'")
        expect(activity() == .searching, "search")
        op("payload_json='{\"body\":{\"name\":\"apply_patch\"}}'")
        expect(activity() == .writing, "writing")
        op("payload_json='{\"body\":{\"name\":\"shell\"}}'")
        expect(activity() == nil, "shell is not a category")
        op("payload_json='{\"body\":{\"name\":\"search-near-match\"}}'")
        expect(activity() == nil, "no fuzzy interpretation")
        op("kind='message',message_role='assistant',subagent_row=1,live_work=1")
        expect(activity() == .delegating, "explicit live child")
        op("subagent_row=0")
        expect(activity() == nil, "generic live background event")
        op("live_work=0,lifecycle_state='completed'")
        expect(activity() == nil, "old writing is not live")
        op("message_role='reasoning',lifecycle_state='running'")
        expect(activity() == .thinking, "running reasoning only")
        op("unverified_end=1")
        expect(activity() == nil, "unverified end")
        op("unverified_end=0,hidden=1")
        expect(activity() == nil, "hidden")
        op("hidden=0,owner_fence=0")
        expect(activity() == nil, "obsolete writer")
        op("owner_fence=1,turn_item_id='old'")
        expect(activity() == nil, "prior turn")
        op("turn_item_id='turn',sequence=99")
        expect(activity() == nil, "past head sequence")
        op("sequence=25")
        scope("derived_turn_item_id='other'")
        expect(activity() == nil, "derived turn mismatch")
        scope("derived_turn_item_id='turn',epoch='expired'")
        expect(activity() == nil, "retired epoch")
        scope("epoch='live'")
        turn("lifecycle_state='completed',turn_completed_at=5000,payload_json='{\"body\":{\"outcome\":\"success\"}}'")
        expect(activity() == nil && outcome() == nil, "successful completion")
        turn("lifecycle_state='interrupted',payload_json='{}'")
        expect(outcome() == nil, "unattributed interruption")
        turn("payload_json='{\"body\":{\"outcome\":\"failure\"}}'")
        expect(outcome() == .failed, "failure")
        expect(outcome(5001) == nil, "wrong observed turn")
        turn("payload_json='{\"body\":{\"outcome\":\"cancellation\"}}'")
        expect(outcome() == .cancelled, "cancellation")
        turn("kind='status',payload_json='{\"body\":{\"turnLifecycle\":{\"outcome\":\"failure\"}}}'")
        expect(outcome() == .failed, "status wrapper")
        turn("context_clear=1")
        expect(outcome() == nil, "clear boundary")
        turn("context_clear=0")
        sql("""
            INSERT INTO journal_items(session_id,epoch,item_id,sequence,kind,prompt,message_role)
            VALUES ('a','live','new-prompt',29,'message',1,'user');
            """)
        expect(outcome() == nil, "new question invalidates old failure")
        sql("""
            INSERT INTO journal_items(session_id,epoch,item_id,turn_id,sequence,turn_marker,kind,lifecycle_state)
            VALUES ('a','live','turn2','t2',30,1,'turn','running');
            """)
        scope("derived_turn_item_id='turn2'")
        expect(outcome() == nil && activity() == nil, "do not use an earlier turn without new evidence")
        sql("PRAGMA user_version = 3")
        expect(activity("b") == nil, "different schema")
        print("桌宠本轮动作通过 \(count) 项离线检查。")
    }
}
#endif

