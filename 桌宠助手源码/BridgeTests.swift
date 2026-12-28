import Foundation
import SQLite3

// Compile with OrcaBridge.swift only. All fixtures are offline.
// --health-check includes the preview in memory and reports presence only.
// --health reads only identity and state. Neither focuses a window or sends.
@main
struct BridgeTests {
    final class Fixture {
        var calls: [[String]] = []
        var online = true
        var bots: [[String: Any]] = [
            ["id": "dragon", "name": "白龙", "agent": "codex"],
            ["id": "gemini", "name": "Gemini", "agent": "antigravity"],
            ["id": "whale", "name": "DeepSeek", "agent": "deepseek"],
            ["id": "orange", "name": "Claude", "agent": "antigravity"],
            ["id": "elsewhere", "name": "Gemini", "server": ["name": "elsewhere"]]
        ]
        var chats: [[String: Any]]?
        var name: String?
        var state = "working"
        var places: [[String: Any]]?
        var shown: String?
        var delivery = "admitted_submitted"
        var receiptID: String?
        var simulateLost = false
        var failure: String?
        var latest: String = "示例回复"
        var entries: [[String:Any]] = []
        var pageID: String?
        var pageState: String?
        var activity: Int64?
        var observed: Int64?
        var ack: Int64?
        var manual: Int64?
        var panesChecked: [String] = []
        var action: PetActivity?
        var ownerSides: Set<String> = []
        var actionsChecked: [String] = []
        var outcome: PetActivity.Outcome?
        var outcomesChecked: [String] = []
        var latestOutcomeStamp: Int64?
        var readCalls: [[String]] { calls.filter { $0.starts(with: ["agent","read"]) } }
        var messageCalls: [[String]] { calls.filter { $0.starts(with: ["agent","send"]) } }
        var homeCalls: [[String]] { calls.filter { $0.starts(with: ["bot","chats","--bot"]) } }
        func run(_ a: [String]) -> Data? {
            calls.append(a)
            func result(_ data: [String: Any]) -> Data? {
                try? JSONSerialization.data(withJSONObject: ["result": data])
            }
            if a == ["bot", "list"] { return result(["bots": bots]) }
            if a.starts(with: ["bot", "chats", "--bot"]), a.count == 4 {
                let slug = a[3]
                let bot = name ?? (bots.first { $0["id"] as? String == slug }?["name"] as? String) ?? "other"
                var mine: [String: Any] = ["id":"chat:orca_session_id:home_\(slug)", "home":true, "closed":false,
                                            "homeOf":"owner", "lastAsked":"never show", "lastSaid":latest]
                if let activity { mine["lastActivityAt"] = activity }
                let other: [String: Any] = ["id":"other", "home":false, "closed":false, "lastSaid":"other reply"]
                let team: [String: Any] = ["id":"team", "home":true, "closed":false, "homeOf":["kind":"teammate"]]
                let old: [String: Any] = ["id":"old", "home":true, "closed":true]
                return result(["bot":bot, "chats":chats ?? [other, team, old, mine]])
            }
            if a.starts(with: ["agent", "show"]) {
                let id = shown ?? a[2]
                let home = id.replacingOccurrences(of: "orca_session_id:", with: "")
                var place: [String: Any] = ["state":state, "orcaSessionId":id,
                    "paneKey":"structured-agent-session-\(home):00000000-0000-4000-a000-000000000000"]
                if let observed { place["updatedAt"] = observed }
                return result(["orcaSessionId":id, "kind":"chat",
                               "places":places ?? [place]])
            }
            if a.starts(with: ["agent", "read"]) {
                var page: [String: Any] = ["orcaSessionId":pageID ?? a[2], "kind":"chat",
                                            "source":"chat", "entries":entries]
                if let pageState { page["state"] = pageState }
                return result(page)
            }
            if a.starts(with: ["agent", "send"]) {
                if simulateLost { return nil }
                if let failure {
                    return try? JSONSerialization.data(withJSONObject: ["ok": false, "error":["code":failure]])
                }
                return result(["status":"accepted", "receipt":["kind":"chat", "requestId":"test",
                            "delivery":delivery, "orcaSessionId":receiptID ?? String(a[2].dropFirst(5))]])
            }
            if a.starts(with: ["bot","chats","open"]), a.count == 7 {
                let bot = bots.first { $0["id"] as? String == a[5] }?["name"] as? String ?? "other"
                return result(["bot":bot, "chatId":a[3], "focused":a[6] == "--focus"])
            }
            fatalError("Unexpected request")
        }
        var client: PetBridgeClient {
            PetBridgeClient(online: { self.online }, invoke: self.run,
                            owned: { self.ownerSides.intersection($0) }, activity: { home in
                self.actionsChecked.append(home)
                return self.action
            }, outcome: { home, stamp in
                self.outcomesChecked.append(home)
                self.latestOutcomeStamp = stamp
                return self.outcome
            }, readMark: { pane, turn in
                self.panesChecked.append(pane)
                return OrcaReadMarks.unread(turn: turn, acknowledged: self.ack, manual: self.manual)
            })
        }
    }

    static func health(preview: Bool) {
        var homes = Set<String>()
        for pet in PetID.allCases {
            let start = Date()
            let s = OrcaBridge.read(pet, includeOutput: preview)
            if let id = s.home { homes.insert(id) }
            if !preview { precondition(s.output == nil) }
            print(pet.title, s.home != nil ? "主对话已绑定" : "未绑定", s.state.rawValue,
                  s.detail, Int(Date().timeIntervalSince(start) * 1000), "ms",
                  s.replyKey == nil ? "本轮未确认" : "已确认完成回复",
                  s.unread.map { $0 ? "未读" : "已读" } ?? "无原生标记",
                  preview ? (s.output == nil ? "无输出" : (s.output!.hasSuffix("完整回复请在 Orca 查看") ? "有输出，截断" : "有输出")) : "")
        }
        print("不同主对话数量", homes.count)
        if homes.count != PetID.allCases.count { exit(1) }
    }

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--chats" {
            for pet in PetID.allCases {
                guard let list = OrcaBridge.chats(pet) else { print(pet.title, "列表暂不可用"); continue }
                print(pet.title, "主对话", list.filter(\.isHome).count, "其他已核实的本人对话", list.filter { !$0.isHome }.count)
            }
            return
        }
        if CommandLine.arguments.dropFirst().first == "--health" { return health(preview:false) }
        if CommandLine.arguments.dropFirst().first == "--health-check" { return health(preview:true) }
        var count = 0
        func check(_ ok: Bool, _ what: String) {
            precondition(ok, what)
            count += 1
        }
        func rejected(_ d: Delivery) -> Bool { if case .rejected = d { return true }; return false }
        func uncertain(_ d: Delivery) -> Bool { if case .uncertain = d { return true }; return false }
        let fixture = Fixture(), client = fixture.client
        for (pet, slug) in zip(PetID.allCases, ["dragon","gemini","whale","orange"]) {
            let snap = client.read(pet, includeOutput: false)
            check(snap.state == .working && snap.home == "home_" + slug && snap.output == nil, "independent routes")
            let before = fixture.homeCalls.count
            _ = client.read(pet, includeOutput: false)
            check(fixture.homeCalls.count == before, "collapsed state cache")
            check(client.read(pet, includeOutput: true).output == fixture.latest, "owner reply only")
            check(fixture.homeCalls.count == before + 1, "expanded always verifies")
            check(client.open(pet), "focus verified")
        }
        check(fixture.messageCalls.isEmpty, "no implicit send")
        var memory: OpaquePointer?
        check(sqlite3_open(":memory:", &memory) == SQLITE_OK, "private fixture DB")
        defer { sqlite3_close(memory) }
        let rows = """
           CREATE TABLE bot_conversation_acts_for(session_id TEXT, acts_for TEXT, list_holder TEXT, triggered_by TEXT);
           INSERT INTO bot_conversation_acts_for VALUES
            ('allowed','[{"kind":"owner"}]',NULL,NULL),
            ('teammate','[{"kind":"person"}]',NULL,NULL),
            ('both','[{"kind":"owner"},{"kind":"person"}]',NULL,NULL),
            ('held','[{"kind":"owner"}]','team',NULL),
            ('external','[{"kind":"owner"}]',NULL,'job'),
            ('bad','[',NULL,NULL);
           """
        check(sqlite3_exec(memory, rows, nil, nil, nil) == SQLITE_OK, "owner fixture rows")
        check(OwnerChatProof.matches(memory!, session:"allowed"), "exact owner")
        for id in ["teammate","both","held","external","bad","missing"] {
            check(!OwnerChatProof.matches(memory!, session:id), "owner proof fails closed")
        }
        let selection = Fixture(), routes = selection.client
        let main: [String:Any] = ["id":"home", "home":true, "closed":false, "homeOf":"owner"]
        let oneSide: [String:Any] = ["id":"chat:orca_session_id:child","home":false,"closed":false,"title":"专题"]
        selection.chats = [oneSide, main,
            ["id":"other","home":false,"closed":false,"title":"专题"],
            ["id":"bot-group-x","home":false,"closed":false],
            ["id":"private","home":false,"closed":false,"homeOf":["kind":"person"]],
            ["id":"teammate","home":true,"closed":false,"homeOf":["kind":"person"]],
            ["id":"closed","home":false,"closed":true],
            ["id":"shared","home":false,"closed":false,"shared":true],
            ["id":"unknown","home":false,"closed":false]]
        selection.ownerSides = ["other","child","private","teammate","closed","bot-group-x","shared"]
        let choices = routes.chats(.gpt)!
        check(choices.map(\.id) == ["home","child","other"] && choices[0].isHome, "owner-only choices, home first")
        check(choices[1].title != choices[2].title && !choices[1].isHome, "duplicate display names disambiguated")
        let child = routes.read(.gpt, includeOutput:false, refreshHome:true, chatID:"child")
        check(child.home == "child" && child.chats == choices && child.output == nil, "selected route verified without preview")
        check(selection.actionsChecked.last == "child" && routes.open(.gpt, chatID:"child"), "activity and jump use selection")
        check(selection.calls.last == ["bot","chats","open","child","--bot","dragon","--focus"], "exact selected route")
        check(routes.read(.gpt, includeOutput:false).home == "home", "default remains owner home")
        check(rejected(routes.send("x", to:.gpt, home:"home", chatID:"child")), "never reroute a draft")
        check(selection.messageCalls.isEmpty, "listing and opening sends nothing")
        guard case .accepted = routes.send("x", to:.gpt, home:"child", chatID:"child") else { fatalError("selected send") }
        check(selection.messageCalls[0][2] == "--id=orca_session_id:child", "send addressed to selected conversation")
        selection.ownerSides.remove("child")
        let lost = routes.read(.gpt, includeOutput:false, chatID:"child")
        check(lost.home == nil && lost.chats?.first?.isHome == true, "missing route offers explicit return")
        check(!routes.open(.gpt, chatID:"child") && rejected(routes.send("x", to:.gpt, home:"child", chatID:"child")),
              "recheck side permissions before open and send")
        selection.ownerSides.insert("child")
        selection.chats!.append(["id":"child","home":false,"closed":false])
        check(!routes.open(.gpt, chatID:"child") && selection.messageCalls.count == 1, "duplicate normalized ID blocked")
        let actions = Fixture(), progress = actions.client
        for (person, home) in zip(PetID.allCases, ["home_dragon", "home_gemini", "home_whale", "home_orange"]) {
            for action in [PetActivity.thinking, .reading, .writing, .searching, .delegating] {
                actions.action = action
                let sample = progress.read(person, includeOutput: false)
                check(sample.activity == action && actions.actionsChecked.last == home, "activity is scoped to home")
            }
        }
        check(actions.readCalls.isEmpty && actions.messageCalls.isEmpty, "working requires no messages")
        check(actions.outcomesChecked.isEmpty, "no terminal lookup during work")
        let workCount = actions.actionsChecked.count
        for state in ["unknown", "waiting", "blocked", "done", "idle"] {
            actions.state = state
            let sample = progress.read(.gpt, includeOutput: false)
            check(sample.activity == nil && actions.actionsChecked.count == workCount, "only working looks up activity")
        }
        actions.state = "working"
        actions.shown = "wrong_owner"
        check(progress.read(.gpt, includeOutput: false).activity == nil && actions.actionsChecked.count == workCount,
              "stale owner cannot provide an activity")
        let input = Fixture(), routing = input.client
        check(routing.read(.gpt, includeOutput: false).home == "home_dragon", "prior destination")
        input.chats = [["id":"new_owner", "home":true, "closed":false, "homeOf":"owner", "lastSaid":"private"]]
        let opened = routing.read(.gpt, includeOutput: false, refreshHome: true)
        check(opened.home == "new_owner" && opened.output == nil, "opening input refreshes owner without output")
        check(input.homeCalls.count == 2 && input.readCalls.isEmpty && input.messageCalls.isEmpty, "no preview or send")
        check(routing.read(.gpt, includeOutput: false).home == "new_owner" && input.homeCalls.count == 2,
              "polls reuse new binding")
        input.chats = []
        check(rejected(routing.send("x", to: .gpt, home: "new_owner")) && input.messageCalls.isEmpty,
              "send verifies again after opening input")
        check(routing.read(.gpt, includeOutput: false, refreshHome: true).home == nil,
              "no cached fallback on ambiguous owner")
        fixture.bots[0]["name"] = "GPT"
        check(client.read(.gpt, includeOutput:true).home == "home_dragon", "GPT rename preserves binding")
        fixture.bots[0]["name"] = "白龙"
        fixture.bots[3]["name"] = "Claude"
        fixture.bots[3]["agent"] = "antigravity"
        check(client.read(.claude, includeOutput:true).home == "home_orange", "Claude preserves ID")
        let ambiguous = Fixture()
        let once = ambiguous.client
        check(once.read(.claude, includeOutput:false).home == "home_orange", "one Claude initially")
        ambiguous.bots.append(["id":"second-orange", "name":"Claude"])
        check(ambiguous.client.read(.claude, includeOutput:true).home == nil, "ambiguous Claude bots")
        check(rejected(once.send("x", to:.claude, home:"home_orange")), "ambiguity after caching")
        check(!once.open(.claude) && ambiguous.messageCalls.isEmpty, "ambiguous focus rejected")
        let changed = Fixture()
        let pinned = changed.client
        _ = pinned.read(.deepseek, includeOutput: true)
        changed.bots[2]["id"] = "different"
        check(rejected(pinned.send("x", to:.deepseek, home:"home_different")), "same name but new bot")
        let dup = Fixture()
        dup.bots.append(["id":"other", "name":"Gemini"])
        check(dup.client.read(.gemini, includeOutput:true).home == nil, "duplicate local bot")
        let offline = Fixture()
        offline.online = false
        check(offline.client.read(.gpt, includeOutput:true).home == nil && offline.calls.isEmpty, "offline")
        check(rejected(offline.client.send("x", to:.gpt, home:"home_dragon")) && offline.calls.isEmpty, "offline send")
        check(!offline.client.open(.gpt) && offline.calls.isEmpty, "offline focus")
        let owner: [String:Any] = ["id":"test", "home":true, "closed":false]
        let invalid: [[[String:Any]]] = [[owner, owner], [], [["id":"test", "home":true, "closed":false, "homeOf":"member"]],
                     [["id":"--invalid", "home":true, "closed":false]], [["id":"bot-group-other", "home":true, "closed":false]]]
        for rows in invalid {
            let bad = Fixture()
            bad.chats = rows
            check(bad.client.read(.gpt, includeOutput:true).home == nil, "unsafe home")
        }
        let legacy = Fixture()
        legacy.chats = [owner]
        check(legacy.client.read(.gpt, includeOutput:true).home == "test", "legacy owner")
        fixture.name = "DeepSeek"
        check(client.read(.claude, includeOutput:true).home == nil, "wrong name")
        fixture.name = nil
        fixture.places = [["state":"working"], ["state":"done"]]
        check(client.read(.gpt, includeOutput:true).state == .unknown, "conflicting status")
        fixture.places = []
        check(client.read(.gpt, includeOutput:true).state == .unknown, "no status")
        fixture.places = nil
        fixture.shown = "home_orange"
        check(client.read(.gpt, includeOutput:true).state == .unknown, "wrong state id")
        fixture.shown = nil
        fixture.latest = "<think>secret</think>\n结果"
        check(client.read(.deepseek, includeOutput:true).output == "结果", "no thinking")
        fixture.latest = "<analysis>unfinished"
        check(client.read(.deepseek, includeOutput:true).output == nil, "no partial thinking")
        fixture.latest = String(repeating:"文", count:1300)
        check(client.read(.gemini, includeOutput:true).output?.hasSuffix("Orca 查看") == true, "clipped")
        fixture.latest = ""
        check(client.read(.gpt, includeOutput:true).output == nil, "no output")
        fixture.state = "done"
        let page: [[String:Any]] = [
            ["kind":"message","role":"user","text":"private prompt"],
            ["kind":"message","role":"assistant","text":"only answer"],
            ["kind":"message","role":"reasoning","text":"hidden"],
            ["kind":"approval","text":"pending"]
        ]
        fixture.entries = page
        check(client.read(.gpt, includeOutput:true).output == "only answer", "missing summary reads visible tail")
        fixture.pageID = "different"
        check(client.read(.gpt, includeOutput:true).output == nil, "reject wrong page")
        fixture.pageID = nil
        fixture.latest = String(repeating:"x", count:280)
        check(client.read(.gpt, includeOutput:true).output == "only answer", "silent truncation handled")
        fixture.entries[1]["shortened"] = true
        check(client.read(.gpt, includeOutput:true).output?.hasSuffix("Orca 查看") == true, "short page notice")
        let reads = fixture.calls.filter { $0.starts(with: ["agent", "read"]) }.count
        check(client.read(.gpt, includeOutput:false).output == nil, "hidden never shows output")
        check(fixture.calls.filter { $0.starts(with: ["agent", "read"]) }.count == reads, "no hidden page reads")
        fixture.entries = []
        for state in [PetState.working,.waiting,.blocked,.done,.idle,.unknown] {
            fixture.state = state.rawValue
            check(client.read(.gpt, includeOutput:true).state == state, "state")
        }
        for text in ["", "     ", "a\u{0}b", "/clear","/NEW ","/compact", String(repeating:"a", count:65537)] {
            check(rejected(client.send(text, to:.deepseek, home:"home_whale")), "invalid message")
        }
        check(rejected(client.send("x", to:.claude, home:"home_whale")), "same-model isolation")
        fixture.chats = [owner]
        check(rejected(client.send("x", to:.gpt, home:"home_dragon")), "stale home")
        fixture.chats = nil
        check(fixture.messageCalls.isEmpty, "no sends on validation failures")
        let hostile = "--now --environment=elsewhere '\n$(example) \" --json=false"
        guard case .accepted = client.send(hostile, to:.claude, home:"home_orange") else { fatalError("not accepted") }
        check(fixture.messageCalls == [["agent","send","--id=orca_session_id:home_orange","--text=" + hostile]], "one text argument")
        fixture.delivery = "admitted_queued"
        guard case .queued = client.send("q", to:.deepseek, home:"home_whale") else { fatalError("not queued") }
        check(fixture.messageCalls.last?[2] == "--id=orca_session_id:home_whale", "separate queues")
        fixture.receiptID = "mismatch"
        check(uncertain(client.send("a", to:.claude, home:"home_orange")), "wrong receipt")
        fixture.failure = "agent_unavailable"
        check(rejected(client.send("a", to:.claude, home:"home_orange")), "refused")
        fixture.failure = "operation_unknown"
        check(uncertain(client.send("a", to:.claude, home:"home_orange")), "unknown")
        fixture.simulateLost = true
        check(uncertain(client.send("a", to:.claude, home:"home_orange")), "lost receipt")
        check(fixture.messageCalls.count == 6, "never retry")
        let turn = Fixture(), inbox = turn.client
        turn.state = "done"
        turn.pageState = "done"
        turn.entries = [["kind":"message", "role":"assistant", "text":"好的"]]
        turn.latest = "好的"
        turn.activity = 65_000
        turn.observed = 70_000
        turn.ack = 65_000
        let first = inbox.read(.gpt, includeOutput:false)
        check(first.unread == false, "exact acknowledgement means read")
        check(first.replyKey?.count == 64 && first.replyKey?.contains("home") == false, "opaque turn stamp")
        check(first.output == nil && turn.readCalls.first?.last == "1", "collapsed reads role metadata only")
        check(turn.panesChecked.first?.hasPrefix("structured-agent-session-home_dragon:") == true, "owner pane only")
        let inputTurn = inbox.read(.gpt, includeOutput: false, refreshHome: true)
        check(inputTurn.replyKey == first.replyKey && inputTurn.output == nil && turn.readCalls.count == 1,
              "refreshing an input binding does not load a preview")
        turn.ack = nil
        turn.manual = 65_000
        let marked = inbox.read(.gpt, includeOutput:false)
        check(marked.unread == true && marked.replyKey == first.replyKey, "manual unread change while done")
        check(turn.readCalls.count == 1, "do not re-fetch settled reply")
        check(turn.outcomesChecked.isEmpty, "confirmed replies skip failure checks")
        turn.manual = 64_999
        check(inbox.read(.gpt, includeOutput:false).unread == nil, "old manual mark does not leak")
        turn.ack = 65_100
        turn.observed = 71_000
        let readAgain = inbox.read(.gpt, includeOutput:false)
        check(readAgain.unread == false && readAgain.replyKey == first.replyKey, "observation timestamp is not a reply")
        turn.activity = 65_101
        turn.observed = 72_000
        let second = inbox.read(.gpt, includeOutput:false)
        check(second.unread == true && second.replyKey != first.replyKey, "identical text but different turns")
        check(second.replyKey == inbox.read(.gpt, includeOutput:true).replyKey, "same key expanded and collapsed")
        check(second.replyKey != inbox.read(.gemini, includeOutput:false).replyKey, "same time but different owners")
        turn.ack = 66_000
        check(inbox.read(.gpt, includeOutput:false).unread == false, "read elsewhere without another turn")
        turn.activity = 67_000
        turn.observed = 73_000
        turn.pageState = nil
        turn.outcome = .failed
        let failed = inbox.read(.gpt, includeOutput:false)
        check(failed.replyKey == nil && failed.unread == nil, "failed or cancelled done is not a successful reply")
        check(failed.outcome == .failed && turn.outcomesChecked == ["home_dragon"], "confirmed failure for this home")
        check(turn.latestOutcomeStamp == 67_000, "outcome validation uses stored turn time")
        turn.outcome = .cancelled
        check(inbox.read(.gpt, includeOutput:false).outcome == .cancelled, "cancelled turn distinguished")
        turn.outcome = nil
        turn.pageState = "done"
        turn.entries = [["kind":"message","role":"user","text":"question"]]
        check(inbox.read(.gpt, includeOutput:true).replyKey == nil, "a prompt is not a reply")
        turn.entries = [["kind":"message", "role":"assistant", "text":"好的"]]
        turn.pageID = "other"
        check(inbox.read(.gpt, includeOutput:false).replyKey == nil, "only matching reply proof")
        turn.pageID = nil
        turn.places = [["state":"done", "paneKey":"a"], ["state":"done", "paneKey":"b"]]
        let ambiguousPane = inbox.read(.gpt, includeOutput:false)
        check(ambiguousPane.replyKey != nil && ambiguousPane.unread == nil, "ambiguous pane fallback")
        turn.places = nil
        turn.activity = nil
        check(inbox.read(.gpt, includeOutput:true).replyKey == nil, "no fallback to a volatile timestamp")
        turn.activity = 68_000
        for state in ["working","waiting","blocked","idle","unknown"] {
            turn.state = state
            let status = inbox.read(.gpt, includeOutput:false)
            check(status.replyKey == nil && status.unread == nil, "no pending-turn celebration")
        }
        check(turn.calls.allSatisfy { $0 == ["bot","list"] || $0.starts(with: ["bot","chats","--bot"]) ||
            $0.starts(with: ["agent","show"]) || $0.starts(with: ["agent","read"]) }, "no read acknowledgement writes")
        check(OrcaReadMarks.unread(turn:65_000, acknowledged:nil, manual:nil) == nil, "missing marks stay unknown")
        check(OrcaReadMarks.unread(turn:65_000, acknowledged:65_100, manual:65_000) == false, "later read wins")
        print("通过 \(count) 项离线检查。")
    }
}

