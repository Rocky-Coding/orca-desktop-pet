# Orca 配套脚本与模板（`orca-companion/`）

桌宠助手与 Orca 的核心联动代码已直接内置在 [`../桌宠助手源码/`](../桌宠助手源码/) 中，本目录提供**开箱即用的环境检查脚本、自定义 Bot 名称绑定工具、开机自启模板与通用 Bot 人设示例**，方便在新 Mac 上快速配置。

## 一、核心 Orca 联动模块位置

所有与 Orca 通信的 Swift 源码均位于 `桌宠助手源码/`：

| 模块 | 职责与 Orca 交互方式 |
| --- | --- |
| `OrcaBridge.swift` | 通过 `/Applications/Orca.app/Contents/Resources/bin/orca` 调用 `bot list`、`bot chats`、`bot chats open`、`agent show`、`agent read`、`agent send`，并以只读模式读取 `orchestration.db`（本人对话核验）和 `profile-state.db`（已读标记） |
| `PetActivity.swift` | 以只读模式查询 `agent-session-domain.db` 的 `journal_chat_state` / `journal_items`，将工具调用与推理流实时映射为思考、阅读、书写、查找、分派、出错等 12 种动作 |
| `ModelControl.swift` | 调用 `orca agent models` / `orca bot set` 并结合只读配置库，支持在气泡小窗中查看当前对话模型及修改 Bot 默认模型/思考强度 |
| `OrcaFront.swift` | 安全拉起并前置 `Orca.app`（`com.stablyai.orca`）主窗口 |
| `NativeOpen.swift` | 右键直达原生客户端（`ChatGPT.app` / `Antigravity.app` / `DeepSeek Harness.app`），对已验证的本地 Codex 会话支持 `codex://threads/<id>` 精确定位 |

> 隐私与安全设计：桌宠对 Orca 本地 SQLite 数据库**仅使用 `SQLITE_OPEN_READONLY` 只读打开**，不写入 Orca 数据库，也不持久化聊天记录或任何凭据。

## 二、配套工具清单

### 1. 环境与连接体检：`check-env.sh`

构建前或遇到“状态未知 / 未找到本机助手”时运行，只读检查 macOS 版本、Xcode Command Line Tools、Orca CLI、当前本机 Bot 列表及匹配状态：

```bash
./orca-companion/check-env.sh
```

### 2. 自定义 Orca Bot 名称映射：`set-bot-names.sh`

桌宠默认按以下 Bot 名称精确匹配本机 Orca Bot：

- `gpt` → `GPT`（兼容 `白龙`）
- `gemini` → `Gemini`
- `deepseek` → `DeepSeek`
- `claude` → `Claude`

如果你的 Orca Bot 使用了其他名字（例如 `GPT-编码`、`Gemini-文档`），**无需修改 Swift 代码**，直接运行脚本绑定即可：

```bash
# 查看当前绑定
./orca-companion/set-bot-names.sh --list

# 绑定指定角色到你的 Orca Bot 名称
./orca-companion/set-bot-names.sh gpt "GPT-编码"
./orca-companion/set-bot-names.sh gemini "Gemini-文档"

# 恢复默认匹配规则
./orca-companion/set-bot-names.sh --reset gpt
# 或全部重置
./orca-companion/set-bot-names.sh --reset-all
```

修改后重新启动 `桌宠助手.app`（或右键点击桌宠选择「刷新状态」）即可生效。

### 3. 可选：开机自启模板：`launchd/local.orca.petdesk.plist.example`

桌宠默认**不自动添加开机启动项**。如果你希望登录 macOS 时自动启动桌宠助手，可参考模板安装：

```bash
REPO_DIR="$(pwd)"
sed "s|__APP_PATH__|${REPO_DIR}/桌宠助手.app|g" \
  orca-companion/launchd/local.orca.petdesk.plist.example \
  > "$HOME/Library/LaunchAgents/local.orca.petdesk.plist"

launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.orca.petdesk.plist"
```

如需取消开机自启：

```bash
launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.orca.petdesk.plist" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/local.orca.petdesk.plist"
```

### 4. 通用 Orca Bot 配置参考：`bot-templates/README.md`

如果你刚安装 Orca 还没有创建 4 位助手，可参考 [`bot-templates/README.md`](bot-templates/README.md) 在 Orca 中新建 `GPT`、`Gemini`、`DeepSeek`、`Claude` 四个本机 Bot。
