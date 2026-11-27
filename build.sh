#!/bin/bash
# BarTools 构建脚本：swiftc 直编 + 手工打包 .app（不需要 Xcode 工程）
#
#   ./build.sh                       本机架构（arm64）单架构构建
#   BT_ARCHS="arm64,x86_64" ./build.sh  通用二进制（CI 与发版用）
#   BT_SIGN_ID="证书名" ./build.sh      指定签名身份；默认优先用 BarTools Self-Signed
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"

# 只用 Command Line Tools 的工具链，避开 Xcode 许可未同意时的报错
if [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

APP="$ROOT/build/BarTools.app"
BIN="$APP/Contents/MacOS/BarTools"
SDK="$(xcrun --show-sdk-path)"
ARCHS="${BT_ARCHS:-arm64}"
MIN_MACOS="13.0"

echo "==> 清理"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ROOT/build/slices"

SOURCES=$(find "$ROOT/Sources" -name '*.swift' | sort)
SLICES=()
IFS=',' read -r -a ARCH_LIST <<< "$ARCHS"
for ARCH in "${ARCH_LIST[@]}"; do
  SLICE="$ROOT/build/slices/BarTools-$ARCH"
  echo "==> 编译 ${ARCH}（SDK: ${SDK}）"
  # shellcheck disable=SC2086
  swiftc \
    -target "$ARCH-apple-macos$MIN_MACOS" \
    -swift-version 5 \
    -O \
    -module-name BarTools \
    -sdk "$SDK" \
    $SOURCES \
    -o "$SLICE" \
    -framework AppKit \
    -framework Carbon \
    -framework ApplicationServices
  SLICES+=("$SLICE")
done

if [ "${#SLICES[@]}" -eq 1 ]; then
  cp "${SLICES[0]}" "$BIN"
else
  echo "==> 合并通用二进制：${ARCHS}"
  lipo -create "${SLICES[@]}" -output "$BIN"
fi
lipo -info "$BIN"

echo "==> 组装 Bundle"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

SIGN_ID="${BT_SIGN_ID:-BarTools Self-Signed}"
if [ "$SIGN_ID" != "-" ] && security find-certificate -c "$SIGN_ID" -p "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
  echo "==> 签名（${SIGN_ID}，DR 绑证书，重编译不掉 TCC 授权）"
  codesign --force --deep --sign "$SIGN_ID" "$APP"
else
  echo "==> 签名（ad-hoc；先跑 ./Resources/make-signing-identity.sh 可让授权持久）"
  codesign --force --deep --sign - "$APP"
fi
codesign --verify --verbose "$APP"

echo "==> 完成：$APP"
