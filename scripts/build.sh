#!/usr/bin/env bash
# Build Folio.app (release) into ./build. Needs only the Command Line Tools.
#
#   scripts/build.sh            build
#   scripts/build.sh --run      build, then (re)launch from ./build
#   scripts/build.sh --install  build, copy to /Applications and launch
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
NAME=Folio
APP="$ROOT/build/$NAME.app"
ICNS="$ROOT/Resources/AppIcon.icns"

echo "▸ 编译 (release)…"
swift build -c release --product "$NAME"
BIN="$(swift build -c release --show-bin-path)/$NAME"

if [[ ! -f "$ICNS" || "$ROOT/scripts/make_icon.swift" -nt "$ICNS" ]]; then
  echo "▸ 生成图标…"
  TMP="$(mktemp -d)"
  swift "$ROOT/scripts/make_icon.swift" "$TMP/icon.png"
  mkdir "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o "$ICNS"
  rm -rf "$TMP"
fi

echo "▸ 组装 $NAME.app…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
strip -x "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$ICNS" "$APP/Contents/Resources/"
cp -R Resources/web Resources/guide "$APP/Contents/Resources/"
find "$APP" -name .DS_Store -delete

echo "▸ 签名 (ad-hoc)…"
codesign --force --sign - --options runtime "$APP"
codesign --verify --strict "$APP"
echo "✓ $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"

quit() { osascript -e "quit app id \"local.folio.reader\"" >/dev/null 2>&1 || true; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x "$NAME" >/dev/null || return 0; sleep 0.2; done; }
case "${1:-}" in
  --run) quit; open "$APP" ;;
  --install)
    OLD="$(defaults read "/Applications/$NAME.app/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
    if [[ -e "/Applications/$NAME.app" && "$OLD" != local.folio.reader ]]; then
      echo "✗ /Applications/$NAME.app 是另一个应用（${OLD:-未知}），没有覆盖它。" >&2; exit 1
    fi
    quit
    rm -rf "/Applications/$NAME.app"
    cp -R "$APP" /Applications/
    echo "✓ 已安装到 /Applications/$NAME.app"
    open "/Applications/$NAME.app"
    ;;
esac
