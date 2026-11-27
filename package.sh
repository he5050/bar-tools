#!/bin/bash
# 打包脚本：构建 + 压缩成可发布的 zip + 校验和
#   ./package.sh             通用二进制（arm64 + x86_64）
#   BT_ARCHS=arm64 ./package.sh   只打本机架构
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")"
ARCHS="${BT_ARCHS:-arm64,x86_64}"
NAME="BarTools-${VERSION}-macOS-universal.zip"
OUT="$ROOT/dist"

BT_ARCHS="$ARCHS" "$ROOT/build.sh"

mkdir -p "$OUT"
rm -f "$OUT/$NAME" "$OUT/$NAME.sha256"

echo "==> 压缩（ditto，保留签名与资源分叉）"
ditto -c -k --sequesterRsrc --keepParent "$ROOT/build/BarTools.app" "$OUT/$NAME"

echo "==> 校验和"
(cd "$OUT" && shasum -a 256 "$NAME" | tee "$NAME.sha256")

echo "==> 完成：$OUT/$NAME"
