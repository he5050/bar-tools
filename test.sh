#!/bin/bash
# 单元测试入口：仓库没有 SwiftPM，测试是一组 @main 可执行文件，
# 这里按「测试文件 + 它依赖的源码文件」逐个编译运行，CI 和本地都用它
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}
OUT="$ROOT/build/tests"
mkdir -p "$OUT"

run() {
  local name="$1"
  shift
  echo "==> $name"
  swiftc -target arm64-apple-macos13.0 -swift-version 5 -o "$OUT/$name" \
    "$ROOT/Tests/$name.swift" "$@"
  "$OUT/$name"
}

run BoardOrderMergeTests "$ROOT/Sources/Core/BoardOrderMerge.swift"
run BackupDocumentTests "$ROOT/Sources/Core/BackupDocument.swift"
run IgnoredAppChoiceTests "$ROOT/Sources/Core/IgnoredAppChoice.swift"
run ScanCompletionCoordinatorTests "$ROOT/Sources/Core/ScanCompletionCoordinator.swift"
run NotificationCenterClickBridgeTests "$ROOT/Sources/MenuBar/NotificationCenterClickBridge.swift"
run TrackedApplications27Tests "$ROOT/Sources/MenuBar/TrackedApplications27.swift"
run StatusItemProbeTests "$ROOT/Sources/MenuBar/StatusItemProbe.swift"

# Panel movement is an AppKit boundary behavior; instantiate the real controller
# and assert that its icon canvas is not treated as draggable window background.
APP_SOURCES=$(find "$ROOT/Sources" -name '*.swift' ! -name 'main.swift' | sort)
echo "==> PanelWindowMovementTests"
# shellcheck disable=SC2086
swiftc -target arm64-apple-macos13.0 -swift-version 5 \
  -o "$OUT/PanelWindowMovementTests" \
  "$ROOT/Tests/PanelWindowMovementTests.swift" $APP_SOURCES \
  -framework AppKit -framework Carbon -framework ApplicationServices
"$OUT/PanelWindowMovementTests"

echo "==> 全部通过"
