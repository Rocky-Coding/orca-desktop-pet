import Foundation
import SQLite3

struct EffortChoice: Equatable, Sendable {
    let id: String
    let title: String
}

struct ModelChoice: Equatable, Sendable {
    let id: String
    let title: String
    let efforts: [EffortChoice]
}

struct ModelSettings: Equatable, Sendable {
    let models: [ModelChoice]
    let modelID: String
    let effortID: String
    let currentTitle: String
    let botTitle: String
    let hint: String
    let editable: Bool
    let pet: PetID
    let chatID: String
    let botID: String
    let agent: String
}

/// Model changes are scoped to the chosen bot, never a provider account.
/// The current chat has a separate direct Orca entry, not a fake per-chat override.
enum ModelControl {
    static func load(_ pet: PetID, chatID: String?) -> ModelSettings? {
        guard !Thread.isMainThread else { return nil }
        return ModelBackend.local.load(pet, chatID: chatID)
    }

    static func confirmation(_ settings: ModelSettings, modelID: String, effortID: String) -> String? {
        guard settings.editable, modelID != settings.modelID || effortID != settings.effortID,
              let model = settings.models.first(where: { $0.id == modelID }),
              let effort = model.efforts.first(where: { $0.id == effortID }) else { return nil }
        return "将 \(settings.pet.title) 的 Bot 默认设置从「\(settings.botTitle)」调整为「\(model.title) · \(effort.title)」。\n\n影响该 Bot 的新会话、沿用默认配置的任务和自动化。跟随默认的现有对话在下一轮切换，有单独设置的对话保留原选择。"
    }

    /// Call only from the explicit confirmation action. A failure never retries the mutation.
    static func apply(_ settings: ModelSettings, modelID: String, effortID: String) -> String {
        guard !Thread.isMainThread else { return "请稍后再试" }
        return ModelBackend.local.apply(settings, modelID: modelID, effortID: effortID)
    }
}

struct ModelDefault: Equatable {
    let id: String
    let name: String
    let agent: String
    let model: String
    let effort: String
    let otherOptions: Bool
}

struct ChatModel {
    let agent: String
    let model: String?
    let effort: String?
    let stagedAgent: String?
    let stagedModel: String?
    let stagedEffort: String?
}

struct ModelBackend {
    let invoke: ([String]) -> Data?
    let session: (PetID, String?) -> String?
    let bot: (String) -> ModelDefault?
    let current: (String) -> ChatModel?

    static let local = ModelBackend(invoke: OrcaProcess.invoke, session: {
        OrcaBridge.read($0, includeOutput: false, refreshHome: true, chatID: $1).home
    }, bot: ModelMetadata.bot, current: ModelMetadata.current)

    private typealias Row = [String: Any]
    private static let system = "default"
    private static let normal = EffortChoice(id: system, title: "默认")
    private static func result(_ data: Data?) -> Row? {
        guard let data, let root = try? JSONSerialization.jsonObject(with: data) as? Row,
              root["error"] == nil || root["error"] is NSNull else { return nil }
        return root["result"] as? Row
    }
    private static func valid(_ value: String) -> Bool {
        value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_+.:/@-]{0,199}\z"#, options: .regularExpression) != nil
    }

    /// Orca gives DeepSeek Harness models a JSON [provider, model] wire ID.
    /// Validate both components but return the original ID unchanged to Orca.
    static func dshRoute(_ id: String) -> [String]? {
        guard id.hasPrefix("["), id.utf8.count <= 300, !id.contains("\n"), !id.contains("\r"),
              let pair = try? JSONSerialization.jsonObject(with: Data(id.utf8)) as? [String],
              pair.count == 2, pair.allSatisfy(valid) else { return nil }
        return pair
    }
    private static func effortTitle(_ value: String) -> String {
        ["default": "默认", "minimal": "最低", "low": "低", "medium": "中", "high": "高",
         "xhigh": "极高", "max": "最高", "ultra": "极致", "off": "关闭", "none": "无"][value] ?? value
    }

    private func target(_ pet: PetID) -> ModelDefault? {
        guard let roster = Self.result(invoke(["bot", "list"]))?["bots"] as? [Row] else { return nil }
        let matching = roster.filter { row in
            guard let name = row["name"] as? String, pet.names.contains(name) else { return false }
            return row["server"] == nil || row["server"] is NSNull
        }
        guard matching.count == 1, let row = matching.first,
              let id = row["id"] as? String, Self.valid(id),
              roster.filter({ $0["id"] as? String == id }).count == 1,
              let stored = bot(id), stored.id == id, stored.name == row["name"] as? String,
              stored.agent == row["agent"] as? String, Self.valid(stored.agent) else { return nil }
        return stored
    }

    static func catalog(_ data: Data?, agent: String) -> [ModelChoice] {
        inspectCatalog(data, agent: agent).choices
    }

    static func inspectCatalog(_ data: Data?, agent: String) -> (choices: [ModelChoice], issue: String?) {
        guard let result = result(data) else { return ([], data == nil ? "指令无有效返回" : "返回错误或格式异常") }
        guard result["agent"] as? String == agent else { return ([], "智能体不符") }
        guard result["waitExpired"] as? Bool != true else { return ([], "等待超时") }
        guard result["listingInProgress"] as? Bool != true else { return ([], "仍在加载") }
        guard result["unavailable"] == nil || result["unavailable"] is NSNull else { return ([], "目录不可用") }
        guard result["origin"] as? String != "unknown" else { return ([], "来源未确认") }
        guard let rows = result["models"] as? [Row], !rows.isEmpty else { return ([], "空目录或目录格式不符") }
        var choices: [ModelChoice] = [], seen = Set<String>(), automatic: [EffortChoice]?
        for row in rows {
            guard let id = row["id"] as? String else { return ([], "缺少模型编号") }
            let route = agent == "dsh" ? dshRoute(id) : nil
            guard valid(id) || route != nil else { return ([], "不支持的模型编号格式") }
            guard seen.insert(id).inserted else { return ([], "模型编号重复") }
            var efforts = [normal]
            let option = (row["options"] as? [Row])?.first(where: { $0["id"] as? String == "effort" })
            let pick = (option?["kind"] as? Row)?["choices"]
            let values = row["effortsKnown"] as? Bool == false ? [] : row["efforts"] as? [Any] ?? pick as? [Any] ?? []
            for raw in values {
                guard let value = ((raw as? Row)?["value"] as? String) ?? raw as? String,
                      valid(value), !efforts.contains(where: { $0.id == value }) else { continue }
                efforts.append(EffortChoice(id: value, title: effortTitle(value)))
            }
            if row["isDefault"] as? Bool == true || id == system {
                if automatic != nil { return ([], "多个默认模型") }
                automatic = efforts
            }
            guard id != system else { continue }
            let title = (row["label"] as? String ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let fallback = route?.last ?? id
            choices.append(ModelChoice(id: id, title: title.isEmpty || title == id ? fallback : String(title.prefix(140)), efforts: efforts))
        }
        return ([ModelChoice(id: system, title: "跟随默认", efforts: automatic ?? [normal])] + choices, nil)
    }

    static func description(_ selection: ChatModel?, agent: String, models: [ModelChoice]) -> String {
        guard let selection else { return "当前对话设置未确认" }
        func display(_ provider: String, _ model: String?, _ effort: String?) -> String {
            let fallback = ["codex":"Codex","dsh":"DeepSeek Harness","antigravity":"Antigravity"][provider] ?? provider
            let label = provider == agent ? models.first(where: { $0.id == model })?.title : nil
            return (label ?? model ?? fallback) + (effort.map { " · " + effortTitle($0) } ?? "")
        }
        var result = display(selection.agent, selection.model, selection.effort)
        if let next = selection.stagedAgent {
            result += " → 下轮 " + display(next, selection.stagedModel, selection.stagedEffort)
        }
        return result
    }

    func load(_ pet: PetID, chatID: String?) -> ModelSettings? {
        guard let id = session(pet, chatID), chatID == nil || chatID == id, Self.valid(id),
              let saved = target(pet) else { return nil }
        let rows = Self.catalog(invoke(["agent","models","--agent",saved.agent]), agent: saved.agent)
        let selected = rows.first(where: { $0.id == saved.model })
        let savedTitle = (selected?.title ?? saved.model) + " · " + Self.effortTitle(saved.effort)
        let editable = !rows.isEmpty
        let hint = editable ? "仅改当前对话请前往 Orca。此处调整 Bot 默认设置。" : "未取到可用模型，请在 Orca 调整。"
        return ModelSettings(models: rows, modelID: saved.model, effortID: saved.effort,
            currentTitle: Self.description(current(id), agent: saved.agent, models: rows),
            botTitle: savedTitle, hint: hint, editable: editable,
            pet: pet, chatID: id, botID: saved.id, agent: saved.agent)
    }

    func apply(_ settings: ModelSettings, modelID: String, effortID: String) -> String {
        guard ModelControl.confirmation(settings, modelID: modelID, effortID: effortID) != nil,
              let fresh = load(settings.pet, chatID: settings.chatID),
              fresh.botID == settings.botID, fresh.agent == settings.agent,
              fresh.modelID == settings.modelID, fresh.effortID == settings.effortID,
              ModelControl.confirmation(fresh, modelID: modelID, effortID: effortID) != nil,
              session(settings.pet, settings.chatID) == settings.chatID,
              let checked = target(settings.pet), checked.id == settings.botID,
              checked.agent == settings.agent, checked.model == settings.modelID,
              checked.effort == settings.effortID else { return "对话、默认设置或候选已变化，未修改。请刷新" }
        let modelChanged = modelID != checked.model
        if modelChanged && modelID == Self.system && checked.otherOptions {
            return "重置可能清除其他选项，请在 Orca 中调整"
        }
        var command = ["bot", "set", "--bot", checked.id]
        if modelChanged { command += ["--model", modelID] }
        if effortID != checked.effort || (modelChanged && effortID != Self.system) {
            command += ["--effort", effortID]
        }
        // A timeout can mean the update already committed. Never send twice.
        let receipt = Self.result(invoke(command))?["bot"] as? Row
        let launch = receipt?["launch"] as? Row
        let returnedModel = launch?["model"] as? String ?? Self.system
        let returnedEffort = (launch?["options"] as? Row)?["effort"] as? String ?? Self.system
        let accepted = receipt?["id"] as? String == checked.id &&
            receipt?["name"] as? String == checked.name && receipt?["agent"] as? String == checked.agent &&
            returnedModel == modelID && returnedEffort == effortID
        for step in 0..<9 {
            if step > 0 { Thread.sleep(forTimeInterval: 0.16) }
            guard let readback = bot(checked.id) else { continue }
            guard readback.id == checked.id, readback.name == checked.name, readback.agent == checked.agent else { break }
            if readback.model == modelID && readback.effort == effortID {
                return accepted ? "Bot 默认已保存，跟随默认的对话下一轮生效" : "回执未确认，已读到新默认设置，请在 Orca 核对"
            }
        }
        return "未核实新默认设置，请先在 Orca 查看，避免重复修改"
    }
}

/// The public roster has identity but no saved launch choices. Project only
/// model/effort columns for that exact local bot and that one owner session.
enum ModelMetadata {
    private static func row(_ relative: String, id: String, sql: String) -> [String?]? {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Orca").appendingPathComponent(relative)
        func exists(_ suffix: String) -> Bool { FileManager.default.fileExists(atPath: file.path + suffix) }
        let wal = exists("-wal")
        guard !id.utf8.contains(0), file.path.caseInsensitiveCompare(file.resolvingSymlinksInPath().path) == .orderedSame,
              exists(""), !exists("-journal"), wal == exists("-shm") else { return nil }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        let uri = file.absoluteString + "?mode=ro&cache=private" + (wal ? "" : "&immutable=1")
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_PRIVATECACHE
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db,
              sqlite3_db_readonly(db, "main") == 1,
              let fields = query(db, id: id, sql: sql), !exists("-journal"),
              wal == exists("-wal"), wal == exists("-shm") else { return nil }
        return fields
    }

    static func query(_ db: OpaquePointer, id: String, sql: String) -> [String?]? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement,
              sqlite3_stmt_readonly(statement) == 1,
              sqlite3_bind_text(statement, 1, id, -1, copy) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else { return nil }
        var fields: [String?] = []
        for index in 0..<sqlite3_column_count(statement) {
            if sqlite3_column_type(statement, index) == SQLITE_NULL { fields.append(nil); continue }
            guard let text = sqlite3_column_text(statement, index) else { return nil }
            let value = String(cString: text)
            guard value.utf8.count == sqlite3_column_bytes(statement, index), value.utf8.count <= 300 else { return nil }
            fields.append(value)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { return nil }
        return fields
    }

    static let botSQL = """
        SELECT json_extract(b.value,'$.name'), json_extract(b.value,'$.agent'),
               json_extract(b.value,'$.launch.model'), json_extract(b.value,'$.launch.options.effort'),
               EXISTS (SELECT 1 FROM json_each(b.value,'$.launch.options') o WHERE o.key <> 'effort')
          FROM profile_state_documents d, json_each(d.payload) b
         WHERE d.domain IN ('bots','botsNewerAgents') AND d.domain_version = 1
           AND json_extract(b.value,'$.hostId') = 'local'
           AND json_extract(b.value,'$.id') = ?1
         LIMIT 2
        """
    static func bot(_ id: String) -> ModelDefault? {
        guard let result = row("profiles/local-default/profile-state.db", id: id, sql: botSQL),
              result.count == 5, let name = result[0], let agent = result[1] else { return nil }
        return ModelDefault(id: id, name: name, agent: agent, model: result[2] ?? "default",
                            effort: result[3] ?? "default", otherOptions: result[4] != "0")
    }

    static func current(_ session: String) -> ChatModel? {
        let sql = """
        SELECT json_extract(record_json,'$.provider'), json_extract(record_json,'$.options.model'),
               json_extract(record_json,'$.options.effort'),
               json_extract(record_json,'$.stagedTargetSelection.agent'),
               json_extract(record_json,'$.stagedTargetSelection.options.model'),
               json_extract(record_json,'$.stagedTargetSelection.options.effort')
          FROM agent_session_records
         WHERE session_id = ?1 AND json_extract(record_json,'$.sessionId') = ?1
           AND json_extract(record_json,'$.location.executionHostId') = 'local'
         LIMIT 2
        """
        guard let result = row("agent-session-domain.db", id: session, sql: sql),
              result.count == 6, let agent = result[0] else { return nil }
        return ChatModel(agent: agent, model: result[1], effort: result[2],
                         stagedAgent: result[3], stagedModel: result[4], stagedEffort: result[5])
    }
}
