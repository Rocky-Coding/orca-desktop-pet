#!/usr/bin/env bash
set -euo pipefail

DOMAIN="local.orca.petdesk"
ROLES=(gpt gemini deepseek claude)

usage() {
  cat <<'EOF'
用法：
  ./orca-companion/set-bot-names.sh --list
      查看当前 4 位桌宠角色的自定义 Orca Bot 名称映射

  ./orca-companion/set-bot-names.sh <role> "<Orca中的Bot名称>"
      将指定角色绑定到自定义名称的本机 Orca Bot
      <role> 可选：gpt | gemini | deepseek | claude

  ./orca-companion/set-bot-names.sh --reset <role>
      清除指定角色的自定义映射，恢复默认名称匹配

  ./orca-companion/set-bot-names.sh --reset-all
      清除全部自定义映射，恢复默认名称匹配

示例：
  ./orca-companion/set-bot-names.sh gpt "GPT-编码"
  ./orca-companion/set-bot-names.sh gemini "Gemini-文档"
EOF
}

valid_role() {
  local r="$1"
  for item in "${ROLES[@]}"; do
    [[ "$item" == "$r" ]] && return 0
  done
  return 1
}

if (( $# == 0 )); then
  usage
  exit 0
fi

case "$1" in
  -h|--help)
    usage
    exit 0
    ;;
  --list)
    echo "当前自定义 Bot 名称映射（domain: ${DOMAIN}）："
    for r in "${ROLES[@]}"; do
      val="$(defaults read "$DOMAIN" "botName.$r" 2>/dev/null || true)"
      if [[ -n "$val" ]]; then
        printf '  %-10s -> %s（自定义）\n' "$r" "$val"
      else
        printf '  %-10s -> <默认匹配>\n' "$r"
      fi
    done
    ;;
  --reset)
    if (( $# != 2 )) || ! valid_role "$2"; then
      echo "错误：请提供有效角色名（gpt | gemini | deepseek | claude）" >&2
      exit 2
    fi
    defaults delete "$DOMAIN" "botName.$2" 2>/dev/null || true
    echo "已恢复 $2 的默认名称匹配。如桌宠正在运行，请重启桌宠助手或右键刷新状态。"
    ;;
  --reset-all)
    for r in "${ROLES[@]}"; do
      defaults delete "$DOMAIN" "botName.$r" 2>/dev/null || true
    done
    echo "已恢复全部 4 位角色的默认名称匹配。如桌宠正在运行，请重启桌宠助手或右键刷新状态。"
    ;;
  *)
    if (( $# != 2 )) || ! valid_role "$1"; then
      usage >&2
      exit 2
    fi
    role="$1"
    name="$2"
    if [[ -z "${name// /}" ]]; then
      echo "错误：Bot 名称不能为空。" >&2
      exit 2
    fi
    defaults write "$DOMAIN" "botName.$role" -string "$name"
    echo "已将角色 $role 绑定到本机 Orca Bot：「$name」"
    echo "提示：请重启桌宠助手.app（或右键点桌宠 -> 刷新状态）使配置生效。"
    ;;
esac
