#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ORCA_APP="/Applications/Orca.app"
ORCA_BIN="$ORCA_APP/Contents/Resources/bin/orca"
ORCA_DATA_DIR="$HOME/Library/Application Support/Orca"
PET_APP="$REPO_ROOT/桌宠助手.app"
PREF_DOMAIN="local.orca.petdesk"

pass() { printf '[OK]   %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; }
fail() { printf '[FAIL] %s\n' "$1"; }

echo "=== Orca 桌宠助手环境检查 ==="

# 1. macOS & Arch
os_ver="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
os_major="${os_ver%%.*}"
arch="$(uname -m)"
if [[ "$os_major" =~ ^[0-9]+$ ]] && (( os_major >= 13 )); then
  pass "macOS $os_ver ($arch)"
else
  fail "需要 macOS 13.0 及以上，当前为 $os_ver ($arch)"
fi

# 2. Xcode Command Line Tools
missing_tools=()
for tool in swiftc codesign iconutil sips plutil; do
  if ! xcrun --find "$tool" >/dev/null 2>&1 && ! command -v "$tool" >/dev/null 2>&1; then
    missing_tools+=("$tool")
  fi
done
if (( ${#missing_tools[@]} == 0 )); then
  swift_ver="$(xcrun swiftc --version 2>/dev/null | head -n 1 || echo swiftc)"
  pass "构建工具链就绪：$swift_ver"
else
  fail "缺少构建工具：${missing_tools[*]}（请运行 xcode-select --install）"
fi

# 3. Orca installation & running state
if [[ -x "$ORCA_BIN" ]]; then
  orca_ver="$("$ORCA_BIN" --version 2>/dev/null || echo unknown)"
  pass "已安装 Orca CLI：$orca_ver ($ORCA_BIN)"
else
  fail "未找到 $ORCA_BIN，请确认已将 Orca.app 安装到 /Applications/Orca.app"
fi

if pgrep -f "/Applications/Orca.app/Contents/MacOS/Orca" >/dev/null 2>&1; then
  pass "Orca.app 正在运行"
  orca_running=1
else
  warn "Orca.app 当前未运行（启动 Orca 后才能连接桌宠）"
  orca_running=0
fi

# 4. Orca local SQLite databases (read-only existence check)
for rel in "orchestration.db" "agent-session-domain.db" "profiles/local-default/profile-state.db"; do
  if [[ -f "$ORCA_DATA_DIR/$rel" ]]; then
    pass "本机 Orca 数据文件存在：$rel"
  else
    warn "未发现 $rel（首次运行 Orca 并创建对话后会自动生成）"
  fi
done

# 5. Bot matching check
if (( orca_running == 1 )) && [[ -x "$ORCA_BIN" ]]; then
  echo ""
  echo "--- 本机 Orca Bot 匹配核对 ---"
  bot_json="$("$ORCA_BIN" bot list --json 2>/dev/null || true)"
  if [[ -n "$bot_json" ]]; then
    python3 - "$PREF_DOMAIN" <<'PY' "$bot_json"
import json, subprocess, sys

domain = sys.argv[1]
raw = sys.argv[2]

def read_pref(key):
    p = subprocess.run(["defaults", "read", domain, key], capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else ""

try:
    data = json.loads(raw)
except Exception as e:
    print(f"[WARN] 无法解析 orca bot list 输出：{e}")
    sys.exit(0)

bots = [b for b in data.get("result", {}).get("bots", []) if b.get("server") is None]
if not bots:
    print("[WARN] 当前本机 Orca 中未发现任何 Bot，请先在 Orca 中创建。")
    sys.exit(0)

print("本机已存在的 Orca Bot：" + ", ".join(f"{b.get('name')} ({b.get('agent')})" for b in bots))

defaults_map = {
    "gpt": ["GPT", "白龙"],
    "gemini": ["Gemini"],
    "deepseek": ["DeepSeek"],
    "claude": ["Claude"],
}

for role, fallback in defaults_map.items():
    custom = read_pref(f"botName.{role}")
    targets = [custom] if custom else fallback
    matched = [b for b in bots if b.get("name") in targets]
    if len(matched) == 1:
        b = matched[0]
        src = "自定义映射" if custom else "默认名称"
        print(f"[OK]   {role:8s} -> 匹配到「{b.get('name')}」(agent={b.get('agent')}, {src})")
    elif len(matched) > 1:
        print(f"[WARN] {role:8s} -> 匹配到多个同名 Bot，请保持名称唯一或使用 set-bot-names.sh 指定")
    else:
        print(f"[WARN] {role:8s} -> 未匹配（期望 {targets}）。如已有对应 Bot，可运行：./orca-companion/set-bot-names.sh {role} \"你的Bot名称\"")
PY
  else
    warn "orca bot list 未返回结果，请确认 Orca 已完全启动"
  fi
fi

# 6. Optional native desktop clients
echo ""
echo "--- 可选原生客户端检测（用于右键快速跳转）---"
for app_name in "ChatGPT" "Antigravity" "DeepSeek Harness"; do
  if [[ -d "/Applications/${app_name}.app" ]]; then
    pass "已安装 /Applications/${app_name}.app"
  else
    warn "未安装 /Applications/${app_name}.app（可选，不影响 Orca 桌宠主功能）"
  fi
done

# 7. Built PetDesk app health check
echo ""
echo "--- 桌宠应用包检查 ---"
if [[ -x "$PET_APP/Contents/MacOS/PetDesk" ]]; then
  pass "已构建 $PET_APP"
  if (( orca_running == 1 )); then
    hc="$("$PET_APP/Contents/MacOS/PetDesk" --health-check 2>/dev/null || true)"
    if [[ -n "$hc" ]]; then
      pass "只读健康检查输出：$hc"
    else
      warn "健康检查未返回输出"
    fi
  fi
else
  warn "尚未构建桌宠助手.app，请运行：cd 桌宠助手源码 && ./build.sh"
fi
