# BarTools

一个原生 macOS 菜单栏整理工具：把菜单栏上那些不需要常驻的图标收进一个面板里，用的时候打开面板、点一下就回到原来的 App。纯 Swift + AppKit，`swiftc` 直编，不依赖 Xcode 工程。

<p align="left">
  <img alt="platform" src="https://img.shields.io/badge/macOS-13%2B-lightgrey">
  <img alt="arch" src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-blue">
  <img alt="swift" src="https://img.shields.io/badge/Swift-5-orange">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-green">
</p>

## 特性

- **两段式分区板**：上半段「隐藏」= 已被收进面板的图标，下半段「显示」= 还留在菜单栏里的，计数实时同步。
- **单击打开，拖动换组**：单击格子打开对应 App；搬分组只能靠拖动，避免误触把图标搬走。
- **右键即时操作**：打开应用 / 忽略此 App / 在访达中显示 / 复制标识，不用回主界面找。
- **键盘可用**：方向键在格子间移动、Enter / Space 打开；Tab 在搜索框、格子、按钮之间循环。
- **未读角标**：菜单栏项标题里带未读数（`99+` / `13条`）时，画成图标右上角的红色胶囊，与系统 Dock 角标同一套语言。
- **收起态**：计数栏右端一枚 chevron，折叠搜索框与页脚，面板从 510pt 压到 120pt，只留一行图标。
- **搜索框可选**：默认关闭（面板优先紧凑），设置里打开后按名称 / 拼音首字母过滤。
- **系统图标也能收**：电池、时间、音量、Wi-Fi、控制中心走索引白名单；输入法与聚焦走各自偏好域开关。
- **轻量常驻**：状态栏 App + 一个面板窗口，稳态 footprint 约 30MB；整轮菜单栏枚举 p50 约 0.3s，面板关着时不轮询，只在 App 启停时定向补扫。

## 安装

### 下载 Release

1. 从 [Releases](../../releases) 下载 `BarTools-x.y.z-macOS-universal.zip`。
2. 解压后把 `BarTools.app` 拖进 `/Applications`。
3. 首次打开若被 Gatekeeper 拦下：右键 →「打开」，或执行
   ```bash
   xattr -dr com.apple.quarantine /Applications/BarTools.app
   ```
4. **必须**授予辅助功能权限：系统设置 → 隐私与安全性 → 辅助功能 → 勾选 BarTools。没有这个权限枚举不到菜单栏图标的所有者。

> Release 包是 ad-hoc 签名（无开发者证书、未公证）。若希望重编译后授权不失效，本地跑一次 `./Resources/make-signing-identity.sh` 生成自签证书，`build.sh` 会自动优先用它签名（Designated Requirement 绑证书，TCC 认得住）。

### 从源码构建

要求：macOS 13+、Xcode Command Line Tools（`xcode-select --install`）。

```bash
git clone <本仓库地址>
cd bar-tools
./build.sh                   # 产物：build/BarTools.app
./install.sh                 # 拷到 /Applications、签名、启动
./install.sh --login-item    # 顺便注册开机自启（LaunchAgent）
./install.sh --uninstall     # 卸载（保留 ~/Library/Application Support/BarTools 数据）
```

通用二进制与发版包：

```bash
./package.sh                  # 默认 arm64 + x86_64 → dist/BarTools-<版本>-macOS-universal.zip
BT_ARCHS=arm64 ./package.sh   # 只打本机架构
```

## 使用

| 动作 | 结果 |
| --- | --- |
| 单击格子 | 打开该 App，面板收起 |
| 拖动格子 | 跨段 = 搬分组（隐藏 ↔ 显示）；同段 = 排序 |
| 右键格子 | 忽略该 App / 在访达中显示 / 复制标识 |
| `⌃⌥B` | 打开面板（快捷键可在设置里改） |
| `⌃⌥H` | 收起 / 展开菜单栏图标 |
| `Esc` | 关面板 |
| 计数栏 chevron | 收起 / 展开面板（收起态只留一行图标） |
| 页脚齿轮 | 打开设置 |

设置项：开机自启、面板失焦自动关、记住位置、启用搜索框、悬停自动展开（含延迟）、两组快捷键、配置导入导出。

## 隐藏是怎么做的

macOS 27 起没有公开 API 能搬动第三方菜单栏图标，能做的只有「让它不可见」：

- **第三方 App**：写 `com.apple.controlcenter` 的 `NSStatusItem Visible <bundleID>` 白名单项（`MenuBarHider`），一个 App 的所有状态项一起收。
- **系统固定项**：`allowedSystemItems` 索引白名单（电池 0 / 时间 2 / 音量 5 / Wi-Fi 6 / 控制中心 8）；索引 9–30 实测无效。
- **系统 agent 自有偏好**：输入法 `com.apple.TextInputMenu.visible`、聚焦 `com.apple.Spotlight.MenuItemHidden`，写完要重启对应 agent 才生效（`MenuBarExtras` 按 bundle id 走 `NSRunningApplication.terminate()`——`killall` 用小写进程名会静默失败，macOS 的 killall 区分大小写）。

三类入口统一收敛在 `MenuBarControl` 注册表（`.bundleID` / `.systemIndex` / `.preference` 三态 + 唯一的 `apply(hiddenApps:hiddenSystemItems:)`），避免各写各的。

启动时以系统为真相源：用户在系统设置里手动改过，本地状态跟着系统走，不会把旧状态硬写回去。

## 已知限制（实测结论，不是没做完）

- **Siri 菜单栏项**：藏得住但复原不收敛（写回 `Siri StatusMenuVisible=1` 后不回位，还必须删位置键并重启 `SystemUIServer`，整排图标会位移）。属「假承诺」，因此不做成面板项。
- **输入法「五」图标**：由输入法自己的管线绘制，白名单前后图标簇恒为 32，无法按索引收，只能改输入法菜单可见性。
- **微信这类角标**：未读数直接画进状态图标内部（AX 标题为空），拿不到数值，只能不显示角标；QQ 这类把数字写在标题里的正常。
- **聚焦项可能被系统复位**：`MenuItemHidden` 偶尔被系统改回 0，面板以系统为准，会把它从隐藏段放回显示段。
- **长名称截断**：380 宽 5 列下 `Docker Desktop` 会显示成 `Docker Deskt…`，靠悬停 tooltip 看全名。

## 目录结构

```
Sources/
  AppDelegate.swift          启动、热键、激活与面板唤起
  main.swift                 入口
  Core/                      Store（偏好与数据）、AppCatalog（应用枚举与图标缓存）、HotKey、BTLog
  MenuBar/                   StatusBarController、StatusItemScanner、StatusItemProbe、
                             MenuBarHider、MenuBarExtras、MenuBarControl、SystemMenuBarCatalog
  UI/                        PanelController、PanelView、MenuBarBoard、BoardCanvas、
                             BoardSectionBar、GridView、RowView、SettingsWindowController、
                             SlotAnimator、Theme
Resources/                   Info.plist、AppIcon、自签证书脚本
docs/                        设计 / 审计文档（截图不进仓库，属本机环境）
build.sh / package.sh / install.sh
```

几个设计约定：

- `Theme` 集中字号、间距、动效 token，绘制处不硬编码。
- `BoardCanvas` 全自绘：栅格 60×56、图标 32、gap 12、hover 9% + 1px 描边；选中环只属于键盘导航，且按条目 id 记录（用下标的话，拖动重排会把环画到邻居格子上）。
- `PanelView.applyChrome()` 是「搜索框 / 页脚在不在」的唯一出口：搜索开关与收起态都只改这两条高度约束。

## CI

变更记录见 [CHANGELOG.md](CHANGELOG.md)。

`.github/workflows/build.yml`：

- push / PR：`macos-15` 上编 `arm64 + x86_64` 通用二进制、ad-hoc 签名，打包成 `BarTools-<版本>-macOS-universal.zip` + `.sha256`，作为 artifact 上传。
- 打 tag（`v*`）：同一个包自动发布到 GitHub Release，附校验和与自动生成的 release notes。
- 发版步骤：改 `Resources/Info.plist` 的 `CFBundleShortVersionString` → `git tag -a v<版本> -m "BarTools <版本>" && git push origin v<版本>`。
- **镜像标签要写死具体版本**（现在是 `macos-15`）：用 `macos-latest` 会随 GitHub 升级镜像悄悄变环境；写死过期的（例如 `macos-14`）则根本不分配 runner，run 会在 1 秒内变成 `cancelled`，特征是 job 的 `runner_name` 为空、`steps` 数为 0。

本地复现 CI 结果：`BT_ARCHS="arm64,x86_64" BT_SIGN_ID="-" ./package.sh`。

## 数据与隐私

全部本地，不上传任何东西：

- `~/Library/Application Support/BarTools/hidden.json` 隐藏名单
- `~/Library/Application Support/BarTools/shelf.json` 收纳栏
- `~/Library/Application Support/BarTools/debug.log` 诊断日志（设置里可打开）
- 偏好存 `UserDefaults`（`com.tools.bartools`）；开机自启是 `~/Library/LaunchAgents/com.tools.bartools.plist`

仓库不含菜单栏截图——那些图会暴露本机装了哪些 App，`.gitignore` 里已排除。

## License

MIT
