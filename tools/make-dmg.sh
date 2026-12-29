#!/bin/bash
# 把 build/SmallZip.zip 裡的 App 做成安裝映像檔 build/SmallZip.dmg。先執行 ./build.sh --release。
# 視窗的排版由 Finder 設定，第一次執行時 macOS 會問要不要允許控制 Finder。
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[ ! -e /Volumes/SmallZip ] || { echo "請先退出「SmallZip」磁碟再執行。" >&2; exit 1; }
WORK="$(mktemp -d)"; MOUNTED=
trap '[ -z "$MOUNTED" ] || hdiutil detach -quiet "$MOUNTED" || true; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root/.background"
ditto -x -k build/SmallZip.zip "$WORK/root"
ln -s /Applications "$WORK/root/Applications"
swiftc -o "$WORK/background" tools/dmg-background.swift
"$WORK/background" "$WORK/root/.background/background.tiff"
hdiutil create -quiet -srcfolder "$WORK/root" -volname SmallZip -fs HFS+ -format UDRW "$WORK/rw.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$WORK/rw.dmg"; MOUNTED=/Volumes/SmallZip
osascript <<'EOF'
tell application "Finder"
    tell disk "SmallZip"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 160, 800, 588}
        set options to the icon view options of container window
        set arrangement of options to not arranged
        set icon size of options to 112
        set text size of options to 13
        set background picture of options to file ".background:background.tiff"
        set position of item "SmallZip.app" of container window to {160, 175}
        set position of item "Applications" of container window to {440, 175}
        update without registering applications
        delay 1
        close
    end tell
end tell
EOF
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$MOUNTED/.DS_Store" ] && break; sleep 1; done
[ -s "$MOUNTED/.DS_Store" ] || { echo "Finder 沒有存下排版。" >&2; exit 1; }
rm -rf "$MOUNTED/.fseventsd" "$MOUNTED/.Trashes"
sync; hdiutil detach -quiet "$MOUNTED"; MOUNTED=
rm -f build/SmallZip.dmg
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o build/SmallZip.dmg
hdiutil verify -quiet build/SmallZip.dmg
shasum -a 256 build/SmallZip.dmg
