#!/bin/bash
# BarTools 安装 / 卸载脚本
#   ./install.sh                     安装到 /Applications 并启动
#   ./install.sh --login-item        安装 + 注册开机自启（LaunchAgent）
#   ./install.sh --uninstall         退出并删除（保留 ~/Library/Application Support/BarTools 数据）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_SRC="$ROOT/build/BarTools.app"
APP_DST="/Applications/BarTools.app"
BUNDLE_ID="com.tools.bartools"
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
SUPPORT="$HOME/Library/Application Support/BarTools"

usage() { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; }

uninstall() {
  echo "==> 退出 BarTools"
  pkill -9 -f "MacOS/BarTools" 2>/dev/null || true
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
  rm -f "$AGENT"
  if [ -d "$APP_DST" ]; then
    echo "==> 删除 $APP_DST"
    rm -rf "$APP_DST"
  fi
  echo "==> 已卸载。数据仍在 $SUPPORT（要彻底清理可自行删除）"
}

install_login_item() {
  mkdir -p "$(dirname "$AGENT")"
  cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$BUNDLE_ID</string>
  <key>ProgramArguments</key>
  <array><string>$APP_DST/Contents/MacOS/BarTools</string><string>--agent</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$AGENT"
  echo "==> 已注册开机自启：$AGENT"
}

MODE="install"
for arg in "$@"; do
  case "$arg" in
    --login-item) MODE="login" ;;
    --uninstall)  MODE="uninstall" ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "未知参数：$arg"; usage; exit 1 ;;
  esac
done

if [ "$MODE" = "uninstall" ]; then
  uninstall
  exit 0
fi

[ -d "$APP_SRC" ] || { echo "找不到 $APP_SRC，先执行 ./build.sh"; exit 1; }

echo "==> 停止正在运行的实例"
pkill -9 -f "MacOS/BarTools" 2>/dev/null || true
sleep 0.5

echo "==> 拷贝到 /Applications"
rm -rf "$APP_DST"
ditto "$APP_SRC" "$APP_DST"          # ditto 保留签名与扩展属性
xattr -dr com.apple.quarantine "$APP_DST" 2>/dev/null || true

echo "==> 自检"
codesign --verify --verbose=1 "$APP_DST" 2>&1 | sed 's/^/    /'

echo "==> 启动"
open "$APP_DST"

if [ "$MODE" = "login" ]; then
  install_login_item
fi

cat <<EOF

安装完成：${APP_DST}
热键：⌃⌥B 打开面板 · ⌃⌥H 收起/展开菜单栏

首次运行需要授权辅助功能（否则整理列表只能只读）：
  系统设置 → 隐私与安全性 → 辅助功能 → 勾选 BarTools
（如果列表里没有，点面板里的「授予权限」按钮，或手动 + 添加 ${APP_DST}）
EOF
