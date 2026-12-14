import AppKit
import Darwin
import Foundation

/// macOS 27's per-application "Allow in the Menu Bar" preference.
///
/// Unlike assessment mode, this path leaves MenuBarAgent's normal item-click handling enabled.
/// Only entries BarTools changed from allowed to disallowed are restored later.
final class MenuBarNativeAllowList27 {
    private typealias Copy = @convention(c) (CFString, CFString, CFString, CFString, CFString) -> Unmanaged<CFPropertyList>?
    private typealias SetValue = @convention(c) (CFString, CFPropertyList?, CFString, CFString, CFString, CFString) -> Void
    private typealias Synchronize = @convention(c) (CFString, CFString, CFString, CFString) -> Bool

    private struct Preferences {
        let copy: Copy
        let set: SetValue
        let synchronize: Synchronize

        static let shared: Preferences? = {
            let path = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
            guard
                let handle = dlopen(path, RTLD_NOW),
                let copy = dlsym(handle, "_CFPreferencesCopyValueWithContainer"),
                let set = dlsym(handle, "_CFPreferencesSetValueWithContainer"),
                let synchronize = dlsym(handle, "_CFPreferencesSynchronizeWithContainer")
            else { return nil }
            return Preferences(copy: unsafeBitCast(copy, to: Copy.self),
                               set: unsafeBitCast(set, to: SetValue.self),
                               synchronize: unsafeBitCast(synchronize, to: Synchronize.self))
        }()

        static let key = "trackedApplications" as CFString
        static let applicationID = "group.com.apple.controlcenter" as CFString
        static let container = (NSHomeDirectory() + "/Library/Group Containers/group.com.apple.controlcenter") as CFString

        func read() throws -> [Any] {
            guard let data = copy(Self.key, Self.applicationID, kCFPreferencesCurrentUser,
                                 kCFPreferencesAnyHost, Self.container)?.takeRetainedValue() as? Data,
                  let array = TrackedApplications27.decode(data) else {
                throw NSError(domain: "BarTools.MenuBar27", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "MenuBarAgent app allow-list is unavailable"])
            }
            return array
        }

        func write(_ array: [Any]) throws {
            let data = try TrackedApplications27.encode(array)
            set(Self.key, data as CFData, Self.applicationID, kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost, Self.container)
            guard synchronize(Self.applicationID, kCFPreferencesCurrentUser,
                             kCFPreferencesAnyHost, Self.container) else {
                throw NSError(domain: "BarTools.MenuBar27", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "MenuBarAgent app allow-list did not synchronize"])
            }
        }
    }

    private let journalURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("BarTools/native-menu-bar-journal.json")
    }()

    var isAvailable: Bool {
        // 无宿主单元测试不是菜单栏管理进程，不能写用户的系统开关。
        guard Bundle.main.bundleIdentifier == "com.tools.bartools",
              #available(macOS 27.0, *), let preferences = Preferences.shared else { return false }
        return (try? preferences.read()) != nil
    }

    /// Returns bundle IDs that are not registered yet and can be retried after launch.
    func apply(hidden bundleIDs: Set<String>) throws -> Set<String> {
        guard let preferences = Preferences.shared else {
            throw NSError(domain: "BarTools.MenuBar27", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Container preference API is unavailable"])
        }
        let original = try preferences.read()
        let states = TrackedApplications27.allowedStates(in: original)
        let requestedSwitches = Dictionary(uniqueKeysWithValues: bundleIDs.map { id in
            (id, switchIdentifier(for: id, among: states))
        })
        let concealedSwitches = Set(requestedSwitches.values)
        var owned = try readJournal()
        let previouslyOwned = owned
        let toDisallow = Set(concealedSwitches.filter { states[$0] == true })
        let toAllow = owned.subtracting(concealedSwitches)

        // Journal first, so the next launch can recover a write interrupted by a crash.
        owned.formUnion(toDisallow)
        if owned != previouslyOwned { try writeJournal(owned) }

        let located = TrackedApplications27.ensureBundleLocations(for: concealedSwitches, in: original)
        let denied = TrackedApplications27.settingAllowed(false, for: toDisallow, in: located.array)
        let allowed = TrackedApplications27.settingAllowed(true, for: toAllow, in: denied.array)
        if !located.changed.isEmpty || !denied.changed.isEmpty || !allowed.changed.isEmpty {
            try preferences.write(allowed.array)
            let actual = TrackedApplications27.allowedStates(in: try preferences.read())
            guard denied.changed.allSatisfy({ actual[$0] == false }),
                  allowed.changed.allSatisfy({ actual[$0] == true }) else {
                throw NSError(domain: "BarTools.MenuBar27", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "MenuBarAgent did not retain the requested allow-list"])
            }
        }

        let finalStates = TrackedApplications27.allowedStates(in: allowed.array)
        let stillOwned = owned.intersection(concealedSwitches).filter { finalStates[$0] == false }
        if stillOwned != owned { try writeJournal(stillOwned) }
        return Set(bundleIDs.filter { finalStates[requestedSwitches[$0] ?? $0] == nil })
    }

    /// Restores only entries this app changed. A later launch also reconciles a stale journal.
    func restoreOwnedChanges() {
        guard Bundle.main.bundleIdentifier == "com.tools.bartools" else { return }
        do {
            let owned = try readJournal()
            guard !owned.isEmpty, let preferences = Preferences.shared else { return }
            let current = try preferences.read()
            let restored = TrackedApplications27.settingAllowed(true, for: owned, in: current)
            if !restored.changed.isEmpty { try preferences.write(restored.array) }
            try writeJournal([])
        } catch {
            btlog("native menu bar restore failed: \(error.localizedDescription)")
        }
    }

    private func switchIdentifier(for bundleID: String, among states: [String: Bool]) -> String {
        guard states[bundleID] == nil else { return bundleID }
        let applicationURL = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        guard let path = applicationURL?.path else { return bundleID }
        var candidate = URL(fileURLWithPath: path)
        while candidate.path != "/" {
            if candidate.pathExtension == "app",
               let enclosingID = Bundle(url: candidate)?.bundleIdentifier,
               states[enclosingID] != nil {
                return enclosingID
            }
            candidate.deleteLastPathComponent()
        }
        return bundleID
    }

    private func readJournal() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return [] }
        let data = try Data(contentsOf: journalURL)
        return Set(try JSONDecoder().decode([String].self, from: data))
    }

    private func writeJournal(_ bundleIDs: Set<String>) throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(bundleIDs.sorted())
        try data.write(to: journalURL, options: .atomic)
    }
}
