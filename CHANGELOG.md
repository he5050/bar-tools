# Changelog

本文件记录 BarTools 面向使用者的变更。格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 `主版本.次版本.修订号`，仓库内的 tag 与 Release 一一对应。

## [0.2.0] - 2026-11-28

本次不含应用功能变更，只修构建与发布链路——0.1.0 发出去之后发现 CI 根本跑不起来，这个版本把路打通。

### 修复

- **CI 任务 1 秒即 cancelled、从未分配 runner**：`runs-on: macos-14` 的镜像在 GitHub 托管环境下已不再分配机器。改为 `macos-15`，并写死具体版本而不是 `macos-latest`（后者会随镜像升级悄悄换环境）。判断依据：失败 run 的 job `runner_name` 为空、`steps` 数为 0。
- **首个 Release 只有一个 `Full Changelog` 链接**：补齐可读的版本说明（亮点、安装步骤、校验命令、已知限制）。

### 文档

- README 的 CI 章节：镜像标签从 `macos-14` 更新为 `macos-15`，补发版三步（改版本号 → 打 tag → push tag），并记录镜像标签的坑。
- 新增本 CHANGELOG。

## [0.1.0] - 2026-11-27

首个公开版本：纯 Swift + AppKit 的原生菜单栏整理工具，`swiftc` 直编，无 Xcode 工程。

### 新增

- **两段式分区板**：上半段是已收进面板的图标，下半段是仍留在菜单栏的，计数实时同步。
- **单击打开、拖动换组**：单击格子直接回到对应 App；搬分组只能靠拖动，避免误触把图标搬走。
- **未读角标**：菜单栏项标题带未读数（`99+` / `13条`）时，画成图标右上角红色胶囊，与系统 Dock 同一套语言。
- **收起态**：计数栏右端 chevron 折叠搜索框与页脚，面板从 510pt 压到 120pt。
- **搜索框可选**：默认关闭，设置里打开后按名称 / 拼音首字母过滤。
- **系统图标也能收**：电池、时间、音量、Wi-Fi、控制中心走索引白名单；输入法与聚焦走各自偏好域开关。
- **键盘可用**：方向键在格子间移动，Enter / Space 打开，Tab 在搜索框、格子、按钮之间循环。
- **轻量常驻**：状态栏 App + 一个面板窗口，稳态 footprint 约 36MB，菜单栏扫描 20ms 量级，面板关着时不扫。

### 已知限制

- 系统图标按 App / 索引白名单整体隐藏，重新显示需要一次扫描。
- Release 包为 ad-hoc 签名、未公证，首次打开需右键「打开」或 `xattr -dr com.apple.quarantine`。

[0.2.0]: https://github.com/he5050/bar-tools/releases/tag/v0.2.0
[0.1.0]: https://github.com/he5050/bar-tools/releases/tag/v0.1.0
