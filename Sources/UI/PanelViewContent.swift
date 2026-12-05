import AppKit

// 面板空态：从 PanelView 拆出，主文件只留状态与流程
extension PanelView {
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
}
