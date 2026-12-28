#if MODEL_HEALTH
import Foundation

/// Explicitly requested read-only probe. Outputs model metadata and counts only.
@main struct ModelHealth {
    private static func diagnose(_ agent: String) {
        guard ["dsh", "codex", "antigravity"].contains(agent) else { exit(2) }
        let data = OrcaProcess.invoke(["agent","models","--agent",agent])
        let catalog = ModelBackend.inspectCatalog(data, agent: agent)
        typealias Row = [String: Any]
        let root = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? Row }
        let payload = root?["result"] as? Row
        let known = ["unknown", "provider", "agent", "native", "static", "cached", "live", "dynamic", "runtime", "session", "acp", "cli", "cache", "listing", "discovered"]
        let origin = payload?["origin"] as? String
        let source = origin.flatMap { known.contains($0) ? $0 : nil } ?? "未确认"
        let rows = payload?["models"] as? [Row] ?? []
        func flag(_ field: String) -> String {
            (payload?[field] as? Bool).map { $0 ? "是" : "否" } ?? "未提供"
        }
        let levels = rows.compactMap { ($0["efforts"] as? [Any])?.count }.reduce(0,+)
        let options = rows.compactMap { ($0["options"] as? [Any])?.count }.reduce(0,+)
        let ids = rows.compactMap { $0["id"] as? String }
        let routes = ids.compactMap(ModelBackend.dshRoute)
        let available = catalog.choices.filter { $0.id != "default" }.count
        print("\(agent) · origin \(source) · 加载中 \(flag("listingInProgress")) · 超时 \(flag("waitExpired")) · 原始模型 \(rows.count) · 双元素路由 \(routes.count) · 强度 \(levels) · 选项 \(options) · 已解析 \(available) · \(catalog.issue ?? "正常")")
        // Never log arbitrary labels, routes, custom providers, identifiers, or failure payloads.
        let publicNames = ["deepseek-chat", "deepseek-reasoner", "deepseek-flash", "deepseek-v4-flash", "deepseek-v4-pro", "deepseek-pro"]
        let names = publicNames.filter { name in
            ids.contains(name) || routes.contains { $0 == ["deepseek-official", name] }
        }
        if !names.isEmpty { print(names.joined(separator: "、")) }
        exit(catalog.issue == nil ? 0 : 1)
    }

    static func main() {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--catalog" {
            DispatchQueue.global(qos: .userInitiated).async { diagnose(args[2]) }
            dispatchMain()
        }
        let pets = PetID.allCases.filter { args.count == 2 && (args[1] == "--all" || args[1] == $0.title) }
        guard !pets.isEmpty else { exit(2) }
        DispatchQueue.global(qos: .userInitiated).async {
            var success = true
            for pet in pets {
                guard let state = ModelControl.load(pet, chatID: nil) else {
                    print("\(pet.title) 无法确认本机 Bot 或当前对话")
                    success = false
                    continue
                }
                let concrete = state.models.filter { $0.id != "default" }
                let levels = state.models.first { $0.id == state.modelID }?.efforts.filter { $0.id != "default" }.count ?? 0
                let selectable = concrete.filter { $0.efforts.count > 1 }.count
                print("\(pet.title) \(state.agent) · 默认 \(state.botTitle) · 当前 \(state.currentTitle) · 候选 \(concrete.count) 款，其中 \(selectable) 款可选强度，当前默认模型有 \(levels) 档")
                if !state.editable { success = false }
            }
            exit(success ? 0 : 1)
        }
        dispatchMain()
    }
}
#endif

#if TESTING
import Foundation
import SQLite3

private typealias TestRow = [String: Any]

private func envelope(_ result: TestRow) -> Data {
    try! JSONSerialization.data(withJSONObject: ["result": result])
}

/// All I/O is synthetic. Unexpected commands cause the test to fail.
private final class ModelFixture {
    var model = "default", effort = "medium", chat = "selected-chat"
    var other = false, duplicate = false, remote = false, lost = false, unavailable = false
    var botID = "bot-1"
    var writes = [[String]]()
    private var metadata: ModelDefault {
        ModelDefault(id: botID, name: "GPT", agent: "codex", model: model, effort: effort, otherOptions: other)
    }
    var backend: ModelBackend {
        ModelBackend(invoke: invoke, session: { pet, chatID in
            guard pet == .gpt, chatID == nil || chatID == self.chat else { return nil }
            return self.chat
        }, bot: { $0 == self.botID ? self.metadata : nil }, current: { id in
            precondition(id == self.chat)
            return ChatModel(agent: "codex", model: "astra", effort: "medium",
                             stagedAgent: nil, stagedModel: nil, stagedEffort: nil)
        })
    }
    func invoke(_ args: [String]) -> Data? {
        var actor: TestRow = ["id": botID, "agent": "codex", "name": "GPT"]
        if args == ["bot", "list"] {
            if remote { actor["server"] = ["name":"remote"] }
            let actors = duplicate ? [actor, ["id":"second", "agent":"codex", "name":"白龙"]] : [actor]
            return envelope(["bots": actors])
        }
        if args == ["agent", "models", "--agent", "codex"] {
            let rows: [TestRow] = [
                ["id":"astra", "label":"Astra", "isDefault":true, "efforts":[["value":"medium"], ["value":"high"]]],
                ["id":"tiny", "label":"Tiny", "efforts":[]]
            ]
            return unavailable ? nil : envelope(["agent":"codex", "origin":"live", "models":rows])
        }
        precondition(args.starts(with: ["bot", "set", "--bot", botID]))
        precondition(args.count == 6 || args.count == 8)
        writes.append(args)
        for index in stride(from: 4, to: args.count, by: 2) {
            switch args[index] {
            case "--model": model = args[index+1]
            case "--effort": effort = args[index+1]
            default: preconditionFailure("Unexpected model mutation")
            }
        }
        actor["launch"] = ["model":model, "options":["effort":effort]] as TestRow
        return lost ? nil : envelope(["bot": actor])
    }
}

@main struct ModelControlTests {
    static func main() {
        metadataTests()
        catalogTests()
        let sample = ModelFixture(), backend = sample.backend
        let initial = backend.load(.gpt, chatID: nil)!
        precondition(initial.chatID == sample.chat && initial.editable && sample.writes.isEmpty)
        precondition(initial.currentTitle == "Astra · 中" && initial.botTitle == "跟随默认 · 中")
        precondition(initial.models.map(\.id) == ["default", "astra", "tiny"])
        precondition(initial.models[0].efforts.map(\.id) == ["default", "medium", "high"])
        precondition(ModelControl.confirmation(initial, modelID:"default", effortID:"medium") == nil)
        let warn = ModelControl.confirmation(initial, modelID:"default", effortID:"high")!
        precondition(warn.contains("自动化") && warn.contains("下一轮") && warn.contains("GPT"))
        precondition(backend.load(.gpt, chatID: "not-selected") == nil)
        for (id, effort) in [("--model","default"), ("tiny","high"), ("astra","not-supported")] {
            _ = backend.apply(initial, modelID: id, effortID: effort)
        }
        sample.unavailable = true
        precondition(!backend.load(.gpt, chatID:nil)!.editable)
        _ = backend.apply(initial, modelID:"default", effortID:"high")
        sample.unavailable = false
        sample.duplicate = true
        precondition(backend.load(.gpt, chatID:nil) == nil)
        sample.duplicate = false
        sample.remote = true
        precondition(backend.load(.gpt, chatID:nil) == nil)
        sample.remote = false
        sample.botID = "replacement"
        _ = backend.apply(initial, modelID:"default", effortID:"high")
        sample.botID = initial.botID
        sample.chat = "replacement"
        _ = backend.apply(initial, modelID:"default", effortID:"high")
        sample.chat = initial.chatID
        precondition(sample.writes.isEmpty)
        let result = backend.apply(initial, modelID:"default", effortID:"high")
        precondition(result.contains("已保存"))
        precondition(sample.writes == [["bot","set","--bot","bot-1","--effort","high"]])
        _ = backend.apply(initial, modelID:"default", effortID:"high")
        precondition(sample.writes.count == 1)
        sample.lost = true
        let uncertain = backend.apply(backend.load(.gpt,chatID:nil)!, modelID:"tiny", effortID:"default")
        precondition(uncertain.contains("回执未确认") && sample.writes.count == 2)
        precondition(sample.writes.last == ["bot","set","--bot","bot-1","--model","tiny","--effort","default"])
        sample.other = true
        let reset = backend.apply(backend.load(.gpt,chatID:nil)!, modelID:"default", effortID:"default")
        precondition(reset.contains("其他选项") && sample.writes.count == 2)
        print("ModelControlTests passed (offline)")
    }

    static func catalogTests() {
        let route = #"["deepseek-official","deepseek-flash"]"#
        func catalog(_ id: String, agent: String = "dsh", fields: TestRow = [:]) -> [ModelChoice] {
            let row: TestRow = ["id":id, "isDefault":true, "efforts":["high","high"]]
            var base: TestRow = ["agent":agent, "origin":"live", "models":[row]]
            base.merge(fields) { _, value in value }
            return ModelBackend.catalog(envelope(base), agent:agent)
        }
        precondition(catalog(route)[1].id == route && catalog(route)[1].title == "deepseek-flash")
        precondition(catalog(route)[0].efforts.map(\.id) == ["default","high"])
        precondition(catalog(route,agent:"codex").isEmpty)
        for bad in [#"["bad"]"#, #"["provider","--model"]"#, #"["valid","id",null]"#, "--x", "x\n"] {
            precondition(catalog(bad).isEmpty)
        }
        let rejected: [TestRow] = [["agent":"codex"], ["origin":"unknown"], ["listingInProgress":true],
                                   ["waitExpired":true], ["models":[["id":"a"],["id":"a"]]]]
        for field in rejected { precondition(catalog(route,fields:field).isEmpty) }
        let unknown: TestRow = ["id":route, "effortsKnown":false, "efforts":["high"]]
        precondition(catalog(route,fields:["models":[unknown]])[1].efforts.map(\.id) == ["default"])
        let previous = ChatModel(agent:"dsh", model:nil, effort:nil, stagedAgent:"antigravity",
                                 stagedModel:"sonnet", stagedEffort:"high")
        let label = ModelBackend.description(previous, agent:"antigravity", models:[])
        precondition(label.contains("DeepSeek") && label.contains("下轮 sonnet · 高"))
    }

    static func metadataTests() {
        var handle: OpaquePointer?
        precondition(sqlite3_open(":memory:", &handle) == SQLITE_OK)
        let db = handle!
        defer { sqlite3_close(db) }
        func exec(_ sql: String) { precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK) }
        func row() -> [String?]? { ModelMetadata.query(db, id:"fixture", sql:ModelMetadata.botSQL) }
        exec("CREATE TABLE profile_state_documents(domain TEXT,domain_version INTEGER,payload TEXT)")
        let payload = #"[{"id":"fixture","hostId":"local","agent":"dsh","name":"DeepSeek"}]"#
        exec("INSERT INTO profile_state_documents VALUES('botsNewerAgents',1,'\(payload)')")
        precondition(row() == ["DeepSeek","dsh",nil,nil,"0"])
        exec("INSERT INTO profile_state_documents VALUES('bots',1,'\(payload)')")
        precondition(row() == nil)
        exec("DELETE FROM profile_state_documents WHERE domain='botsNewerAgents'")
        precondition(row()?[1] == "dsh")
        exec("UPDATE profile_state_documents SET payload=replace(payload,'local','remote')")
        precondition(row() == nil)
    }
}
#endif
