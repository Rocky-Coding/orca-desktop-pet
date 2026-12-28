#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD"
assets="$root/../经典Q版头像/状态参考"
target="$root/../桌宠助手.app"
work="$root/.build"
stage="$work/Package.app"
res="$stage/Contents/Resources"
mkdir -p "$work/cache" "$stage/Contents/MacOS" "$res/Characters"
arch="$(uname -m)"
case "$arch" in
  arm64|x86_64) ;;
  *) echo "不支持的 CPU 架构：$arch" >&2; exit 1 ;;
esac
flags=(-swift-version 5 -parse-as-library -module-cache-path "$work/cache" -target "${arch}-apple-macosx13.0")
plutil -lint Info.plist
cp Info.plist "$stage/Contents/"
cp Artwork.md "$assets/LICENSE.md" "$res/"
for id in gpt gemini deepseek claude; do
  mkdir -p "$res/Characters/$id"
  for pose in idle listening thinking reading writing searching running delegating asking happy proud oops; do
    base="$pose"
    if [[ "$id" == claude && ( "$pose" == happy || "$pose" == reading ) ]]; then base="$pose-2"; fi
    cp "$assets/$id/$base.webp" "$res/Characters/$id/$pose.webp"
    cmp -s "$assets/$id/$base.webp" "$res/Characters/$id/$pose.webp"
  done
done
echo "已核对 4 位助手的 48 张原图。"
icons="$work/PetDesk.iconset"
mkdir -p "$icons"
if [[ ! -s "$res/PetDesk.icns" || "$assets/gpt/idle.webp" -nt "$res/PetDesk.icns" ]]; then
  xcrun swift - "$assets/gpt/idle.webp" "$work/icon.png" <<'SWIFT'
import AppKit
let image = NSImage(contentsOfFile: CommandLine.arguments[1])!
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 640, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
let height: CGFloat = 640
let width = (height * image.size.width / image.size.height).rounded()
context.cgContext.clear(CGRect(x: 0, y: 0, width: height, height: height))
image.draw(in: NSRect(x: floor((height-width)/2), y: 0, width: width, height: height))
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
SWIFT
  for size in 16 32 128 256 512; do
    for scale in 1 2; do
      px=$((size*scale))
      f="icon_${size}x${size}"
      if [[ $scale == 2 ]]; then f="${f}@2x"; fi
      sips -z "$px" "$px" "$work/icon.png" --out "$icons/$f.png" >/dev/null
    done
  done
  iconutil -c icns "$icons" -o "$res/PetDesk.icns"
fi
[[ "${1:-}" == --assets ]] && exit 0
bridge=(OrcaBridge.swift OrcaFront.swift PetActivity.swift)
product=("${bridge[@]}" NativeOpen.swift ModelControl.swift Voice.swift ChatPanel.swift Desktop.swift)
for suite in PetActivityTests BridgeTests NativeOpenTests ModelControlTests ChatPanelTests DesktopTests; do
  case "$suite" in
    PetActivityTests) sources=(PetActivity.swift);;
    BridgeTests) sources=("${bridge[@]}");;
    NativeOpenTests) sources=("${bridge[@]}" NativeOpen.swift);;
    ModelControlTests) sources=("${bridge[@]}" ModelControl.swift);;
    ChatPanelTests) sources=(Voice.swift ChatPanel.swift);;
    DesktopTests) sources=("${product[@]}");;
  esac
  xcrun swiftc "${flags[@]}" -D TESTING "${sources[@]}" "$suite.swift" -o "$work/$suite"
  "$work/$suite"
done
xcrun swiftc "${flags[@]}" -O "${product[@]}" -o "$stage/Contents/MacOS/PetDesk"
codesign --force --sign - --timestamp=none "$stage"
codesign --verify --strict --deep "$stage"
echo "构建与签名检查通过。"
[[ "${1:-}" == --stage ]] && exit 0
if pgrep -x PetDesk >/dev/null; then echo "请退出桌宠助手后再替换应用。"; exit 1; fi
if [[ -e "$target" ]]; then
  test "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" = local.orca.petdesk
  mv "$target" "$work/Previous-$(date +%Y%m%d-%H%M%S)-$$.app"
fi
mv "$stage" "$target"
echo "桌宠助手已就绪。"
