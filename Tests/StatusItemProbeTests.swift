import AppKit

@main
struct StatusItemProbeTests {
    static func main() {
        let zeroTier = "com.zerotier.ZeroTier-UI"
        precondition(StatusItemProbe.shouldProbe(
            zeroTier, probeEnabled: false, failedBundleIDs: [zeroTier], hasPositionPreference: true))
        precondition(!StatusItemProbe.shouldProbe(
            zeroTier, probeEnabled: false, failedBundleIDs: [], hasPositionPreference: true),
                     "A stale preference alone must not add an app to the panel")
        precondition(!StatusItemProbe.shouldProbe(
            zeroTier, probeEnabled: false, failedBundleIDs: [zeroTier], hasPositionPreference: false),
                     "An AX failure without a status-item preference must not be included")
        precondition(StatusItemProbe.shouldProbe(
            zeroTier, probeEnabled: true, failedBundleIDs: [], hasPositionPreference: true),
                     "The existing opt-in probe must keep working")
        print("PASS: only AX-failed apps with a status-item preference qualify for fallback")
    }
}
