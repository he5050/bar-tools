# 视觉打磨清单（第一批已落地）

## 已完成（2026-11-27）

| 项 | 改前 | 改后 |
|---|---|---|
| 栅格 | 56×52、间距 10、图标 30、5 列 | 60×56、间距 12、图标 32（实际格宽随宽度自适应，380 宽时约 62） |
| 名称字号 | 10pt 硬编码 | 新增 `Theme.gridLabelSize = 10` token，名称区高 14、y 偏移 36→40 |
| 分区分隔线 | 借用 `hoverFill`（7%） | 新增 `Theme.separator`（10%），语义独立 |
| 格子圆角 | 绘制处写死 9、token 是 8 | token 改为 9，绘制全部走 `Theme.cellRadius` |
| 系统图标 | 30 box、`.medium` 笔画 | 32 box、`.semibold` 笔画 |

**试过并否掉的**：给线稿系统图标加 34pt 的 7% 圆底——截图里读起来像灰块，而且电池、时间没有同款底板，反而不一致；名称字号提到 11pt 让 `Docker Desktop` 从 `Docker Desk…` 变成 `Docker Des…`，截断更狠，回退 10pt。

## 第二批（已完成）

1. 按钮层级：新增 `HoverLinkButton`，默认 secondary、悬停升 primary、禁用降到 45% 灰并 `isEnabled = false`（`全部隐藏` 在无显示项时禁用，`全部显示` 在无隐藏项时禁用）。
2. hover：`hoverFill` 7% → 9%，hover 强度 >0.2 时叠 1px `hoverStroke`(8%) 描边；选中环不再随按压变化（去掉 `0.14 + 0.14×press` 那段叠加）。
3. 拖动落位区：从 `hoverFill 60%` 改为强调色 8% 底 + 1px 虚线（4-4）描边。
4. 动效：`easeOutBack` 的 c 从 1.70158 → 2.2（果冻过冲更明显）；跨区弧高改为 `min(24, max(|Δy|,|Δx|) × 0.2)`；退场加 `−4px` 上移，时长仍 `Motion.fast`。
5. 空态：`drawHint` 改为按所在段垂直居中。

**顺带修掉两个真缺陷**（不是视觉问题，是功能）：

- `MenuBarBoard.filterQuery` 赋值后不触发重绘：`buildTidy` 里「先 init 再赋过滤词」这条路径不会刷新，输入关键词后画面不动。改为 `didSet { setNeedsReload() }`。
- 非激活面板（`nonactivatingPanel`）里字段编辑器的 `controlTextDidChange` 回调没有触发。补一条 `NSControl.textDidChangeNotification` 观察者兜底，两条路径收敛到同一个 `handleFieldTextChanged()`。

## 第三批（已完成）

1. **字号全部落 token**：摘要计数 12 → `Theme.TypeRole.head`(13) 半粗/中黑；`全部隐藏 / 全部显示` 由散落的 `font(11)` 收敛为 `.caption`(11)，默认色统一 `secondary`（原先 `build` 里设 tertiary、`applyBase` 又设 secondary，两处打架）；搜索框 13 → `.head`；页脚提示 12 → `.caption`。
2. **计数与按钮的呼吸**：两个计数间距 14 → 16，和右侧动作组（12）拉开层级，读起来是「摘要 | 动作」两簇。
3. **格子内垂直配平**：名称基线 40 → 39。原布局是「图标上留 4、下留 2」；改后 4 / 3 / 3，整格重心不再偏上。
4. **名称 hover 提亮**：hover 时名称由 secondary 向 label 混到 55%，单击打开的可点性靠文字也能读出来，不再只靠底板变色。
5. **空态水平居中**：`drawHint` 从贴左内边距改为在本段水平 + 垂直双向居中；配合第二批的垂直居中，空段是一个整体而非一段左对齐的残句。
6. **分隔线降级 + 圆角收口**：`Theme.separator` 10% → 8%（分隔线不再比 hover 底板更抢眼）；拖动幽灵的圆角从写死 10 改为 `Theme.cellRadius`；放大镜 18 → 16，与 13pt 搜索文字比例更协调。

**未做（明确记录）**：名称截断（`Docker Deskt…`、`WeatherMen…`）不靠缩字号解决——缩到 9pt 会看不清，靠加宽栅格又会让 380 宽掉到 4 列。当前取舍是 5 列 + 悬停看全名（tooltip 已有）。

## 第四批（已完成）：未读角标归位

菜单栏项标题里的数字不再拼进名字（原来是 `QQ·99+`、`微信·13`），改为图标右上角的红色胶囊，和 Dock / 菜单栏角标同一套语言。

1. **数据**：`Item` 新增 `badge`，`MenuBarBoard.badge(from:)` 只在标题是「纯数字 + 量词」时识别——`13`、`99+`、`1,024`、`13条`、`3 条新消息` 都收；一旦出现 App 名或状态词（`Clash Verge`、`Docker Desktop 运行中`）就仍按名称后缀处理，不误判。
2. **绘制**：`BoardCanvas.drawBadge`，8pt semibold 白字、`systemRed` 胶囊、高 11、圆角 = 半高、水平内边距 4；胶囊中心对准图标右上角顶点（略偏外 2pt、偏上 1pt），一半挂在外侧，只轻触图标边角，不遮主体；角标跟随图标的按压缩放走，不脱离。

   > 首版是 9pt / 高 13 / 整枚压在外侧，实机观感是「字号偏大、把图标盖住了」，按此改小并改锚点。
3. **配套**：tooltip 改成 `微信 · 13 条未读`；VoiceOver 标签变成 `微信，13 条未读`；角标数字进 `tipSignature`，未读数变了 tooltip / AX 也会刷新。
4. **名称收尾**：有角标时名称只留 App 名，栅格下方不再出现 `·数字` 尾巴。

**已知边界**：像微信这种把未读数直接画进状态图标里的（AX 标题为空、状态项图宽 40×24），拿不到数值，只能不显示角标——要拿只能截菜单栏做 OCR，代价不值。QQ 这类把数字写在标题里的（`title = 99+`）正常。

## 第五批（已完成）：收起态（只折叠上下两条）

形态按用户选择：保持 380 宽，折叠搜索框与页脚，只留计数栏 + 一行图标，面板从常态高度降到 120pt。

1. **入口**：`BoardSectionBar` 右端新增一枚 20×18 的 chevron（`chevron.up` 收起 / `chevron.down` 展开），走 `HoverLinkButton` 同一套 secondary→primary 悬停反馈，带 `收起面板` / `展开面板` 的 AX 标签。收起后 `全部隐藏 / 全部显示` 自动隐藏——只有一行的面板里放批量动作没有落点。
2. **折叠方式**：`PanelView` 把 `searchHeight`（52）与 `footerHeight`（40）两条约束降到 0，同时隐藏两条分隔线与页脚；不是 hide 整块，收起展开时不会被 Autolayout 撑出空档。
3. **裁切**：`MenuBarBoard.setCollapsed` 把画布高度从内容高度裁到 `Theme.collapsedRowHeight = 84`（16 上内距 + 56 行 + 12 行距），并关掉滚动条与橡皮筋，视觉上正好一整行，不露半行图标。
4. **高度**：`Theme.collapsedPanelHeight = 120`（6 顶距 + 26 计数栏 + 4 间距 + 84 一行），`notifyHeight` 在收起态直接返回它，不再走内容高度估算；窗口由 `PanelController.resize` 保持顶部不动、带系统动画收拢。
5. **交互收口**：展开后自动把焦点送回搜索框（展开 = 要干活）；新手引导条在场时 `showsCollapseToggle = false`，不给收起入口，避免引导被 120 高的面板挤爆。

**已知边界**：收起态只有一行，隐藏项多于 5 个时是「预览」而非「全量」，要全量就点 chevron 展开；收起态不做拖动换组（拖动需要看见目标段，一行的面板里没有目标段）。

## 第六批（已完成）：搜索框开关，默认关闭

现状是搜索框常驻（52pt 高、一直可输入），没有开关。按要求改成开关控制、默认不启用。

1. `Store.searchEnabled`（`@Published`，落 `UserDefaults: searchEnabled`，默认 `false`）；设置窗口「通用」组新增一行「启用搜索框」，与其它 toggle 同一套样式；备份导出 / 导入也带上了这个键。
2. `PanelView` 把「搜索区 / 页脚在不在」收敛到一个出口 `applyChrome()`：搜索开关与收起态都只改这两条高度约束（`searchHeight` / `footerHeight`），不再各写一套折叠逻辑互相覆盖。
3. `notifyHeight` 改成按约束的实际值算（`searchH + footerH + 分隔线条数 + 内容高度`），关掉搜索时面板直接矮 52pt，不再留着空档。
4. 关闭时顺手清空过滤词（`searchField.stringValue` / `tidyQuery` / `board.filterQuery`）：否则板上挂着上一次筛选，用户看不到搜索入口却看不到全部图标。
5. 开启时把焦点送到搜索框；收起态不聚焦。

**实机验证**：AX 直接点设置里的勾选，面板高度 914px ↔ 1020px 来回切换（457pt ↔ 510pt），偏好即时落盘；关闭态无搜索栏、无上分隔线，内容顶到 6pt 只有计数栏。**代价**：关闭态没有过滤入口，隐藏项多于 5 个时找某个 App 只能靠滚动。

## 第七批（已完成）：页脚右下角的设置入口

1. 页脚右侧新增一枚 20×20 的 `gearshape`（13pt regular），走 `HoverLinkButton` 的 secondary→primary 悬停；AX 标签「打开设置」，tooltip「设置」。页脚原来的 `打开面板/整理菜单栏` 两个按钮在单页面板里本来就是隐藏的，所以这一格一直空着。
2. 点击行为：先发 `.barToolsRequestClose` 收面板，再发 `.barToolsOpenSettings`；`AppDelegate` 观察后者调 `settings.show()`，菜单栏菜单里的「设置…」也走同一处，两个入口一条路径。
3. Tab 焦点环改成 搜索框 → 格子 → 齿轮 → 搜索框（原来指向隐藏的次要按钮，键盘用户会跳进一个看不见的控件）。

**顺带修掉一个真 bug（这次是按钮暴露出来的）**：`AppDelegate.revealPanel()` 挂在 `applicationDidBecomeActive` 上，任何一次激活都会把面板拉起来。打开设置会让 App 激活一次，于是「刚收起来的面板」又被弹回来——`openSettingsTapped` 里先关后开完全无效，日志是 `panel.hide` 紧跟 `panel.show`。修法：`revealPanel` 先判断「自己有没有别的可见窗口」，有就跳过，激活不再等于「打开面板」。

**已知边界**：齿轮在页脚里，收起态（页脚折叠）看不到它；收起态要进设置，用菜单栏菜单或先展开。

## 第八批（已完成）：拖动时选中环跑到别的格子上

现象：拖动任意图标时，隔壁（截图里是「微信」）会出现一圈强调色描边。

根因两条，叠在一起才看得见：

1. `BoardCanvas` 的键盘选中存的是 **slots 线性下标**（`selectedIndex: Int`），而拖动过程中 `moveItem` 会实时重排 `hiddenItems/visibleItems`，下一帧 `slots` 重算后同一个下标指向的是**别的条目**——环就画到了邻居身上。
2. `mouseDown` 里顺手把按下的格子设成「选中」，于是鼠标一按就点亮选中环，拖动全程都挂着。

修法：

- 选中态从下标改成条目 id（`selectedID: String?`），重排只会让 id 换位置，环永远跟着原来那枚图标；键盘上下左右、Enter / Space 仍按 id 解析回下标。
- `mouseDown` 不再建立选中：选中环只属于键盘导航，鼠标按下只走 `pressed` 的按压反馈，松手清空。

## 第九批（已完成）：去掉真实姓名 + 设置页不展示标识

1. 标识 `com.hejianfei.bartools` → `com.tools.bartools`：`Resources/Info.plist`、`install.sh` 的 `BUNDLE_ID`、`Store` 里三处兜底字符串、`AppDelegate` 的本地通知名、README 两处示例，全部替换；`grep hejianfei` 在代码与脚本里已归零。
2. 设置页「关于」组删掉「标识」一行，只留版本、日志入口。
3. 迁移与收尾：旧域偏好（boardOrder / 面板位置 / 快捷键 / 悬停延迟 / closeOnResign…）导出后导入到新域，随后删掉旧域；旧 `~/Library/LaunchAgents/com.hejianfei.bartools.plist` 已 bootout 并删除，新 id 的开机自启重新勾上（`com.tools.bartools.plist` 已生成）。

**副作用（必须知道）**：辅助功能授权是按 bundle id 记在 TCC 里的，换 id 等于一张新票——面板现在处于「需要辅助功能权限」态，要在系统设置 → 隐私与安全性 → 辅助功能里把新的 BarTools 勾一次，或者点面板里的「去授权」。系统列表里可能还留着旧 id 的 BarTools 条目，旧的那条可以删掉。
