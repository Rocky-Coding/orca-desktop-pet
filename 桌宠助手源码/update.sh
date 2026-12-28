#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")"
expected="${PETDESK_SOURCE_DIR:-$PWD}"
if [[ "$PWD" != "$expected" || ! -f Info.plist || ! -f build.sh || ! -f OrcaBridge.swift || -L .build || -L Tools ]]; then
  echo '更新目录缺少桌宠源码文件或存在异常符号链接，已停止。' >&2
  exit 1
fi
mode="${1:---build}"
if (( $# > 1 )); then mode=invalid; fi
case "$mode" in
  --check|--verify) exec xcrun swift -swift-version 5 Tools/Update.swift "$mode" ;;
  --prepared|--build) ;;
  *) echo '用法 ./update.sh [--prepared | --check | --verify]' >&2; exit 2 ;;
esac

mkdir -p .build
if ! mkdir .build/.update.lock; then
  echo '已有更新任务。若上次中断，请先确认没有其他更新在运行。' >&2
  exit 1
fi
# Desktop.applicationShouldTerminate also consults this lock to protect hidden drafts.
trap 'rmdir .build/.update.lock' EXIT
if [[ "$mode" == --build ]]; then
  [[ ! -L .build/Package.app && ! -L .build/Package.app/Contents ]] || exit 1
  ./build.sh --stage
fi
xcrun swift -swift-version 5 Tools/Update.swift --install
