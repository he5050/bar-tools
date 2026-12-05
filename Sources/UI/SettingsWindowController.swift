import AppKit
import Combine

/// 设置窗口：把散落在右键菜单里的配置收拢到一页（`⌘,` 打开）
final class SettingsController: NSWindowController {
    private let store: Store
    private var delaySlider: NSSlider?
    private var delayLabel: NSTextField?
    private var openRecorder: KeyRecorder?
    private var toggleRecorder: KeyRecorder?
    private var conflictLabel: NSTextField?
    private var importLabel: NSTextField?
    private var ignoredAppPicker: NSPopUpButton?
    private var restoreIgnoredAppButton: NSButton?
    private var ignoredAppsEmptyLabel: NSTextField?
    private var ignoredAppsCancellable: AnyCancellable?
    /// 每个勾选框配一个取值闭包：窗口重新获得焦点时按 Store 的真实状态回填，
    /// 避免在别处（右键菜单 / 导入备份）改过之后，这里还显示旧勾选
    private var stateRefreshers: [(button: NSButton, value: () -> Bool)] = []
    private var keyObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private var hasPositionedWindow = false

    /// 快捷键改完后回调，由 AppDelegate 重新注册全局热键
    var onHotKeysChanged: (() -> Void)?

    /// 热键注册失败、AppDelegate 把 Store 里的绑定退回上一次生效值时，
    /// 让设置窗口里显示的组合也退回去（只改显示，不再触发 onChange）
    func applyHotKeyBindings(open: KeyBinding, toggle: KeyBinding) {
        openRecorder?.setBinding(open)
        toggleRecorder?.setBinding(toggle)
        clearConflict()
    }

    init(store: Store) {
        self.store = store
        super.init(window: nil)
        ignoredAppsCancellable = store.$ignoredApps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshIgnoredAppPicker() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    deinit {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    func show() {
        if window == nil { buildWindow() }
        if !hasPositionedWindow, let window {
            // 只第一次定位；之后保留用户挪过的位置。跨启动用 frame autosave。
            if !window.setFrameUsingName("BarToolsSettings") { window.center() }
            hasPositionedWindow = true
        }
        refreshIgnoredAppPicker()
        refreshStates()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 构建

    private func buildWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 470),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "设置"
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("BarToolsSettings")

        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 18
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 16),
            root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -16),
            root.bottomAnchor.constraint(lessThanOrEqualTo: window.contentView!.bottomAnchor, constant: -16)
        ])

        root.addArrangedSubview(generalSection())
        root.addArrangedSubview(ignoredAppsSection())
        root.addArrangedSubview(hoverSection())
        root.addArrangedSubview(shortcutSection())
        root.addArrangedSubview(dataSection())
        root.addArrangedSubview(aboutSection())
        // 六组统一左对齐、同宽：默认按内容宽度居中，会让"通用 / 忽略 / 悬停..."左边距参差
        root.alignment = .leading
        for sectionView in root.arrangedSubviews {
            sectionView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }

        self.window = window
        // 从状态栏菜单 / 导入备份改了设置后回到这个窗口，勾选要跟 Store 对齐
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            self?.refreshStates()
            self?.refreshIgnoredAppPicker()
        }
        // 右键菜单改悬停开关时窗口一直是 key，不会触发 didBecomeKey；
        // 直接听偏好写入，勾选才能当场跟手
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshStates()
            self?.refreshIgnoredAppPicker()
        }
    }

    // MARK: - 分组

    private func generalSection() -> NSView {
        let box = section(title: "通用")
        box.addArrangedSubview(checkRow(
            title: "开机时自动启动 BarTools",
            state: { self.store.launchAtLogin },
            toggle: { [weak self] on in
                self?.store.launchAtLogin = on
                // 写 plist / launchctl 可能失败：立即按真实状态回填，别让勾选框停在假成功
                DispatchQueue.main.async { self?.refreshStates() }
            }
        ))
        box.addArrangedSubview(checkRow(
            title: "面板失去焦点后自动关闭",
            state: { self.store.closeOnResign },
            toggle: { self.store.closeOnResign = $0 }
        ))
        box.addArrangedSubview(checkRow(
            title: "记住面板上次打开的位置",
            state: { self.store.rememberPanelFrame },
            toggle: { self.store.rememberPanelFrame = $0 }
        ))
        box.addArrangedSubview(checkRow(
            title: "启用搜索框",
            state: { self.store.searchEnabled },
            toggle: { self.store.searchEnabled = $0 }
        ))
        return box
    }

    private func hoverSection() -> NSView {
        let box = section(title: "悬停展开")
        box.addArrangedSubview(checkRow(
            title: "鼠标停在状态栏图标上自动展开",
            state: { self.store.hoverOpen },
            toggle: { self.store.hoverOpen = $0 }
        ))

        let delayRow = NSStackView()
        delayRow.orientation = .horizontal
        delayRow.spacing = 10
        let slider = NSSlider(value: store.hoverDelay, minValue: 0.3, maxValue: 2.0,
                              target: self, action: #selector(delayChanged(_:)))
        slider.isContinuous = true
        slider.doubleValue = store.hoverDelay
        let label = NSTextField(labelWithString: Self.delayText(store.hoverDelay))
        label.font = Theme.font(12)
        label.textColor = Theme.tertiary
        label.widthAnchor.constraint(equalToConstant: 44).isActive = true
        delayRow.addArrangedSubview(slider)
        delayRow.addArrangedSubview(label)
        delaySlider = slider
        delayLabel = label
        box.addArrangedSubview(delayRow)
        return box
    }

    private func ignoredAppsSection() -> NSView {
        let box = section(title: "忽略的 App")
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10

        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.widthAnchor.constraint(equalToConstant: 250).isActive = true
        ignoredAppPicker = picker
        row.addArrangedSubview(picker)

        let restore = NSButton(title: "恢复", target: self, action: #selector(restoreIgnoredApp))
        restore.isBordered = false
        restore.font = Theme.font(12)
        restore.contentTintColor = Theme.secondary
        restore.setAccessibilityLabel("恢复选中的忽略应用")
        restoreIgnoredAppButton = restore
        row.addArrangedSubview(restore)
        box.addArrangedSubview(row)

        let empty = NSTextField(labelWithString: "当前没有忽略的 App")
        empty.font = Theme.font(11)
        empty.textColor = Theme.tertiary
        ignoredAppsEmptyLabel = empty
        box.addArrangedSubview(empty)

        refreshIgnoredAppPicker()
        return box
    }

    private func refreshIgnoredAppPicker() {
        guard let picker = ignoredAppPicker else { return }
        let bundleIDs = store.ignoredApps.sorted()
        let names = Dictionary(uniqueKeysWithValues: bundleIDs.map { ($0, ignoredAppName($0)) })
        let choices = IgnoredAppChoice.make(bundleIDs: bundleIDs, displayNames: names)

        picker.removeAllItems()
        for choice in choices {
            picker.addItem(withTitle: choice.title)
            picker.lastItem?.representedObject = choice.bundleID
        }
        picker.isEnabled = !choices.isEmpty
        restoreIgnoredAppButton?.isEnabled = !choices.isEmpty
        ignoredAppsEmptyLabel?.isHidden = !choices.isEmpty
    }

    private func ignoredAppName(_ bundleID: String) -> String {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName {
            return running
        }
        guard let path = store.appPath(for: bundleID), let bundle = Bundle(path: path) else { return bundleID }
        return (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    @objc private func restoreIgnoredApp() {
        guard let bundleID = ignoredAppPicker?.selectedItem?.representedObject as? String else { return }
        store.unignoreApp(bundleID)
    }

    private func shortcutSection() -> NSView {
        let box = section(title: "快捷键")

        let openRec = KeyRecorder(binding: store.openPanelBinding)
        openRecorder = openRec
        openRec.setAccessibilityLabel("打开面板快捷键")
        openRec.onInvalid = { [weak self] message in self?.showConflict(message) }
        openRec.onChange = { [weak self] newBinding in
            guard let self else { return }
            if newBinding == self.store.toggleMenuBarBinding {
                self.showConflict("两组快捷键不能相同")
                openRec.setBinding(self.store.openPanelBinding)
                return
            }
            self.clearConflict()
            self.store.openPanelBinding = newBinding
            self.onHotKeysChanged?()
        }

        let toggleRec = KeyRecorder(binding: store.toggleMenuBarBinding)
        toggleRecorder = toggleRec
        toggleRec.setAccessibilityLabel("收起展开菜单栏快捷键")
        toggleRec.onInvalid = { [weak self] message in self?.showConflict(message) }
        toggleRec.onChange = { [weak self] newBinding in
            guard let self else { return }
            if newBinding == self.store.openPanelBinding {
                self.showConflict("两组快捷键不能相同")
                toggleRec.setBinding(self.store.toggleMenuBarBinding)
                return
            }
            self.clearConflict()
            self.store.toggleMenuBarBinding = newBinding
            self.onHotKeysChanged?()
        }

        box.addArrangedSubview(recorderRow(title: "打开面板", recorder: openRec))
        box.addArrangedSubview(recorderRow(title: "收起 / 展开菜单栏", recorder: toggleRec))

        let conflict = NSTextField(labelWithString: "")
        conflict.font = Theme.font(11)
        conflict.textColor = NSColor.systemRed
        conflict.isHidden = true
        conflictLabel = conflict
        box.addArrangedSubview(conflict)

        let resetButton = NSButton(title: "恢复默认快捷键", target: nil, action: nil)
        resetButton.isBordered = false
        resetButton.font = Theme.font(12)
        resetButton.contentTintColor = Theme.secondary
        let resetBox = ActionBox { [weak self] in
            guard let self else { return }
            self.store.openPanelBinding = .default
            self.store.toggleMenuBarBinding = .defaultToggle
            self.openRecorder?.setBinding(.default)
            self.toggleRecorder?.setBinding(.defaultToggle)
            self.clearConflict()
            self.onHotKeysChanged?()
        }
        objc_setAssociatedObject(resetButton, "actionBox", resetBox, .OBJC_ASSOCIATION_RETAIN)
        resetButton.target = resetBox
        resetButton.action = #selector(ActionBox.invoke)
        box.addArrangedSubview(resetButton)
        return box
    }

    private func recorderRow(title: String, recorder: KeyRecorder) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        let titleLabel = NSTextField.label(title, size: 13, color: Theme.secondary)
        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(NSView())
        row.addArrangedSubview(recorder)
        return row
    }

    private func showConflict(_ message: String) {
        conflictLabel?.stringValue = message
        conflictLabel?.isHidden = false
    }

    private func clearConflict() {
        conflictLabel?.isHidden = true
    }

    private func dataSection() -> NSView {
        let box = section(title: "数据")

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 16
        let exportBtn = linkButton(title: "导出备份", action: #selector(exportBackup))
        let importBtn = linkButton(title: "导入恢复", action: #selector(importBackup))
        row.addArrangedSubview(exportBtn)
        row.addArrangedSubview(importBtn)
        box.addArrangedSubview(row)

        let note = NSTextField(labelWithString: "备份包含隐藏名单、忽略名单、收纳栏、偏好与快捷键")
        note.font = Theme.font(11)
        note.textColor = Theme.tertiary
        note.maximumNumberOfLines = 0
        note.lineBreakMode = .byWordWrapping
        box.addArrangedSubview(note)

        let result = NSTextField(labelWithString: "")
        result.font = Theme.font(11)
        result.isHidden = true
        importLabel = result
        box.addArrangedSubview(result)
        return box
    }

    @objc private func exportBackup() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        let stamp = Self.backupStamp()
        panel.nameFieldStringValue = "BarTools备份-\(stamp).json"
        panel.title = "导出 BarTools 配置备份"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            guard let data = self?.store.backupData() else {
                self?.showImportResult(false, message: "导出失败：无法生成备份")
                return
            }
            do { try data.write(to: url, options: .atomic) } catch {
                self?.showImportResult(false, message: "导出失败")
            }
        }
    }

    @objc private func importBackup() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.title = "选择 BarTools 备份文件"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            // 先看文件大小再读：2MB 上限之外的文件不进入主线程内存
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                self?.showImportResult(false, message: "无法读取备份文件")
                return
            }
            if size > 2_000_000 {
                self?.showImportResult(false, message: "备份文件超过 2MB，已取消")
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                    DispatchQueue.main.async {
                        self?.showImportResult(false, message: "无法读取备份文件")
                    }
                    return
                }
                DispatchQueue.main.async {
                    self?.applyImportedBackup(data)
                }
            }
        }
    }

    private func applyImportedBackup(_ data: Data) {
        do {
            try store.restoreBackup(data: data)
            onHotKeysChanged?()
            applyHotKeyBindings(open: store.openPanelBinding, toggle: store.toggleMenuBarBinding)
            refreshStates()
            showImportResult(true, message: "已恢复备份配置")
        } catch let error as BackupError {
            switch error {
            case .tooLarge: showImportResult(false, message: "备份文件超过 2MB，已取消")
            case .tooManyItems: showImportResult(false, message: "备份条目数量异常，已取消")
            case .unsafeHotkey: showImportResult(false, message: "备份里的快捷键不安全，已取消")
            case .invalidFormat: showImportResult(false, message: "备份文件格式不正确")
            }
        } catch {
            showImportResult(false, message: "备份文件格式不正确")
        }
    }

    private func showImportResult(_ ok: Bool, message: String) {
        guard let importLabel else { return }
        importLabel.stringValue = message
        importLabel.textColor = ok ? NSColor.systemGreen : NSColor.systemRed
        importLabel.isHidden = false
    }

    private static func backupStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: Date())
    }

    private func aboutSection() -> NSView {
        let box = section(title: "关于")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        box.addArrangedSubview(infoRow(title: "版本", value: version))

        let logRow = NSStackView()
        logRow.orientation = .horizontal
        logRow.spacing = 16
        let openLog = linkButton(title: "打开日志文件", action: #selector(openLogFile))
        let revealLog = linkButton(title: "在访达中显示", action: #selector(revealLogFile))
        logRow.addArrangedSubview(openLog)
        logRow.addArrangedSubview(revealLog)
        box.addArrangedSubview(logRow)
        return box
    }

    private func linkButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.font = Theme.font(12)
        button.contentTintColor = Theme.secondary
        button.setAccessibilityLabel(title)
        return button
    }

    @objc private func openLogFile() {
        NSWorkspace.shared.open(BTLog.logFileURL)
    }

    @objc private func revealLogFile() {
        NSWorkspace.shared.activateFileViewerSelecting([BTLog.logFileURL])
    }

    // MARK: - 行组件

    private func section(title: String) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 10
        stack.alignment = .leading
        let titleLabel = NSTextField.label(title, size: 12, weight: .semibold, color: Theme.secondary)
        stack.addArrangedSubview(titleLabel)
        return stack
    }

    private func checkRow(title: String, state: @escaping () -> Bool, toggle: @escaping (Bool) -> Void) -> NSView {
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = state() ? .on : .off
        button.font = Theme.font(13)
        let box = ActionBox { toggle(button.state == .on) }
        objc_setAssociatedObject(button, "actionBox", box, .OBJC_ASSOCIATION_RETAIN)
        button.target = box
        button.action = #selector(ActionBox.invoke)
        stateRefreshers.append((button, state))
        return button
    }

    /// 按 Store 的真实值回填所有勾选框（不触发 action，只改显示）
    func refreshStates() {
        for item in stateRefreshers {
            let on = item.value()
            if (item.button.state == .on) != on { item.button.state = on ? .on : .off }
        }
    }

    private func infoRow(title: String, value: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        let titleLabel = NSTextField.label(title, size: 13, color: Theme.secondary)
        let valueLabel = NSTextField.label(value, size: 12, color: Theme.tertiary)
        valueLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(NSView())
        row.addArrangedSubview(valueLabel)
        return row
    }

    @objc private func delayChanged(_ slider: NSSlider) {
        let value = round(slider.doubleValue * 10) / 10
        store.hoverDelay = value
        delayLabel?.stringValue = Self.delayText(value)
    }

    private static func delayText(_ value: TimeInterval) -> String {
        String(format: "%.1fs", value)
    }
}
