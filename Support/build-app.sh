#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity=${TERN_SIGN_IDENTITY:--}
[[ $(uname -m) == arm64 ]] || { echo '当前仅固定了 arm64 内核' >&2; exit 1; }
expected=$(awk -F '"' '/let pinnedDigest = / {print $(NF-1)}' BridgeKit/Contract.swift)
[[ ${#expected} == 64 && $(shasum -a 256 mihomo | cut -d' ' -f1) == "$expected" ]] || { echo 'Mihomo 校验失败' >&2; exit 1; }
python=${TERN_PYTHON:-.venv/bin/python3}
yaml=$("$python" -c 'import pathlib,yaml; print(pathlib.Path(yaml.__file__).parent)')
configuration=release
if [[ ${1:-} == --development ]]; then
  [[ $identity == - ]] || { echo '开发宿主仅支持本机调试签名' >&2; exit 1; }
  configuration=debug
  TERN_OUTPUT_DIR="$PWD/.build/development"
fi
swift build -c "$configuration"
bin=$(swift build -c "$configuration" --show-bin-path)
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Tern.app"
c="$app/Contents"; m="$c/MacOS"; r="$c/Resources"
mkdir -p "$m" "$r/assets" "$r/yaml" "$c/Library/LaunchDaemons"
cp Support/Info.plist "$c/"
iconset="$stage/AppIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -Z "$size" assets/icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -Z "$((size * 2))" assets/icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$r/AppIcon.icns"
if command -v magick >/dev/null; then
  "$python" Support/optimize-icon.py "$r/AppIcon.icns"
  iconutil -c iconset "$r/AppIcon.icns" -o "$stage/check.iconset"
fi
cp Support/app.tern.mac.bridge.plist "$c/Library/LaunchDaemons/"
cp "$bin/Tern" "$bin/TernGuard" "$bin/TernBridge" mihomo "$m/"
cp -R assets/rules "$r/assets/"
cp import.py "$r/"; cp assets/title-48.png "$r/assets/"
cp "$yaml"/*.py "$r/yaml/"
"$python" -B -I -c 'import sys; sys.path.insert(0,sys.argv[1]); import yaml; assert yaml.safe_load("ok: true")["ok"]' "$r"
# XPC requires a team identity. Only team builds need the original, pre-signing bytes.
if [[ $identity != - ]]; then
  gzip -n -c mihomo > "$r/bridge.gz"
fi
flags=(--force --sign "$identity" --options runtime --timestamp=none)
for part in TernGuard mihomo TernBridge; do
  id=app.tern.mac.$part
  if [[ $part == TernBridge ]]; then id=app.tern.mac.bridge; fi
  codesign "${flags[@]}" --identifier "$id" "$m/$part"
done
if [[ $configuration == debug ]]; then
  # Match SwiftPM's local debug host for loading independently built SwiftUI modules.
  codesign --force --sign - --identifier app.tern.mac "$app"
else
  codesign "${flags[@]}" --identifier app.tern.mac "$app"
fi
codesign --verify --strict --deep "$app"
if [[ $identity != - ]]; then
  gzip -dc "$r/bridge.gz" | cmp - mihomo
  team=$(codesign -dv --verbose=4 "$app" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2}')
  [[ $team =~ ^[A-Z0-9]{10}$ ]]
  for target in "$app" "$m/TernBridge"; do
    id=app.tern.mac; if [[ $target != "$app" ]]; then id=app.tern.mac.bridge; fi
    codesign --verify -R="anchor apple generic and identifier \"$id\" and certificate leaf[subject.OU] = \"$team\"" "$target"
  done
else
  [[ ! -e "$r/bridge.gz" ]]
  echo 'ad-hoc 本地包：无团队身份，增强模式不可用，未公证。'
fi
out="${TERN_OUTPUT_DIR:-$PWD/.build}/Tern.app"
mkdir -p "$(dirname "$out")"
if [[ ${1:-} == --preview ]]; then
  mkdir -p "$PWD/.build/preview"
  out="$PWD/.build/preview/Tern.app"
fi
# Stage beside the destination so replacement only uses same-volume renames.
delivery=$(mktemp -d "$(dirname "$out")/.tern-delivery.XXXXXXXX")
cleanup() {
  if [[ -e "$delivery/previous.app" ]]; then
    if [[ ! -e "$out" ]]; then
      mv "$delivery/previous.app" "$out" || echo "旧包保留在 $delivery/previous.app" >&2
    else
      echo "旧包保留在 $delivery/previous.app" >&2
    fi
  fi
  if [[ ! -e "$delivery/previous.app" ]]; then rm -rf "$delivery"; fi
  rm -rf "$stage"
}
trap cleanup EXIT
mv "$app" "$delivery/next.app"
if [[ -e $out ]]; then mv "$out" "$delivery/previous.app"; fi
mv "$delivery/next.app" "$out"
rm -rf "$delivery/previous.app"
echo "$out"
