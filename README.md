# Orca 原生 macOS 桌宠助手（4 位经典 Q 版）

一款专为 **macOS + [Orca](https://github.com/stablyai/orca)** 打造的原生 Swift 桌面宠物与快捷交互助手（`PetDesk` / `local.orca.petdesk`），支持同时在桌面上陪伴你的 4 位 AI 助手：**GPT 白龙**、**Gemini 猫娘**、**DeepSeek 鲸鱼娘**、**Claude 橘发女孩**。

> 本仓库仅包含 macOS 原生 Swift 源码、非商用 Q 版立绘素材与通用 Orca 配套脚本，**不含任何密钥、个人配置或聊天记录**，直接克隆即可在本地编译运行。

---

## 功能亮点

- **12 种实时工作姿势**：根据 Orca 当前会话的实时事件自动切换立绘（待机、倾听、思考、阅读、书写、查找、分派、奔跑、等待确认、开心、得意庆祝、困惑），带未读小红点提醒。
- **桌面轻量气泡对话**：单击任意桌宠即可弹出独立输入框（支持多对话切换、独立草稿保存、回车发送 / Shift+回车换行）。
- **本机中文语音听写**：内置 macOS 原生离线中文语音识别，听写内容先填入草稿，确认后再发送，不保存录音文件。
- **模型与思考强度快捷查看/调整**：直接查看当前对话模型，也可经二次确认后调整对应 Orca Bot 的默认模型与思考强度（Reasoning Effort）。
- **双入口一键跳转**：双击桌宠直接前置打开 Orca 中当前选中的对话；右键可跳转至原生桌面客户端（ChatGPT / Antigravity / DeepSeek Harness），Codex 对话支持精准定位线程。
- **零侵入隐私设计**：仅通过 `/Applications/Orca.app` 官方捆绑 CLI 与只读 SQLite 交互，不修改 Orca 数据库、不上传任何内容。

---

## 目录结构

```text
orca-desktop-pet/
├── README.md                              # 本说明文档
├── 桌宠助手源码/                           # macOS 原生 Swift 应用源码 + 6 套单元测试
│   ├── OrcaBridge.swift                   # Orca CLI 桥接、本人主对话核验、已读标记只读查询
│   ├── PetActivity.swift                  # 只读解析 Orca 会话日志，映射 12 种实时工作姿势
│   ├── ModelControl.swift                 # 模型目录读取与 Bot 默认模型/思考强度调整
│   ├── OrcaFront.swift                    # Orca 与原生客户端窗口安全前置控制
│   ├── NativeOpen.swift                   # 原生客户端跳转与 Codex 线程精确定位
│   ├── Desktop.swift                      # 桌面悬浮窗、菜单栏爪印、显隐与多显示器位置记忆
│   ├── ChatPanel.swift                    # 独立气泡输入框、对话切换与草稿管理
│   ├── Voice.swift                        # macOS 本机离线中文语音听写
│   ├── *Tests.swift                       # 6 套离线单元测试（构建时自动执行）
│   ├── build.sh                           # 一键测试、编译、签名并生成 桌宠助手.app
│   ├── update.sh & Tools/Update.swift     # 原子安全热更新工具（有草稿/听写时自动保护暂停）
│   └── 使用说明.md                         # 详细交互操作与状态对照手册
├── orca-companion/                        # Orca 配套检测脚本、Bot 名称绑定与模板
│   ├── README.md                          # Orca 联动模块架构与脚本详细用法
│   ├── check-env.sh                       # 一键环境与 Orca Bot 连通性体检脚本
│   ├── set-bot-names.sh                   # 自定义 Orca Bot 名称绑定工具（免改源码）
│   ├── bot-templates/README.md            # 在 Orca 中新建 4 位配套 Bot 的通用指南
│   └── launchd/local.orca.petdesk.plist.example  # 可选开机自启 LaunchAgent 模板
└── 经典Q版头像/                            # 4 位角色头像、48 张多状态 WebP 立绘与授权声明
    ├── GPT白龙.webp / Gemini.webp / DeepSeek.webp / Claude.webp
    ├── GPT 白龙 · 经典 Q 版.codex-pet/    # 可选：可直接导入 Orca / Codex 的自定义角色包
    ├── 状态参考/                           # 48 张动作立绘 + 动作对照文档
    └── LICENSE.md                         # CrossPet 素材 CC BY-NC-SA 4.0 许可声明
```

---

## 环境依赖

| 依赖项 | 要求 | 说明 |
| --- | --- | --- |
| 操作系统 | **macOS 13.0+** | 同时支持 Apple Silicon（`arm64`）与 Intel（`x86_64`） |
| 编译工具 | **Xcode Command Line Tools** | 未安装请执行 `xcode-select --install` |
| 宿主应用 | **Orca 桌面端** | 安装至 `/Applications/Orca.app`，并已登录至少一个 Agent 引擎 |
| Agent 客户端（按需） | Codex / Antigravity / DeepSeek Harness / Claude | 在 Orca 中启用了哪些就配哪些，不必全部安装 |

---

## 快速上手（一步步部署）

### 第 1 步：克隆仓库

```bash
git clone https://github.com/Rocky-Coding/orca-desktop-pet.git
cd orca-desktop-pet
```

### 第 2 步：在 Orca 中准备你的本机 Bot

打开 `/Applications/Orca.app`，确认本机已经创建了对应 Bot（详细推荐见 [`orca-companion/bot-templates/README.md`](orca-companion/bot-templates/README.md)）：

- **零配置默认名称**：将你的本机 Bot 命名为 **`GPT`**、**`Gemini`**、**`DeepSeek`**、**`Claude`**（只需创建你实际用到的几位，其余可在桌宠菜单栏中隐藏）。
- **如果你已经给 Bot 起了别的名字**（例如 `GPT-编码`、`Gemini-文档`），无需改代码，直接用配套脚本绑定：
  ```bash
  ./orca-companion/set-bot-names.sh gpt "GPT-编码"
  ./orca-companion/set-bot-names.sh gemini "Gemini-文档"
  ```

> 头像导入（可选）：在 Orca 的 Bot 设置里可以直接选用 `经典Q版头像/` 下的 4 张 `.webp` 作为头像。

### 第 3 步：运行环境与连接体检

```bash
./orca-companion/check-env.sh
```

脚本会只读检查 macOS 版本、Swift 工具链、Orca 运行状态以及 4 个角色与你本机 Orca Bot 的匹配情况。

### 第 4 步：一键测试并编译生成 `桌宠助手.app`

```bash
cd 桌宠助手源码
./build.sh
```

`build.sh` 会自动完成：
1. 核对 4 位助手的全部 48 张立绘并生成应用图标 `PetDesk.icns`；
2. 编译并运行全部 **6 套 Swift 单元测试**（离线运行，不触碰真实会话）；
3. 编译 Release 可执行文件并进行本地 Ad-hoc 签名与完整性校验；
4. 在仓库根目录生成 **`桌宠助手.app`**。

### 第 5 步：启动使用

回到仓库根目录双击打开 **`桌宠助手.app`**（或在终端执行 `open ../桌宠助手.app`）。

- 首次启动默认显示 **GPT、Gemini、DeepSeek** 三位角色；点击顶部菜单栏的**爪印图标**可随时勾选显示 **Claude**、单独隐藏某位角色或重置位置。
- 如果 Orca 自身开启了内置宠物，建议在 Orca 设置中关闭，避免桌面同时出现两只重复角色。
- 更多交互细节（手势、快捷键、未读规则、状态对照表）请阅读 [`桌宠助手源码/使用说明.md`](桌宠助手源码/使用说明.md)。

### 第 6 步（可选）：配置开机自启或日后更新

- **开机自启**：参考 [`orca-companion/README.md`](orca-companion/README.md) 使用 `local.orca.petdesk.plist.example` 安装 LaunchAgent。
- **日后拉取更新代码后重新构建并热重载**：
  ```bash
  cd 桌宠助手源码
  ./update.sh
  ```
  `update.sh` 会在保留旧版备份的前提下自动测试、编译并重启桌宠，如果当前有未发送的草稿或正在语音听写会自动暂停以防丢失。

---

## 常见问题排查

1. **桌宠一直显示「状态未知」或悬停提示「未找到唯一的本机助手」**
   - 先确认 `/Applications/Orca.app` 正在运行，且目标 Bot 至少有一个未关闭的**主对话（Home Chat）**。
   - 运行 `./orca-companion/check-env.sh` 查看本机 Bot 实际名称；如果名称不是默认的 `GPT` / `Gemini` / `DeepSeek` / `Claude`，用 `./orca-companion/set-bot-names.sh <role> "<实际名称>"` 绑定后右键点桌宠「刷新状态」。
   - 如果本机存在两个同名的 Bot，请先在 Orca 中重命名以保证名称唯一。
2. **首次打开 `桌宠助手.app` 时 macOS 提示“无法验证开发者”**
   - 本机通过 `./build.sh` 现场编译并使用 Ad-hoc 签名，一般可直接打开；若仍受 Gatekeeper 拦截，在「系统设置 → 隐私与安全性」底部点击「仍要打开」，或右键 `桌宠助手.app` 选择「打开」。
3. **点击麦克风无法语音听写**
   - 语音功能使用 macOS 本机离线中文听写，首次点击会弹出权限提示；如曾误点拒绝，请前往「系统设置 → 隐私与安全性」分别开启**麦克风**和**语音识别**中对 `桌宠助手` 的授权，并确认系统已下载中文听写离线模型。
4. **桌宠输入框能不能发密码 / API Key？**
   - **请勿在桌宠输入框发送口令、API Key、Token 等敏感信息**。桌宠通过调用本机 `orca agent send` 传递消息，文本会短暂出现在本机进程参数中。

---

## 素材授权与致谢

- 角色立绘来自社区开源项目 [CrossPet](https://github.com/lokicorvus/crosspet)，白龙与鲸鱼娘原设来自 ZipZipPipe / 上善无形，Gemini 与 Claude 采用社区二创设定。
- 所有角色素材遵循 **[CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hans)** 许可协议：**仅限非商业使用，分享与改编请保留原署名及 `LICENSE.md`**。详见 [`桌宠助手源码/Artwork.md`](桌宠助手源码/Artwork.md) 与 [`经典Q版头像/LICENSE.md`](经典Q版头像/LICENSE.md)。
