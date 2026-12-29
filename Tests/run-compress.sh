#!/bin/bash
# 壓縮測試：建立各種壓縮檔，再解開比對、檢查檔名位元組。
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d)"; trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
( cd "$WORK"; mkdir -p src/資料夾/sub src/壞檔名 src/特殊 src/other/資料夾 src/noread src/many; cd src
  echo 報告 > 資料夾/報告許功蓋.txt; echo x > 資料夾/.DS_Store; echo x > 資料夾/._報告許功蓋.txt; echo x > 資料夾/sub/._run; echo A=1 > 資料夾/.env
  echo '#!/bin/sh' > 資料夾/sub/run; chmod 755 資料夾/sub/run; ln -s 報告許功蓋.txt 資料夾/link; ln -s sub 資料夾/dirlink
  echo 1 > '壞檔名/a:b?.txt'; echo 1 > 壞檔名/CON.txt; echo 1 > '壞檔名/結尾. '; echo 1 > 特殊/堃😀.txt; echo 1 > a.txt; echo 1 > a.csv
  echo ok > noread/ok; echo no > noread/secret; chmod 000 noread/secret
  /usr/bin/python3 -I -c "
import random;r=random.Random(1);w=[bytes(r.choices(b'abcdefgh ',k=9)) for _ in range(5000)]
f=open('big.bin','wb')
for _ in range(12): f.write(b''.join(r.choices(w,k=500000)))
open('random.bin','wb').write(r.randbytes(25*1024*1024))
for i in range(3000): open(f'many/檔{i}.txt','w').write('%04d'%i)" )
mkdir "$WORK/m"; cp Tests/compress.swift "$WORK/m/main.swift"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -o "$WORK/tests" Sources/Core/*.swift "$WORK/m/main.swift"
"$WORK/tests" "$WORK" "$PWD/Vendor/7zip/7zz"
