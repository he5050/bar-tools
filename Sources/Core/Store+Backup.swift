import Foundation

// 从 Store 拆出的备份/恢复：Store 已超过 800 行，备份序列化与导入校验独立维护。
extension Store {
    // MARK: - 备份 / 恢复

    /// 导出当前全部配置（隐藏名单、忽略名单、收纳栏、偏好、快捷键）为一份 JSON
    func backupData() -> Data? {
        let hidden: [String: Any] = [
            "apps": Array(hiddenApps).sorted(),
            "systemItems": Array(hiddenSystemItems).sorted(),
            "ignored": Array(ignoredApps).sorted()
        ]
        let prefs: [String: Any] = [
            "hoverOpen": hoverOpen,
            "hoverDelay": hoverDelay,
            "closeOnResign": closeOnResign,
            "rememberPanelFrame": rememberPanelFrame,
            "searchEnabled": searchEnabled,
            "boardOrder": boardOrder,
            "openPanelKey": bindingDict(openPanelBinding),
            "toggleMenuBarKey": bindingDict(toggleMenuBarBinding)
        ]
        let shelfJSON: Any = (try? JSONEncoder().encode(shelf))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        let dict: [String: Any] = [
            "version": 1,
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "hidden": hidden,
            "shelf": shelfJSON,
            "preferences": prefs
        ]
        return try? JSONSerialization.data(withJSONObject: dict, options: .prettyPrinted)
    }

    /// 从备份 JSON 恢复配置；格式不符或字段缺失会抛出错误，不改动现有数据
    func restoreBackup(data: Data) throws {
        // Decode the full document before touching state, preferences, or menu bar assertions.
        let backup = try BackupDocument.decode(data)
        let prefs = backup.preferences
        let restoredOpen = KeyBinding(keyCode: prefs.openPanelKey.keyCode,
                                      modifiers: prefs.openPanelKey.modifiers)
        let restoredToggle = KeyBinding(keyCode: prefs.toggleMenuBarKey.keyCode,
                                        modifiers: prefs.toggleMenuBarKey.modifiers)
        // 先校验再改任何状态：不安全的备份不能留下"半恢复"的内存数据
        guard restoredOpen.isSafeGlobal, restoredToggle.isSafeGlobal else {
            throw BackupError.unsafeHotkey
        }

        hiddenApps = Set(backup.hidden.apps)
        hiddenSystemItems = Set(backup.hidden.systemItems.filter {
            (0...255).contains($0) || MenuBarExtras.indices.contains($0)
        })
        ignoredApps = Set(backup.hidden.ignored ?? [])
        shelf = backup.shelf
            .map { ShelfEntry(path: $0.path, name: $0.name) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }

        hoverOpen = prefs.hoverOpen
        hoverDelay = prefs.hoverDelay
        closeOnResign = prefs.closeOnResign
        rememberPanelFrame = prefs.rememberPanelFrame
        searchEnabled = prefs.searchEnabled
        // 去重：重复 id 会让面板排序时的字典初始化直接崩溃（外部编辑/合并过的备份很容易带重复）
        var seen = Set<String>()
        let clean = prefs.boardOrder.filter { seen.insert($0).inserted }
        boardOrder = clean
        saveBoardOrder(clean)
        openPanelBinding = restoredOpen
        toggleMenuBarBinding = restoredToggle

        persistHidden()
        persist()
        applyHider()
    }

    private func bindingDict(_ binding: KeyBinding) -> [String: Int] {
        ["keyCode": Int(binding.keyCode), "modifiers": Int(binding.modifiers)]
    }
}
