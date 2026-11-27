# 菜单栏图标控制：分类、代码审计、性能

> 实测环境 macOS 27.2.1 / 1680×1050 / 面板 380×440。数据来自 `~/Library/Application Support/BarTools/debug.log` 与 `sample`、`ps`。

## 一、图标分类与处理方案（统一处理的基础）

| # | 类别 | 识别特征 | 现有例子 | 控制手段 | 生效方式 | 可逆性 | 面板键 |
|---|------|----------|----------|----------|----------|--------|--------|
| A | 第三方 App，AX 可枚举 | `AXExtrasMenuBar` 有子元素 | 微信 / QQ / Clash Verge / Docker / 豆包… | `MenuBarHider` 白名单 `allowedBundleIdentifiers` | 断言即时生效，无需重启 App | 即时可逆 | `app:bundleID` |
| B | 第三方 App，AX 枚举不到 | 偏好域里有 `NSStatusItem Preferred Position *` | 个别 electron / helper 类 | 同 A（白名单按 App 整体） | 同上 | 同上 | `app:bundleID` |
| C | 系统固定项（控制中心托管） | 落在 `allowedSystemItems` 索引 | 电池 0 / 时间 2 / 音量 5 / Wi-Fi 6 / 控制中心 8 | 白名单 `allowedSystemItems` | 断言即时生效 | 即时可逆 | `sys:index` |
| D | 系统 agent 自有状态项 | 有独立偏好键，白名单剔除无效 | 输入法（`com.apple.TextInputMenu.visible`）、聚焦（`com.apple.Spotlight.MenuItemHidden`） | 写偏好 + 重启对应 agent | 约 0.5–4s（agent 重启） | 可逆（实测双向往返成功） | `sys:100/101` 保留索引 |
| E | 系统 agent 自有状态项，但复原不稳 | 只有单一开关、回位依赖陈旧位置键 | Siri 彩色球（`com.apple.Siri StatusMenuVisible`） | 同上 | 收起有效，复原不稳定 | ✗ | 不纳入面板 |
| F | 第三方输入法管线绘制 | 开关在本体输入法 App，不在系统白名单 | 百度输入法「五」 | 无（由输入法自己画） | — | — | 不纳入面板 |

**统一处理（已落地）**：`Sources/MenuBar/MenuBarControl.swift` 提供 `MenuBarControl` 三态枚举与 `MenuBarControls` 注册表：

```
enum MenuBarControl {
    case bundleID(String)          // A / B
    case systemIndex(Int)          // C
    case preference(MenuBarExtra)  // D
}
```

- `control(forEntryID:)` 把面板 id（`app:bid` / `sys:8` / `sys:100`）解析成控制手段，新增图标只在这里登记；
- `isControllable(entryID:)` 统一判可用性：`.preference` 恒可用，`.bundleID`/`.systemIndex` 要求断言可用——这条就是原先串线的缺陷点；
- `apply(hiddenApps:hiddenSystemItems:)` 是**唯一写入入口**：偏好项先对齐，白名单再断言，返回收起态。`Store.applyHider()` 现在只有一行调用。

E / F 不注册，面板上就不出现——不留假入口。

判定顺序（新增图标时按此走，避免重复踩坑）：
1. AX `AXExtrasMenuBar` 能枚举到？→ A。
2. 偏好域有 `NSStatusItem Preferred Position *`？→ B，但仍走 bundle 白名单。
3. 索引在 0–8 且 `allowedSystemItems` 实测有效？→ C。
4. 有独立偏好键、白名单无效？→ D，抓 `hidden` 对应的值再定 `hiddenValue`。
5. 只剩单一键且复原不稳？→ E，不做。
6. 图标由别的进程/管线画？→ F，不做。

## 二、代码逻辑问题

### 已修（P0 轮，2026-11-27）

1. **`setSystemItemHidden` 曾用 `MenuBarHider.isAvailable` 当下所有系统项的门**（逻辑缺陷，已修）
   索引 100/101 走偏好域，跟私有框架有没有断言无关。框架缺失时这两项本可用，却被一起拒绝并弹出错误提示。
   改法：`isPreferenceItem = MenuBarExtras.extra(for:) != nil`，只有白名单索引才要求断言可用。

2. **`MenuBarExtras.apply` 曾在主线程同步起子进程**（已改为后台串行队列）
   `Process.waitUntilExit()` 主线程实测 **4.7ms/次**（`defaults read` 6.3ms），单次开关最多写 2 条 → 约 10ms。低于可感知阈值，属微优化，不是卡顿来源（此前把估算写成 20–60ms，是错的）。
   改法：`writes` + 共用 agent 去重后整体丢到 `bartools.menubarextras` 队列；连点用 `pending` 字典去重，不再读 cfprefsd 缓存。

### P1

3. ~~**启动时无条件把面板状态写回系统偏好**~~（已修）
   原行为：`loadHidden()` 尾部 `applyHider()` 强制对齐，用户在系统设置里手动改过会被静默改回。
   现行为：新增 `reconcilePreferenceItems()`，启动时读实际偏好、反向修正本地状态（只改 JSON 不写偏好）。实测「系统里放回 + JSON 仍记着已隐藏」→ 启动后 JSON 变为 `[]`，偏好保持 `visible=1 / MenuItemHidden=0` 未被改动。面板内点击仍是唯一写入路径。

4. ~~**`mergeWithGrace` 会留幽灵条目**~~（已修）
   原行为：只按「进程还活着」保留，App 关掉菜单栏图标后会一直挂到进程退出。
   现行为：`itemMissTicks` 计数，连续 3 轮（约 7.5s）扫不到即下架并打 `drop ghost` 日志；进程退出仍立刻下架。代价是 AX 连续 3 轮超时才会误删，属于「宁可短暂消失也不留死条目」的取舍。

5. ~~**`StatusItemScanner.knownFailures` 是静态可变状态、无锁**~~（已修）
   加了 `failuresLock`（`NSLock`），读「首次失败项」与写 `formUnion`、`formIntersection` 放进同一临界区，顺序保持「先取名单再记账」。

### P2

6. **`MenuBarHider.makeConfiguration` 的白名单边界不一致**
   `for index in 0...255` 全放行，再 `removeAll { MenuBarExtras.indices.contains }` 把 100/101 抠掉——100/101 本就不在白名单语义里。应只生成 `SystemMenuBarCatalog.items + 未隐藏的已知索引`，删掉这段补丁式剔除。

7. ~~**`reload()` 重复触发**~~（已修，但根因与我最初的判断不同）
   最初判断是三个 publisher 各触发一次 reload。实测加上 `setNeedsReload()` 合并后，同一签名仍打两遍——真正原因是 `$axTrusted` 的 sink 在 `.tidy` 模式下直接 `refreshContent()`，**把整块板重建了一次**，不是重复 reload。
   现改法：`board` 已存在时只 `setNeedsReload()` + `notifyHeight()`，不重建；`setNeedsReload()` 仍然保留，用来吞并同一轮的多路 publisher。实测同签名日志从 2 条降到 1 条。

8. **条目 id 用 `pid-offset`**
   `offset` 来自 AX 子元素枚举顺序，App 内部项顺序变化会让 id 变，进而触发重排/重绘。建议 `pid-offset-title` 或 `pid-title` 兜底。

9. **`MenuBarExtras.isHidden` 用 `CFPreferencesCopyAppValue`**
   读的是 cfprefsd 缓存。外部（系统设置）刚改、我们 2.5s 后读，可能仍拿到旧值，导致面板显示与实际图标不一致。
   改：面板打开时用短 TTL（3s）缓存，或直接 `/usr/bin/defaults read`（代价 ~10ms，只在面板可见时读）。

10. **`systemOwners` 硬编码进程名**
    `MenuBarAgent / SystemUIServer / ControlCenter / Siri / TextInputMenuAgent`。macOS 版本换代可能新增托管进程（如 `com.apple.campo` 这种身兼两角的），建议改成「`bundleID.hasPrefix("com.apple.")` + 白名单内例外」的规则判定。

## 三、性能实测与结论

| 指标 | 实测 | 判断 |
|------|------|------|
| 稳态扫描耗时 | 19–25ms / 轮 | 可接受 |
| 冷启动首轮 | 444ms（一轮） | 可接受，仅一次 |
| 扫描频率 | 面板可见期 2.5s 一轮 | 可接受，但可退让 |
| 进程 CPU | 0.0%（面板开着的静置期） | 好 |
| `defaults write` | 4.7ms（read 6.3ms） | 忽略不计 |
| 常驻内存 | footprint 35.0–35.7MB（峰值 46.9MB） | 正常 |

结论：**没有真正的性能问题**——面板关着时零定时器，开着时 CPU 基本为零。

> 两处此前的估算已更正：① `defaults write` 不是 20–60ms，实测 4.7ms；② 内存不是 92MB，实测 RSS 57MB / footprint 36.5MB。`IconCache` 本来就已缩到 64px，「存 512px 原图」的判断是错的，缩略图优化因此取消。

已落地的两项：

1. ~~**扫描退让**~~（已实现）：`Store.menuBarRevision` 只在结果真变时自增，`PanelController` 用它判断「上一轮没变就隔一轮再扫」。实测面板静置时扫描间隔从 2.5s 变成 5s（日志时间点 :06 → :11 → :16 → :21），数据一变立刻回到密集扫描。
2. ~~**`StatusItemProbe` 缓存**~~（已实现）：结果按 bundle id 缓存，10s TTL；新启动的 App 因为不在缓存里会立刻计算，不会漏检。

内存专项（2026-11-27 实测）：

- `heap`：全部 malloc 15.2MB / 11.27 万个节点（64B 级 1.9 万个、48B 级 2.9 万个），大头是 AppKit 常规小对象，没有一个异常大块。
- 开关面板 30 次循环：36.5 → 37.7MB（≈40KB/次），属 autorelease 抖动量级，**不是泄漏**；修掉图标缓存后同一测试 35.7 → 35.0MB，稳定不涨。
- 目录只有约 120 个 App，拼音检索串合计不到 1MB，延迟加载没有意义。
- 已修：`IconCache.icon(pid:)` 原来以 pid 为键且**从不淘汰**，App 每重启一次就永久多一份 64px 位图。现改为先落到 `bundleURL.path` 复用 `icon(path:)` 缓存，仅对没有 bundle 的辅助进程保留 pid 键，且按插入序限长 24 条。峰值 footprint 49.0 → 46.9MB。

仍未做且不建议现在做：

3. `SystemGlyph` 每次 `reload` 重画 SF Symbol 生成的 NSImage——单次成本在亚毫秒级，收益小于改动风险，留作观察。

## 四、进度

已完成：P0 两条、P1 三条、P2 的 6/7/10 三条、性能的扫描退让与 probe 缓存、`MenuBarControl` 单注册表重构（A/B/C/D 四类各跑了一遍往返：QQ 收起 15→16、控制中心收起 15→16、放回均回到 15/9）。
未做：P2-8（`pid-offset` 的 id 稳定性——多数 App 只有 1 枚图标，offset 恒为 0，属理论风险）、`SystemGlyph` 图片缓存，以及第一节推荐的 `MenuBarControl` 单注册表重构。
