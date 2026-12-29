#!/bin/bash
# 介面流程測試。run-ui.sh 測拖放、密碼、視窗；run-ui.sh safety 測存回和結束時不會弄丟修改。
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
Z="$PWD/Vendor/7zip/7zz"; DATA="$WORK/data"; mkdir "$DATA"
/usr/bin/python3 -I Tests/make_fixtures.py "$DATA"
( cd "$DATA"; echo hello > a.txt; "$Z" a '-ppass 1' -mem=AES256 enc.zip a.txt >/dev/null; "$Z" a '-ppass 1' -mhe=on enc.7z a.txt >/dev/null; echo nope > no.zip
  for i in 1 2 3; do echo $i > p$i.txt; "$Z" a '-psame' p$i.zip p$i.txt >/dev/null; done; "$Z" a '-psame' -mhe=on p4.7z p1.txt >/dev/null; "$Z" a '-pother' p5.zip p2.txt >/dev/null
  mkdir -p t/甲/報告夾 t/乙; echo 1 > t/甲/報告.txt; echo 22 > t/乙/報告.txt; echo 3 > t/甲/報告夾/報告清單.txt; echo 4 > t/其他.txt; (cd t; "$Z" a ../tree.zip . >/dev/null) )
APP="$WORK/T.app/Contents"; mkdir -p "$APP/MacOS" "$APP/Resources"; cp "$Z" "$APP/Resources/"
mkdir "$WORK/src"; cp "Tests/${1:-ui}.swift" "$WORK/src/main.swift"; SOURCES="${SOURCES:-Sources}"
swiftc ${FLAGS:-} -swift-version 5 -target arm64-apple-macos14.0 -F Vendor/Sparkle -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" -o "$APP/MacOS/T" "$WORK/src/main.swift" "$SOURCES"/Core/*.swift "$SOURCES"/Shared/*.swift "$SOURCES"/UI/*.swift 2>&1 | grep error: || true
"$APP/MacOS/T" "$DATA"
