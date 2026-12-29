#!/bin/bash
# 修改壓縮檔的測試：加入、刪除、改名，確認其他檔案和檔名不變、失敗時原檔不動。
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d)"; trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
Z="$PWD/Vendor/7zip/7zz"
/usr/bin/python3 -I Tests/make_fixtures.py "$WORK"
( cd "$WORK"; mkdir -p s/夾/子 new/新夾; echo a > s/夾/甲.txt; echo b > s/夾/子/乙.txt; echo c > s/top.txt; echo d > 's/@-怪*名?.txt'
  echo n > new/新增.txt; echo m > new/新夾/內.txt; echo x > new/新夾/.DS_Store; echo x > new/新夾/._內.txt; ln -s 內.txt new/新夾/link; echo C2 > new/甲.txt; echo no > new/讀不到.txt; chmod 000 new/讀不到.txt
  cd s; "$Z" a ../n.zip . >/dev/null; "$Z" a ../n.7z . >/dev/null; "$Z" a -mhe=on -psecret ../h.7z . >/dev/null; "$Z" a -psecret ../p.7z . >/dev/null; "$Z" a -mem=AES256 -psecret ../p.zip . >/dev/null; "$Z" a -psecret ../c.zip . >/dev/null
  tar cf ../n.tar . ; "$Z" a ../long.tar . >/dev/null; "$Z" a -v1k ../vol.zip . >/dev/null; cp ../n.zip ../n.epub )
mkdir "$WORK/m"; cp Tests/edit.swift "$WORK/m/main.swift"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -larchive -o "$WORK/tests" Sources/Core/*.swift Sources/Preview/ArchivePeek.swift "$WORK/m/main.swift"
"$WORK/tests" "$WORK" "$Z"
