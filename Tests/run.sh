#!/bin/bash
# 核心測試：產生各種壓縮檔再用真的 7zz 解開。
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d)"; trap 'chmod -R u+rwx "$WORK"; rm -rf "$WORK"' EXIT
Z="$PWD/Vendor/7zip/7zz"
/usr/bin/python3 -I Tests/make_fixtures.py "$WORK"
( cd "$WORK"; mkdir src; echo hello > src/a.txt; dd if=/dev/urandom of=src/big.bin bs=1m count=30 2>/dev/null
  "$Z" a '-ppass 1' -mem=AES256 enc.zip src/a.txt >/dev/null; "$Z" a '-p密碼 1' -mhe=on enc.7z src/a.txt >/dev/null
  "$Z" a -mx1 -v10m vol.7z src >/dev/null; cp vol.7z.001 miss.7z.001
  /usr/bin/python3 -I -c "
import random;r=random.Random(1);w=[bytes(r.choices(b'abcdefgh ',k=9)) for _ in range(5000)]
f=open('text.bin','wb')
for _ in range(25): f.write(b''.join(r.choices(w,k=500000)))"
  "$Z" a -m0=PPMd slow.7z text.bin >/dev/null; rm text.bin
  cp one.zip '[特殊]*? 名.zip'; head -c 120 big5.zip > cut.zip; echo nope > no.zip
  /usr/bin/python3 -I -c "
b=bytearray(open('big5.zip','rb').read());i=b.find('報告'.encode());b[i]^=1;open('crc.zip','wb').write(b)" )
( cd "$WORK"; mkdir -p mac/夾; echo 1 > mac/報告.txt; echo 2 > mac/夾/a.txt; echo 4 > mac/夾/a2.txt
  xattr -w com.apple.metadata:test 標籤 mac/報告.txt; xattr -w com.apple.metadata:test 夾標籤 mac/夾; xattr -w com.apple.metadata:test 唯讀 mac/夾/a.txt; chmod 444 mac/夾/a.txt
  tar cf mac.tar mac
  (cd mac; tar cf ../dot.tar .)
  # tar 不會打包使用者自己的「._」檔，用 Python 補進去
  /usr/bin/python3 -I -c "
import tarfile,io
with tarfile.open('mac.tar','a') as t:
    for n,b in (('mac/夾/._孤兒.txt',b'3'),('mac/夾/._a3.txt',b'fake'),('mac/夾/a3.txt',b'5')): i=tarfile.TarInfo(n); i.size=len(b); t.addfile(i,io.BytesIO(b))"
  compress -c mac.tar > mac.taz; tar --lzma --format raw -cf mac.tar.lzma mac.tar 2>/dev/null || tar --lzma --format=pax -cf mac.tar.lzma @mac.tar
  "$Z" a -tzip fmt.zipx src/a.txt >/dev/null; cp fmt.zipx fmt.jar; cp fmt.zipx fmt.cbz; "$Z" a -twim fmt.wim src/a.txt >/dev/null; echo src/a.txt | cpio -o --quiet > fmt.cpio 2>/dev/null
  compress -c src/a.txt > 單檔.txt.Z;
  mkdir ro ro-out; cp one.zip ro/ )
swiftc -swift-version 5 -target arm64-apple-macos14.0 -o "$WORK/tests" Sources/Core/*.swift Tests/main.swift
"$WORK/tests" "$WORK" "$Z"
