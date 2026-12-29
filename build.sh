#!/bin/bash
# 建置 SmallZip.app（中文名稱「小壓縮」）到 build/。需要 Xcode，只用它的命令列工具。
#   ./build.sh            自己用，有開發憑證就用開發憑證簽
#   ./build.sh --release  對外發布，臨時簽章（開發憑證的名稱含個人信箱），另外產生 build/SmallZip.zip
set -euo pipefail
cd "$(dirname "$0")"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
BUNDLE_ID=net.yuchenhome.smallzip
TARGET=arm64-apple-macos14.0
# 「文件」資料夾由 iCloud 管理，會在 App 上加 FinderInfo 讓簽章失敗；先在暫存區組好、簽好再搬回來。
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/SmallZip.app"; RES="$APP/Contents/Resources"; EXT="$APP/Contents/PlugIns/SmallZipFinder.appex"
if [ "${1:-}" = "--release" ]; then IDENTITY=-
else IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}')}"; IDENTITY="${IDENTITY:--}"; fi
mkdir -p "$APP/Contents/MacOS" "$RES" "$EXT/Contents/MacOS" "$EXT/Contents/Resources" "$STAGE/strings"

# 用 -file-prefix-map 把建置電腦的路徑換掉，執行檔裡不會留下使用者名稱。
FLAGS=(-O -swift-version 5 -target "$TARGET" -file-prefix-map "$PWD=." -emit-localized-strings -emit-localized-strings-path "$STAGE/strings")
swiftc "${FLAGS[@]}" -o "$APP/Contents/MacOS/SmallZip" Sources/main.swift Sources/Core/*.swift Sources/Shared/*.swift Sources/UI/*.swift &
MAIN=$!
swiftc "${FLAGS[@]}" -module-name SmallZipFinder -parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$EXT/Contents/MacOS/SmallZipFinder" Sources/Shared/*.swift Sources/Finder/*.swift
wait $MAIN

# 有句子沒翻譯就停下來，不要做出中英夾雜的 App。
python3 -I tools/strings.py "$STAGE/strings"
xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory "$RES"
for language in en zh-Hant; do
    mkdir -p "$RES/$language.lproj"
    cp Resources/$language.lproj/*.strings "$RES/$language.lproj/"
    cp -R "$RES/$language.lproj" "$EXT/Contents/Resources/"
    rm -f "$EXT/Contents/Resources/$language.lproj/ServicesMenu.strings"
done
# 右鍵「服務」的名稱每種語言都要有，缺了系統會改用另一種語言。
python3 -I - <<'EOF'
import plistlib, sys
for language in ("en", "zh-Hant"):
    names = open(f"Resources/{language}.lproj/ServicesMenu.strings", encoding="utf-8").read()
    for service in plistlib.load(open("Info.plist", "rb"))["NSServices"]:
        if f'"{service["NSMenuItem"]["default"]}" = ' not in names: sys.exit(f"{language} 少了服務名稱：" + service["NSMenuItem"]["default"])
EOF
cp Info.plist "$APP/Contents/Info.plist"
cp Sources/Finder/Info.plist "$EXT/Contents/Info.plist"
cp Vendor/7zip/7zz "$RES/7zz"
cp Vendor/7zip/License.txt "$RES/7-Zip-License.txt"
cp LICENSE "$RES/LICENSE.txt"
cp Resources/*.icns "$RES/"
strip -x "$APP/Contents/MacOS/SmallZip" "$EXT/Contents/MacOS/SmallZipFinder"
xattr -cr "$APP"
codesign --force --sign "$IDENTITY" "$RES/7zz" 2>/dev/null
codesign --force --sign "$IDENTITY" --entitlements Sources/Finder/Finder.entitlements "$EXT" 2>/dev/null
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP" 2>/dev/null
codesign --verify --deep --strict "$APP"

mkdir -p build
if [ "${1:-}" = "--release" ]; then
    # 對外的檔案裡不能有個人資訊。
    if grep -rlaE '/Users/|Apple Development:' "$APP"; then echo "上面的檔案含有個人資訊，沒有產生發布檔。" >&2; exit 1; fi
    rm -f build/SmallZip.zip
    ditto -c -k --norsrc --keepParent "$APP" build/SmallZip.zip
    shasum -a 256 build/SmallZip.zip
else
    rm -rf build/SmallZip.app
    ditto "$APP" build/SmallZip.app
    echo "Built: build/SmallZip.app"
fi
