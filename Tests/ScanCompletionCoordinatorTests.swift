import Foundation

@main
enum ScanCompletionCoordinatorTests {
    static func main() {
        let coordinator = ScanCompletionCoordinator()
        var completionCalls = 0

        precondition(coordinator.requestScan { completionCalls += 1 }, "first request starts a scan")
        precondition(!coordinator.requestScan { completionCalls += 1 }, "in-flight request queues a follow-up")
        precondition(completionCalls == 0, "completion must wait for fresh results")

        precondition(coordinator.finishCurrentScan(), "queued request requires another scan")
        precondition(completionCalls == 0, "completion must not run with the old result")
        precondition(!coordinator.finishCurrentScan(), "follow-up scan completes the request")
        precondition(completionCalls == 2, "all waiting callers complete after the follow-up")
        print("PASS: scan completions wait for the queued follow-up")
    }
}
