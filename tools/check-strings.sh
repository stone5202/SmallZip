#!/bin/bash
# 擷取介面文字並檢查翻譯。--list 只列出需要翻譯的句子。
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
swiftc -swift-version 5 -target arm64-apple-macos14.0 -emit-localized-strings -emit-localized-strings-path "$WORK" -o "$WORK/app" Sources/main.swift Sources/Core/*.swift Sources/Shared/*.swift Sources/UI/*.swift 2>&1 | { grep -E '(error|warning):' | sort -u || true; }
swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-name SmallZipFinder -parse-as-library -emit-localized-strings -emit-localized-strings-path "$WORK" -emit-library -o "$WORK/finder" Sources/Shared/*.swift Sources/Finder/*.swift
python3 -I tools/strings.py "$WORK" "$@"
