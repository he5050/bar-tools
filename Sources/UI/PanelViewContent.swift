import AppKit

// 面板的列表 / 网格 / 空态等视图搭建：从 PanelView 拆出来，主文件只留状态与流程
// 这些方法会直接改 PanelView 的容器和高度，所以依赖的成员在 PanelView 里改为 internal
extension PanelView {
        // MARK: - Sub builders

        func makeHeader(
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

        func makeIconButton(_ symbol: String, handler: @escaping () -> Void) -> NSView {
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

        func makeResultAccessory(app: AppInfo, index: Int) -> NSView {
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

        func installHeader(_ header: NSView) {
            header.translatesAutoresizingMaskIntoConstraints = false
            contentArea.addSubview(header)
            NSLayoutConstraint.activate([
                header.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: 8),
                header.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: Theme.inset),
                header.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -Theme.inset),
                header.heightAnchor.constraint(equalToConstant: 20)
            ])
        }

        func installList(_ list: ReorderListView) {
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

        func installGrid(_ grid: GridView) {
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

        func installOccupancyBar() {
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

        func occupancyText() -> String {
            let count = store.menuBarItems.count
            return count > 0
                ? "菜单栏还有 \(count) 个图标在占位 → 查看"
                : "查看菜单栏图标占用 →"
        }

        func installEmptyState(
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

        func shortened(_ path: String) -> String {
            path
                .replacingOccurrences(of: NSHomeDirectory(), with: "~")
                .replacingOccurrences(of: ".app", with: "")
        }
}
