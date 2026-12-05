import Foundation

/// Coordinates callers that need a scan newer than the one already in flight.
/// A request received during a scan forces one follow-up, and its completion
/// waits until that follow-up has finished.
final class ScanCompletionCoordinator {
    private(set) var isScanning = false
    private var needsFollowUp = false
    private var completions: [() -> Void] = []

    /// Returns true when the caller should start a scan now.
    func requestScan(completion: (() -> Void)? = nil) -> Bool {
        if let completion { completions.append(completion) }
        guard !isScanning else {
            needsFollowUp = true
            return false
        }
        isScanning = true
        return true
    }

    /// Returns true when the caller must immediately start the queued follow-up.
    func finishCurrentScan() -> Bool {
        guard isScanning else { return false }
        if needsFollowUp {
            needsFollowUp = false
            return true
        }

        isScanning = false
        let callbacks = completions
        completions.removeAll()
        callbacks.forEach { $0() }
        return false
    }
}
