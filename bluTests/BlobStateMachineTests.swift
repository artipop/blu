import Testing
@testable import blu

@Suite("BlobStateMachine")
struct BlobStateMachineTests {
    typealias M = BlobStateMachine

    @Test func addressedFromIdleAndResult() {
        #expect(M.reduce(.idle, .addressed) == .addressed)
        // An unseen result or error survives being called.
        #expect(M.reduce(.resultReady, .addressed) == .resultReady)
        #expect(M.reduce(.error, .addressed) == .error)
    }

    @Test func addressedDoesNotOverrideBusyStates() {
        #expect(M.reduce(.working, .addressed) == .working)
        #expect(M.reduce(.needsApproval, .addressed) == .needsApproval)
    }

    @Test func acknowledgedOnlyFromAddressed() {
        #expect(M.reduce(.addressed, .acknowledged) == .acknowledging)
        #expect(M.reduce(.working, .acknowledged) == .working)
        #expect(M.reduce(.idle, .acknowledged) == .idle)
    }

    @Test(arguments: BlobState.allCases)
    func settleOnlyFromAddressedOrAcknowledging(_ state: BlobState) {
        let expected: BlobState = (state == .addressed || state == .acknowledging) ? .idle : state
        #expect(M.reduce(state, .settle) == expected)
    }

    @Test(arguments: BlobState.allCases)
    func resultOpenedClearsResultAndError(_ state: BlobState) {
        let expected: BlobState = (state == .resultReady || state == .error) ? .idle : state
        #expect(M.reduce(state, .resultOpened) == expected)
    }

    @Test func approvalCycle() {
        #expect(M.reduce(.working, .approvalRequested) == .needsApproval)
        #expect(M.reduce(.needsApproval, .approvalResolved) == .working)
        #expect(M.reduce(.idle, .approvalResolved) == .idle)
    }

    @Test(arguments: BlobState.allCases)
    func taskEventsAlwaysApply(_ state: BlobState) {
        #expect(M.reduce(state, .taskStarted) == .working)
        #expect(M.reduce(state, .taskCompleted) == .resultReady)
        #expect(M.reduce(state, .taskFailed) == .error)
        #expect(M.reduce(state, .taskCancelled) == .idle)
    }

    @Test func fullPath() {
        let events: [BlobEvent] = [.addressed, .acknowledged, .taskStarted, .addressed, .settle,
                                   .approvalRequested, .approvalResolved, .taskCompleted, .settle, .resultOpened]
        var state = BlobState.idle
        var trace: [BlobState] = []
        for e in events {
            state = M.reduce(state, e)
            trace.append(state)
        }
        #expect(trace == [.addressed, .acknowledging, .working, .working, .working,
                          .needsApproval, .working, .resultReady, .resultReady, .idle])
    }
}
