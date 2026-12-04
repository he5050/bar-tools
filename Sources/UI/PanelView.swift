import AppKit
import Combine

final class PanelView: NSView, NSTextFieldDelegate {
    enum Mode { case main, tidy }

    private let store: Store
    private let searchArea = NSView()
    private let searchField = NSTextField()
    private let contentArea = NSView()
    private let hintLabel = NSTextField(labelWithString: "")
    private let primaryButton = NSButton()
    private let secondaryButton = NSButton()
    /// 页脚右下角的设置入口：常驻、不随模式隐藏
    private let settingsButton = HoverLinkButton()

    /// 收起态：搜索框与页脚折起来，只留计数栏 + 一行图标
    private(set) var isCollapsed = false
    private weak var topSeparatorView: NSView?
    private weak var bottomSeparatorView: NSView?
    private weak var footerView: NSView?
    private var searchHeightConstraint: NSLayoutConstraint!
    private var footerHeightConstraint: NSLayoutConstraint!

    /// 面板只有一个页面：分区板
    private var mode: Mode = .tidy
    private var tidyDraft: [MenuBarItemInfo] = []
    private var currentResults: [AppInfo] = []
    /// 分区板跨栏过滤词（tidy 模式下搜索框的内容）
    private var tidyQuery = ""
    private var cancellables = Set<AnyCancellable>()
    private var contentHeightNeeded: CGFloat = 200
    private weak var occupancyButton: NSButton?
    /// 分区板实例（tidy 模式），用于串接键盘焦点环
    private weak var board: MenuBarBoard?

    /// 面板内容高度变化时通知外层调整窗口
    var onHeightChange: ((CGFloat) -> Void)?
    private(set) var desiredHeight: CGFloat = Theme.height

    // MARK: - Init

    init(store: Store) {
        self.store = store
        super.init(frame: NSRect(x: 0, y: 0, width: Theme.width, height: Theme.height))
        buildLayout()
        bindStore()
        refreshContent()
        applyChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    // MARK: - Layout

    private func buildLayout() {
        wantsLayer = true

        searchArea.translatesAutoresizingMaskIntoConstraints = false
        searchArea.clipsToBounds = true
        addSubview(searchArea)

        let magnifier = NSImageView(image: NSImage(
            systemSymbolName: "magnifyingglass",
            accessibilityDescription: nil
        ) ?? NSImage())
        magnifier.contentTintColor = Theme.tertiary
        magnifier.translatesAutoresizingMaskIntoConstraints = false
        searchArea.addSubview(magnifier)

        searchField.isHidden = false
        searchField.isEditable = true
        searchField.isSelectable = true
        searchField.isEnabled = true
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = Theme.font(.head)
        searchField.placeholderString = "搜索应用，支持拼音首字母"
        searchField.setAccessibilityLabel("搜索应用")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(commit)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchArea.addSubview(searchField)

        searchHeightConstraint = searchArea.heightAnchor.constraint(equalToConstant: Theme.searchHeight)

        NSLayoutConstraint.activate([
            searchArea.topAnchor.constraint(equalTo: topAnchor),
            searchArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            searchArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            searchHeightConstraint,

            magnifier.leadingAnchor.constraint(equalTo: searchArea.leadingAnchor, constant: Theme.inset),
            magnifier.centerYAnchor.constraint(equalTo: searchArea.centerYAnchor),
            magnifier.widthAnchor.constraint(equalToConstant: 16),
            magnifier.heightAnchor.constraint(equalToConstant: 16),

            searchField.leadingAnchor.constraint(equalTo: magnifier.trailingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: searchArea.trailingAnchor, constant: -Theme.inset),
            searchField.centerYAnchor.constraint(equalTo: searchArea.centerYAnchor),
            searchField.heightAnchor.constraint(equalToConstant: 24)
        ])

        let topSeparator = makeSeparator()
        addSubview(topSeparator)
        topSeparator.translatesAutoresizingMaskIntoConstraints = false
        topSeparatorView = topSeparator

        contentArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentArea)

        let bottomSeparator = makeSeparator()
        addSubview(bottomSeparator)
        bottomSeparator.translatesAutoresizingMaskIntoConstraints = false
        bottomSeparatorView = bottomSeparator

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footer)
        footerView = footer

        hintLabel.font = Theme.font(.caption)
        hintLabel.textColor = Theme.tertiary
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(hintLabel)

        configure(button: primaryButton)
        configure(button: secondaryButton)
        footer.addSubview(primaryButton)
        footer.addSubview(secondaryButton)
        configureSettingsButton()
        footer.addSubview(settingsButton)

        footerHeightConstraint = footer.heightAnchor.constraint(equalToConstant: Theme.footerHeight)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Theme.width),

            topSeparator.topAnchor.constraint(equalTo: searchArea.bottomAnchor),
            topSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),

            contentArea.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            contentArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentArea.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),

            bottomSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            footerHeightConstraint,

            hintLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: Theme.inset),
            hintLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor, constant: -8),

            settingsButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -Theme.inset),
            settingsButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 20),
            settingsButton.heightAnchor.constraint(equalToConstant: 20),

            primaryButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -Theme.inset),
            primaryButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

            secondaryButton.trailingAnchor.constraint(equalTo: primaryButton.leadingAnchor, constant: -8),
            secondaryButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        primaryButton.target = self
        primaryButton.action = #selector(primaryTapped)
        secondaryButton.target = self
        secondaryButton.action = #selector(secondaryTapped)

        // Tab 键循环：搜索框 → 分区板格子 → 次要按钮 → 主要按钮 → 回到搜索框
        // 分区板在 buildTidy 才创建，那里会把 board 插入搜索框与次要按钮之间
        // 非激活面板（nonactivatingPanel）里，字段编辑器的 delegate 回调可能不触发；
        // 统一用 textDidChange 通知兜底，两条路径都收敛到 handleFieldTextChanged
        NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification,
            object: searchField,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.searchField.stringValue != self.tidyQuery || self.mode == .main else { return }
            self.handleFieldTextChanged()
        }

        searchField.nextKeyView = settingsButton
        primaryButton.nextKeyView = settingsButton
        settingsButton.nextKeyView = searchField
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func configureSettingsButton() {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        settingsButton.isBordered = false
        settingsButton.imagePosition = .imageOnly
        settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        settingsButton.target = self
        settingsButton.action = #selector(openSettingsTapped)
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.setAccessibilityLabel("打开设置")
        settingsButton.setAccessibilityHelp("打开 BarTools 设置窗口")
        settingsButton.toolTip = "设置"
        settingsButton.applyBase()
    }

    @objc private func openSettingsTapped() {
        // 先收面板再开设置：设置窗口在前、面板在后会挡住刚打开的那一页
        NotificationCenter.default.post(name: .barToolsRequestClose, object: nil)
        NotificationCenter.default.post(name: .barToolsOpenSettings, object: nil)
    }

    private func configure(button: NSButton) {
        button.isBordered = false
        button.font = Theme.font(12, .medium)
        button.contentTintColor = Theme.secondary
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    // MARK: - Store

    private func bindStore() {
        store.$shelf.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // 收纳栏只在主模式出现；分区板是自己订阅数据的，这里重建纯属白闪
                guard let self, self.mode == .main else { return }
                self.refreshContent()
            }
            .store(in: &cancellables)

        store.$catalog.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.mode == .main, !self.searchField.stringValue.isEmpty else { return }
                self.refreshContent()
            }
            .store(in: &cancellables)

        store.$menuBarItems.receive(on: DispatchQueue.main)
            .sink { [weak self] items in
                guard let self else { return }
                self.occupancyButton?.title = self.occupancyText()
                self.tidyDraft = items
                // 分区板自己是 menuBarItems 的订阅者，这里重建会白白重建一遍视图
                guard self.mode != .tidy else { return }
                self.refreshContent()
            }
            .store(in: &cancellables)

        store.$axTrusted.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.mode == .tidy else { return }
                // 板上已经有内容就只刷新数据：每次授权状态抖动都重建，会白白多建一块板、多打一遍日志
                if let board = self.board {
                    board.setNeedsReload()
                    self.notifyHeight()
                    return
                }
                self.refreshContent()
            }
            .store(in: &cancellables)

        // 搜索开关：只改上下两条（搜索区 / 页脚）的存在，不重建内容，避免整板闪一下
        store.$searchEnabled.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyChrome() }
            .store(in: &cancellables)

        store.$toast.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateFooter() }
            .store(in: &cancellables)
    }

    // MARK: - Content

    private func refreshContent(animated: Bool = false) {
        contentArea.subviews.forEach { $0.removeFromSuperview() }

        switch mode {
        case .tidy:
            buildTidy()
        case .main:
            let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty {
                buildShelf()
            } else {
                buildResults(query: query)
            }
        }
        if animated { fadeInContent() }
        updateFooter()
        notifyHeight()
    }

    /// 内容整体淡入：模式切换 / 主动重建时给一层轻量过渡，数据刷新不调用以免反复闪烁
    private func fadeInContent() {
        for view in contentArea.subviews {
            view.wantsLayer = true
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 0
            animation.toValue = 1
            animation.duration = Motion.standard
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.layer?.add(animation, forKey: "fadeIn")
        }
    }

    private func notifyHeight() {
        if isCollapsed, mode == .tidy {
            desiredHeight = Theme.collapsedPanelHeight
            onHeightChange?(Theme.collapsedPanelHeight)
            return
        }
        let searchH = searchHeightConstraint.constant
        let footerH = footerHeightConstraint.constant
        let separators = (searchH > 0 ? 1 : 0) + (footerH > 0 ? 1 : 0)
        let height = min(Theme.height, max(320, searchH + footerH + CGFloat(separators) + contentHeightNeeded))
        desiredHeight = height
        onHeightChange?(height)
    }

    private func buildShelf() {
        // 手动收藏的收纳栏为空时，直接铺出「已被收进面板」的那些 App，
        // 打开面板就能看到收起了什么，不再是一页空态。
        let manual = !store.shelf.isEmpty
        let entries = manual ? store.shelf : store.collapsedShelfEntries()

        installHeader(makeHeader(title: manual ? "收起的图标" : "已收起的 App",
                                 count: entries.count,
                                 trailing: manual ? "按住拖动排序" : nil))

        guard !entries.isEmpty else {
            contentHeightNeeded = 220
            installEmptyState(
                icon: "square.grid.2x2",
                title: "还没有收起任何应用",
                detail: "在「整理菜单栏」里勾选要收起的 App",
                actionTitle: "去整理菜单栏",
                action: { [weak self] in self?.showMode(.tidy) }
            )
            installOccupancyBar()
            return
        }

        let cells = entries.map {
            GridView.Cell(entry: $0, icon: IconCache.shared.icon(path: $0.path))
        }
        let grid = GridView()
        grid.showsRemoveButton = manual
        grid.setCells(cells)
        grid.onSelect = { [weak self] entry in
            self?.store.launch(path: entry.path)
            closePanel()
        }
        if manual {
            grid.onRemove = { [weak self] entry in self?.store.removeFromShelf(entry) }
            grid.onReorder = { [weak self] from, to in
                let target = to > from ? to + 1 : to
                self?.store.moveShelf(from: IndexSet(integer: from), to: target)
            }
        }

        installGrid(grid)
        contentHeightNeeded = 34 + grid.contentHeight + 8 + 32
    }

    private func buildResults(query: String) {
        currentResults = store.search(query)
        installHeader(makeHeader(title: "搜索结果", count: currentResults.count,
                                 trailing: currentResults.isEmpty ? nil : "⌘1–9 直选"))

        guard !currentResults.isEmpty else {
            contentHeightNeeded = 220
            installEmptyState(
                icon: "magnifyingglass",
                title: "没有匹配的应用",
                detail: store.isCatalogLoading ? "正在扫描应用目录…" : "试试完整名称或拼音首字母，清空返回菜单栏整理",
                actionTitle: nil,
                action: nil
            )
            return
        }

        let rows = currentResults.enumerated().map { index, app -> RowView in
            let row = RowView(
                icon: IconCache.shared.icon(path: app.path),
                title: app.name,
                subtitle: shortened(app.path),
                accessory: makeResultAccessory(app: app, index: index)
            )
            row.onClick = { [weak self] in
                self?.store.launch(path: app.path)
                closePanel()
            }
            return row
        }

        contentHeightNeeded = 34 + CGFloat(rows.count) * Theme.rowStride + 8
        let list = ReorderListView()
        list.setRows(rows)
        installList(list)
    }

    private func buildTidy() {
        guard store.axTrusted else {
            contentHeightNeeded = 220
            installEmptyState(
                icon: "lock.shield",
                title: "需要辅助功能权限",
                detail: "读取菜单栏图标归属，才能按 App 收起",
                actionTitle: "去授权",
                action: { [weak self] in
                    self?.store.requestAccessibility()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self?.store.scanMenuBarIfStale(3) }
                }
            )
            return
        }

        let onboard = store.hiddenApps.isEmpty && store.hiddenSystemItems.isEmpty && !store.hasOnboarded

        let board = MenuBarBoard(store: store)
        self.board = board
        board.onToggleCollapsed = { [weak self] in self?.toggleCollapsed() }
        board.showsCollapseToggle = !onboard
        board.setCollapsed(isCollapsed)
        board.filterQuery = tidyQuery
        board.translatesAutoresizingMaskIntoConstraints = false
        contentArea.addSubview(board)

        var boardTop = contentArea.topAnchor
        if onboard {
            let banner = makeOnboardingBanner()
            contentArea.addSubview(banner)
            NSLayoutConstraint.activate([
                banner.topAnchor.constraint(equalTo: contentArea.topAnchor),
                banner.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: Theme.inset),
                banner.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -Theme.inset),
                banner.heightAnchor.constraint(equalToConstant: 96)
            ])
            boardTop = banner.bottomAnchor
        }
        NSLayoutConstraint.activate([
            board.topAnchor.constraint(equalTo: boardTop, constant: onboard ? 8 : 0),
            board.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            board.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            board.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor)
        ])
        // 分区板自己按内容算高度：一屏放得下就全部展开，放不下再滚动
        let bannerOffset: CGFloat = onboard ? 96 + 8 : 0
        contentHeightNeeded = board.requiredHeight + bannerOffset
        board.onContentHeightChange = { [weak self] height in
            guard let self, self.mode == .tidy, self.board === board else { return }
            self.contentHeightNeeded = height + bannerOffset
            if abs(self.desiredHeight - (height + bannerOffset + Theme.searchHeight + Theme.footerHeight + 2)) < 1 { return }
            self.notifyHeight()
        }

        // 把分区板格子插入 Tab 环：搜索框 → 格子 → 次要按钮
        searchField.nextKeyView = board.keyboardView
        board.keyboardView.nextKeyView = secondaryButton
    }

    /// 首启引导横幅：授权后还没收起过任何 App 时出现一次，关闭或首次收起后不再显示
    private func makeOnboardingBanner() -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = Theme.hoverFill.cgColor
        box.layer?.cornerRadius = Theme.cellRadius
        box.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView(image: NSImage(systemSymbolName: "hand.wave", accessibilityDescription: nil) ?? NSImage())
        iconView.contentTintColor = Theme.secondary
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField.label("欢迎使用 BarTools", size: 13, weight: .medium, color: Theme.secondary)
        let detail = NSTextField(labelWithString: "点图标直接打开应用；按住图标拖到另一段，就在面板与菜单栏之间搬移。⌃⌥B 开合面板，右键可忽略不常用的 App。")
        detail.font = Theme.font(11)
        detail.textColor = Theme.tertiary
        detail.alignment = .left
        detail.maximumNumberOfLines = 0
        detail.lineBreakMode = .byWordWrapping
        detail.preferredMaxLayoutWidth = 232
        detail.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [title, detail])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭引导") ?? NSImage(),
                             target: self, action: #selector(closeOnboarding(_:)))
        close.bezelStyle = .inline
        close.isBordered = false
        close.contentTintColor = Theme.tertiary
        close.translatesAutoresizingMaskIntoConstraints = false
        close.setAccessibilityLabel("关闭引导")

        box.addSubview(iconView)
        box.addSubview(textStack)
        box.addSubview(close)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            iconView.topAnchor.constraint(equalTo: box.topAnchor, constant: 16),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            textStack.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            textStack.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -8),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: box.bottomAnchor, constant: -12),

            close.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            close.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            close.widthAnchor.constraint(equalToConstant: 16),
            close.heightAnchor.constraint(equalToConstant: 16)
        ])
        return box
    }

    @objc private func closeOnboarding(_ sender: NSButton) {
        store.markOnboarded()
        refreshContent()
    }

    // MARK: - Sub builders

    private func makeHeader(
        title: String,
        count: Int,
        trailing: String?,
        action: (() -> Void)? = nil
    ) -> NSView {
        let container = NSView()
        let titleLabel = NSTextField.label(title, size: 12, weight: .semibold, color: Theme.secondary)
        let countLabel = NSTextField.label("\(count)", size: 12, color: Theme.tertiary)
        let stack = NSStackView(views: [titleLabel, countLabel])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        if let trailing {
            let button = NSButton(title: trailing, target: nil, action: nil)
            button.isBordered = false
            button.font = Theme.font(12)
            button.contentTintColor = Theme.tertiary
            button.translatesAutoresizingMaskIntoConstraints = false
            if let action {
                let handler = ActionBox(action)
                objc_setAssociatedObject(button, "actionBox", handler, .OBJC_ASSOCIATION_RETAIN)
                button.target = handler
                button.action = #selector(ActionBox.invoke)
            } else {
                button.isEnabled = false
            }
            container.addSubview(button)
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                button.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
        }

        return container
    }

    private func makeIconButton(_ symbol: String, handler: @escaping () -> Void) -> NSView {
        let box = ActionBox(handler)
        let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
        symbolImage.isTemplate = true
        let button = NSButton(image: symbolImage, target: box, action: #selector(ActionBox.invoke))
        button.isBordered = false
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = Theme.secondary
        button.image?.size = NSSize(width: 16, height: 16)
        button.contentTintColor = Theme.tertiary
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 20),
            button.heightAnchor.constraint(equalToConstant: 20)
        ])
        objc_setAssociatedObject(button, "actionBox", box, .OBJC_ASSOCIATION_RETAIN)
        button.setAccessibilityLabel(symbol == "plus.circle" ? "加入收纳栏" : symbol)
        return button
    }

    private func makeResultAccessory(app: AppInfo, index: Int) -> NSView {
        var views: [NSView] = []
        if index < 9 {
            let badge = NSTextField.label("⌘\(index + 1)", size: 12, color: Theme.tertiary)
            badge.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            views.append(badge)
        }
        if store.isInShelf(app.path) {
            let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil) ?? NSImage())
            check.contentTintColor = Theme.tertiary
            check.translatesAutoresizingMaskIntoConstraints = false
            check.widthAnchor.constraint(equalToConstant: 16).isActive = true
            check.heightAnchor.constraint(equalToConstant: 16).isActive = true
            check.setAccessibilityLabel("已在收纳栏")
            views.append(check)
        } else {
            views.append(makeIconButton("plus.circle") { [weak self] in
                self?.store.addToShelf(app)
            })
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    private func installHeader(_ header: NSView) {
        header.translatesAutoresizingMaskIntoConstraints = false
        contentArea.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: Theme.inset),
            header.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -Theme.inset),
            header.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    private func installList(_ list: ReorderListView) {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        scroll.documentView = list
        list.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: list.contentHeight)
        list.autoresizingMask = [.width]

        contentArea.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: 34),
            scroll.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor)
        ])
    }

    private func installGrid(_ grid: GridView) {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        scroll.documentView = grid
        grid.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: grid.contentHeight)
        grid.autoresizingMask = [.width]

        let bar = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        let button = NSButton(title: occupancyText(), target: nil, action: nil)
        button.isBordered = false
        button.font = Theme.font(12)
        button.contentTintColor = Theme.tertiary
        button.alignment = .left
        button.translatesAutoresizingMaskIntoConstraints = false
        let box = ActionBox { [weak self] in self?.showMode(.tidy) }
        objc_setAssociatedObject(button, "actionBox", box, .OBJC_ASSOCIATION_RETAIN)
        button.target = box
        button.action = #selector(ActionBox.invoke)
        occupancyButton = button
        bar.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            button.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            button.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor)
        ])

        contentArea.addSubview(scroll)
        contentArea.addSubview(bar)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: 34),
            scroll.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),

            bar.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: Theme.inset),
            bar.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -Theme.inset),
            bar.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor, constant: -2),
            bar.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    private func installOccupancyBar() {
        let button = NSButton(title: occupancyText(), target: nil, action: nil)
        button.isBordered = false
        button.font = Theme.font(12)
        button.contentTintColor = Theme.tertiary
        button.translatesAutoresizingMaskIntoConstraints = false
        let box = ActionBox { [weak self] in self?.showMode(.tidy) }
        objc_setAssociatedObject(button, "actionBox", box, .OBJC_ASSOCIATION_RETAIN)
        button.target = box
        button.action = #selector(ActionBox.invoke)
        occupancyButton = button

        contentArea.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: contentArea.centerXAnchor),
            button.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor, constant: -8)
        ])
    }

    private func occupancyText() -> String {
        let count = store.menuBarItems.count
        return count > 0
            ? "菜单栏还有 \(count) 个图标在占位 → 查看"
            : "查看菜单栏图标占用 →"
    }

    private func installEmptyState(
        icon: String,
        title: String,
        detail: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let imageView = NSImageView(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil) ?? NSImage())
        imageView.contentTintColor = Theme.tertiary
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField.label(title, size: 16, color: Theme.secondary)
        titleLabel.alignment = .center
        let detailLabel = NSTextField.label(detail, size: 12, color: Theme.tertiary)
        detailLabel.alignment = .center

        let stack = NSStackView(views: [imageView, titleLabel, detailLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 28),
            imageView.heightAnchor.constraint(equalToConstant: 28),
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        if let actionTitle, let action {
            let box = ActionBox(action)
            let button = NSButton(title: actionTitle, target: box, action: #selector(ActionBox.invoke))
            button.isBordered = false
            button.font = Theme.font(12, .medium)
            button.contentTintColor = Theme.secondary
            button.translatesAutoresizingMaskIntoConstraints = false
            objc_setAssociatedObject(button, "actionBox", box, .OBJC_ASSOCIATION_RETAIN)
            container.addSubview(button)
            NSLayoutConstraint.activate([
                button.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8),
                button.centerXAnchor.constraint(equalTo: container.centerXAnchor)
            ])
        }

        contentArea.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: 34),
            container.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor)
        ])
    }

    private func shortened(_ path: String) -> String {
        path
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
            .replacingOccurrences(of: ".app", with: "")
    }

    // MARK: - Footer

    private func updateFooter() {
        if !store.toast.isEmpty {
            hintLabel.stringValue = store.toast
            hintLabel.textColor = Theme.secondary
        } else {
            if mode == .tidy {
                hintLabel.stringValue = "点按打开 · 拖动切换分组 · ⌃⌥H 收起"
            } else if store.shelf.isEmpty {
                hintLabel.stringValue = "点图标打开 · 在「整理菜单栏」里改收起名单"
            } else {
                hintLabel.stringValue = "↵ 打开 · ⌘↵ 加入收纳栏"
            }
            hintLabel.textColor = Theme.tertiary
        }

        // 单页面板：不显示「返回 / 整理菜单栏」
        secondaryButton.isHidden = true
        primaryButton.isHidden = true
        primaryButton.isEnabled = true
    }

    // MARK: - Actions

    @objc private func primaryTapped() {
        switch mode {
        case .main:
            mode = .tidy
            store.scanMenuBarIfStale(3)
            tidyDraft = store.menuBarItems
            refreshContent()
        case .tidy:
            break
        }
    }

    @objc private func secondaryTapped() {
        mode = .main
        refreshContent()
    }

    @objc func commit() {
        guard mode == .main, let first = currentResults.first else { return }
        _ = first
        if NSEvent.modifierFlags.contains(.command) {
            store.addToShelf(first)
            searchField.stringValue = ""
            refreshContent()
            return
        }
        store.launch(path: first.path)
        closePanel()
    }

    func controlTextDidChange(_ obj: Notification) {
        handleFieldTextChanged()
    }

    private func handleFieldTextChanged() {
        let text = searchField.stringValue
        if mode == .tidy {
            // 分区板内跨栏过滤：只把词交给板子，别整页重建——
            // refreshContent 会删掉 board 再新建一个，滚动位置和键盘选中跟着一起丢
            tidyQuery = text
            if let board {
                board.filterQuery = text
                notifyHeight()
            } else {
                refreshContent()
            }
            return
        }
        // main 模式（启动墙 / 全目录搜索）：清空则回到分区板
        if mode == .main, text.isEmpty {
            tidyQuery = ""
            mode = .tidy
        }
        refreshContent()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            closePanel()
            return true
        }
        return false
    }



    // MARK: - Focus

    func focusSearch() {
        window?.makeFirstResponder(searchField)
    }

    func showMode(_ newMode: Mode) {
        store.scanMenuBarIfStale()
        if newMode == .tidy {
            searchField.stringValue = ""
            tidyQuery = ""
            store.scanMenuBarIfStale(3)
            tidyDraft = store.menuBarItems
        }
        // 已经是同一个模式就别整页重建：面板每次打开都重建会白闪一下
        let alreadyBuilt = mode == newMode && !contentArea.subviews.isEmpty
        mode = newMode
        if alreadyBuilt {
            board?.reload()
            updateFooter()
            notifyHeight()
            return
        }
        refreshContent(animated: true)
    }

    func resetToMain() {
        showMode(.tidy)
    }

    // MARK: - 收起态

    func toggleCollapsed() {
        setCollapsed(!isCollapsed)
    }

    func setCollapsed(_ collapsed: Bool) {
        guard mode == .tidy, collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        board?.setCollapsed(collapsed)
        applyChrome()
    }

    /// 顶部搜索区与底部页脚的「在不在」只有这一个出口：
    /// 搜索开关和收起态都改这两条高度，分成两套逻辑会互相覆盖
    private func applyChrome() {
        let showSearch = store.searchEnabled && !isCollapsed
        let showFooter = !isCollapsed
        searchHeightConstraint.constant = showSearch ? Theme.searchHeight : 0
        footerHeightConstraint.constant = showFooter ? Theme.footerHeight : 0
        searchArea.isHidden = !showSearch
        topSeparatorView?.isHidden = !showSearch
        footerView?.isHidden = !showFooter
        bottomSeparatorView?.isHidden = !showFooter
        if !showSearch {
            // 关掉搜索框就把过滤词一起清掉：否则板上还挂着上一次的筛选，用户看不到入口却看不到全部
            clearSearch()
        } else if !isCollapsed {
            DispatchQueue.main.async { [weak self] in self?.focusSearch() }
        }
        notifyHeight()
    }

    private func clearSearch() {
        guard !searchField.stringValue.isEmpty || !tidyQuery.isEmpty else { return }
        searchField.stringValue = ""
        tidyQuery = ""
        board?.filterQuery = ""
    }
}

/// 把闭包塞进 target/action
final class ActionBox: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke() { handler() }
}
