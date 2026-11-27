#!/bin/bash
# 从一张 1024(或更大) 的方形 PNG 生成 Resources/AppIcon.icns
# 用法: ./Resources/make-icon.sh docs/icon/icon-a.png
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-$ROOT/docs/icon/icon-c.png}"
OUT="$ROOT/Resources/AppIcon.icns"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"

for spec in "16:icon_16x16" "32:icon_16x16@2x" "32:icon_32x32" "64:icon_32x32@2x" \
            "128:icon_128x128" "256:icon_128x128@2x" "256:icon_256x256" \
            "512:icon_256x256@2x" "512:icon_512x512" "1024:icon_512x512@2x"; do
  size="${spec%%:*}"
  name="${spec##*:}"
  sips -Z "$size" "$SRC" --out "$SET/$name.png" >/dev/null
done

iconutil -c icns "$SET" -o "$OUT"
cp "$SRC" "$ROOT/Resources/AppIcon.png"
echo "==> 已生成 ${OUT}（源图 ${SRC}）"
echo "    重新跑 ./build.sh 即生效；Finder 里图标有缓存，必要时退出 Finder 重开。"
