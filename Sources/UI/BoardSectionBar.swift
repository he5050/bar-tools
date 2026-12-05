import AppKit

/// 顶部固定分段栏：分区名称、数量、批量动作的唯一出口。
/// 只做摘要展示，跟随滚动高亮当前区，不承担跳转（避免内容一屏放得下时点了没反应的假入口）。
final class BoardSectionBar: NSView {
    var onCollapseAll: (() -> Void)?
    var onExpandAll: (() -> Void)?
    /// 收起 / 展开整块面板：最靠右的一枚 chevron，始终可见
    var onToggleCollapsed: (() -> Void)?

    private let hiddenLabel = NSTextField(labelWithString: "")
    private let visibleLabel = NSTextField(labelWithString: "")
    private let collapseButton = HoverLinkButton()
    private let expandButton = HoverLinkButton()
    private let toggleButton = HoverLinkButton()
    private var hiddenCount = 0
    private var visibleCount = 0
    private var activeHidden = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    private func build() {
        for label in [hiddenLabel, visibleLabel] {
            label.font = Theme.font(.head, .medium)
            label.textColor = Theme.secondary
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        hiddenLabel.setAccessibilityLabel("已隐藏的菜单栏图标")
        visibleLabel.setAccessibilityLabel("仍显示的菜单栏图标")

        configure(collapseButton, action: #selector(collapseAll))
        configure(expandButton, action: #selector(expandAll))
        collapseButton.title = "全部隐藏"
        expandButton.title = "全部显示"
        collapseButton.contentTintColor = Theme.secondary
        expandButton.contentTintColor = Theme.secondary
        collapseButton.setAccessibilityHelp("把菜单栏上所有第三方图标全部隐藏")
        expandButton.setAccessibilityHelp("把面板里所有图标放回菜单栏")

        let leading = NSStackView(views: [hiddenLabel, visibleLabel])
        leading.orientation = .horizontal
        leading.alignment = .centerY
        leading.spacing = 16

        configureToggle()
        let trailing = NSStackView(views: [collapseButton, expandButton, toggleButton])
        trailing.orientation = .horizontal
        trailing.alignment = .centerY
        trailing.spacing = 12

        for stack in [leading, trailing] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }

        NSLayoutConstraint.activate([
            leading.leadingAnchor.constraint(equalTo: leadingAnchor),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -8)
        ])
    }

    private func configure(_ button: HoverLinkButton, action: Selector) {
        button.isBordered = false
        button.font = Theme.font(.caption)
        button.target = self
        button.action = action
        button.applyBase()
    }

    /// 只更新数字与高亮，不重建视图。
    /// 过滤态显示「命中/总数」，并禁用批量动作：按钮动作是全量集合，不能让它看起来只处理筛选结果。
    func update(hiddenCount: Int, visibleCount: Int,
                totalHidden: Int, totalVisible: Int, filtering: Bool) {
        self.hiddenCount = hiddenCount
        self.visibleCount = visibleCount
        if filtering {
            hiddenLabel.stringValue = "隐藏 \(hiddenCount)/\(totalHidden)"
            visibleLabel.stringValue = "显示 \(visibleCount)/\(totalVisible)"
        } else {
            // 摘要栏用状态词而不是位置词：隐藏 = 被收进面板，显示 = 还在菜单栏
            hiddenLabel.stringValue = "隐藏 \(hiddenCount)"
            visibleLabel.stringValue = "显示 \(visibleCount)"
        }
        // 空段时对应动作没有意义；过滤时批量动作会作用于全量集合，必须禁用
        collapseButton.isEnabled = !filtering && visibleCount > 0
        expandButton.isEnabled = !filtering && hiddenCount > 0
        collapseButton.setAccessibilityHelp(filtering
            ? "搜索时不能批量隐藏，请先清空搜索"
            : "把菜单栏上所有第三方图标全部隐藏")
        expandButton.setAccessibilityHelp(filtering
            ? "搜索时不能批量显示，请先清空搜索"
            : "把面板里所有图标放回菜单栏")
        collapseButton.applyBase()
        expandButton.applyBase()
        applyStyle()
    }

    private var neutral = true

    func setActive(hidden: Bool) {
        guard neutral || hidden != activeHidden else { return }
        neutral = false
        activeHidden = hidden
        applyStyle()
    }

    /// 不滚动时两区等权，只报数量
    func setNeutral() {
        guard !neutral else { return }
        neutral = true
        applyStyle()
    }

    /// 当前区：主色 + 半粗；另一区：次级色
    private func applyStyle() {
        // 不滚动时两区等权：同色同字重，只报数量
        guard !neutral else {
            for label in [hiddenLabel, visibleLabel] {
                label.font = Theme.font(.head, .medium)
                label.textColor = Theme.secondary
            }
            return
        }
        hiddenLabel.font = Theme.font(.head, activeHidden ? .semibold : .medium)
        hiddenLabel.textColor = activeHidden ? Theme.primary : Theme.secondary
        visibleLabel.font = Theme.font(.head, activeHidden ? .medium : .semibold)
        visibleLabel.textColor = activeHidden ? Theme.secondary : Theme.primary
    }

    private func configureToggle() {
        toggleButton.isBordered = false
        toggleButton.imagePosition = .imageOnly
        toggleButton.target = self
        toggleButton.action = #selector(toggleCollapsed)
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        toggleButton.widthAnchor.constraint(equalToConstant: 20).isActive = true
        toggleButton.heightAnchor.constraint(equalToConstant: 18).isActive = true
        toggleButton.setAccessibilityLabel("收起面板")
        applyToggleSymbol(collapsed: false)
    }

    private func applyToggleSymbol(collapsed: Bool) {
        let symbol = collapsed ? "chevron.down" : "chevron.up"
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        toggleButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        toggleButton.contentTintColor = Theme.secondary
        toggleButton.setAccessibilityLabel(collapsed ? "展开面板" : "收起面板")
    }

    /// 收起后只留计数与一枚 chevron：批量动作在只有一行的面板里没有落点
    func setCollapsed(_ collapsed: Bool) {
        collapseButton.isHidden = collapsed
        expandButton.isHidden = collapsed
        applyToggleSymbol(collapsed: collapsed)
    }

    /// 新手引导条在场时收起会把引导挤爆：那种情况下干脆不给入口
    func setToggleHidden(_ hidden: Bool) {
        toggleButton.isHidden = hidden
    }

    @objc private func toggleCollapsed() { onToggleCollapsed?() }
    @objc private func collapseAll() { onCollapseAll?() }
    @objc private func expandAll() { onExpandAll?() }
}

/// 文字型动作按钮：默认次级色，悬停升主色，禁用降灰
final class HoverLinkButton: NSButton {
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        contentTintColor = Theme.primary
    }

    override func mouseExited(with event: NSEvent) {
        applyBase()
    }

    func applyBase() {
        contentTintColor = isEnabled ? Theme.secondary : Theme.tertiary.withAlphaComponent(0.45)
    }
}
