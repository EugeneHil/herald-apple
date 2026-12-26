// EventFanoutTests (Plan 4 Task 13 part 2, LNK-39): the composition
// fan-out — one single-consumer stream fanned out to several branches (the
// app roots' view models and call-layout watcher), the missed-call recorder
// over the CallReporting seam, and the live network monitor's initial state.

@testable import Calls
import CallStats
import CoreBridge
import Foundation
import XCTest

final class EventFanoutTests: XCTestCase {
    func test_multiplexer_delivers_every_element_to_every_branch() async {
        let (source, sourceContinuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .unbounded)
        let multiplexer = EventMultiplexer(source)
        let first = multiplexer.subscribe()
        let second = multiplexer.subscribe()

        sourceContinuation.yield(1)
        sourceContinuation.yield(2)

        var received: [Int] = []
        for await element in first {
            received.append(element)
            if element == 2 {
                break
            }
        }
        var receivedSecond: [Int] = []
        for await element in second {
            receivedSecond.append(element)
            if element == 2 {
                break
            }
        }
        XCTAssertEqual(received, [1, 2])
        XCTAssertEqual(receivedSecond, [1, 2])
    }

    func test_multiplexer_does_not_replay_news_to_a_late_branch() async {
        // F1 (2026-12-22 rehearsal): an element the pump already consumed
        // before a branch subscribed is news — the multiplexer replays
        // state (replayLatestWhere) only. The composition must therefore
        // subscribe every branch before the source can produce anything:
        // this is the contract the session signaling branches rely on.
        let (source, sourceContinuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .unbounded)
        let multiplexer = EventMultiplexer(source)

        // A branch that is definitely being served: its element proves the
        // pump consumed the element before the late branch subscribes.
        let early = multiplexer.subscribe()
        sourceContinuation.yield(1)
        var consumed: [Int] = []
        for await element in early {
            consumed.append(element)
            break
        }
        XCTAssertEqual(consumed, [1], "the pump served the early branch")

        let late = multiplexer.subscribe()
        sourceContinuation.yield(2)
        sourceContinuation.finish()

        var received: [Int] = []
        for await element in late {
            received.append(element)
        }
        XCTAssertEqual(received, [2], "news consumed before subscribe is not replayed")
    }

    func test_multiplexer_detached_branch_does_not_starve_the_rest() async {
        let (source, sourceContinuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .unbounded)
        let multiplexer = EventMultiplexer(source)
        let detached = multiplexer.subscribe()
        let remaining = multiplexer.subscribe()

        // One element reaches both branches; then the detached branch's
        // iteration is abandoned (the break cancels its task, which
        // detaches the branch through onTermination).
        sourceContinuation.yield(1)
        var firstValue: Int?
        for await element in detached {
            firstValue = element
            break
        }
        XCTAssertEqual(firstValue, 1)

        sourceContinuation.yield(7)
        var received: [Int] = []
        for await element in remaining {
            received.append(element)
            if element == 7 {
                break
            }
        }
        XCTAssertEqual(
            received,
            [1, 7],
            "the surviving branch keeps flowing after the detachment (its pre-detachment element stays buffered)"
        )
    }

    func test_multiplexer_finishes_branches_with_the_source() async {
        let (source, sourceContinuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .unbounded)
        let multiplexer = EventMultiplexer(source)
        let branch = multiplexer.subscribe()

        sourceContinuation.yield(1)
        sourceContinuation.finish()

        var received: [Int] = []
        for await element in branch {
            received.append(element)
        }
        XCTAssertEqual(received, [1], "the branch drains buffered elements, then finishes")

        let late = multiplexer.subscribe()
        var lateReceived: [Int] = []
        for await element in late {
            lateReceived.append(element)
        }
        XCTAssertTrue(lateReceived.isEmpty, "a late subscriber sees the finished source")
    }

    func test_multiplexer_replays_the_newest_state_to_a_late_branch() async {
        // Negative elements are state (each replaces the previous one),
        // positive ones are news. A branch subscribing after a state passed
        // starts from that state.
        let (source, sourceContinuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .unbounded)
        let multiplexer = EventMultiplexer(source, replayLatestWhere: { $0 < 0 })
        let probe = multiplexer.subscribe()

        sourceContinuation.yield(-1)
        sourceContinuation.yield(5)
        sourceContinuation.yield(-2)

        // The probe branch proves the pump passed the state by before the
        // late branch subscribes.
        var probeReceived: [Int] = []
        for await element in probe {
            probeReceived.append(element)
            if element == -2 {
                break
            }
        }
        XCTAssertEqual(probeReceived, [-1, 5, -2])

        let late = multiplexer.subscribe()
        sourceContinuation.yield(7)

        var received: [Int] = []
        for await element in late {
            received.append(element)
            if element == 7 {
                break
            }
        }
        XCTAssertEqual(
            received,
            [-2, 7],
            "a late branch starts from the newest state; older states and earlier news are not replayed"
        )
    }

    func test_multiplexer_state_replay_delivers_each_element_once_to_early_branches() async {
        let (source, sourceContinuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .unbounded)
        let multiplexer = EventMultiplexer(source, replayLatestWhere: { $0 < 0 })
        let branch = multiplexer.subscribe()

        sourceContinuation.yield(3)
        sourceContinuation.yield(-1)
        sourceContinuation.yield(4)

        var received: [Int] = []
        for await element in branch {
            received.append(element)
            if element == 4 {
                break
            }
        }
        XCTAssertEqual(received, [3, -1, 4], "a branch that predates the state sees the plain flow")
    }

    func test_fanout_map_transforms_elements() async {
        let (source, sourceContinuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .unbounded)
        let mapped = fanoutMap(source) { Int($0) ?? 0 }

        sourceContinuation.yield("12")
        sourceContinuation.yield("nope")
        sourceContinuation.finish()

        var received: [Int] = []
        for await element in mapped {
            received.append(element)
        }
        XCTAssertEqual(received, [12, 0])
    }

    func test_missed_call_recorder_records_missed_incoming_calls() async {
        let recorder = MissedCallRecorder()
        let primary = FakeCallReporting()
        recorder.setPrimary(primary)

        await recorder.reportIncoming(callId: "c1", peer: "bob", video: true)
        await recorder.reportEnded(callId: "c1", reason: .cancelled)
        await recorder.reportIncoming(callId: "c2", peer: "carol", video: false)
        await recorder.reportEnded(callId: "c2", reason: .missed)

        var notices: [MissedCallNotice] = []
        for await notice in recorder.calls {
            notices.append(notice)
            break
        }
        XCTAssertEqual(notices.first, MissedCallNotice(peer: "carol", ts: notices.first?.ts ?? 0))
        XCTAssertEqual(primary.incoming.count, 2, "every report forwards to the platform reporter")
        XCTAssertEqual(primary.ended.count, 2)
        XCTAssertEqual(primary.ended.last?.reason, .missed)
    }

    func test_missed_call_recorder_without_primary_never_crashes() async {
        let recorder = MissedCallRecorder()
        await recorder.startRinging()
        await recorder.reportIncoming(callId: "c1", peer: "bob", video: false)
        await recorder.reportEnded(callId: "c1", reason: .normal)
        await recorder.stopRinging()

        let primary = FakeCallReporting()
        recorder.setPrimary(primary)
        XCTAssertEqual(primary.incoming.count, 0, "reports before the binding are not replayed")
    }
}

/// The layout input the app roots read (spec 4.7): the Mac shell shows the
/// conversation with the caller beside the call, so the layout state names
/// the call's peer next to its kind.
@MainActor
final class CallLayoutStateTests: XCTestCase {
    func test_layout_state_names_the_call_peer() {
        let layout = CallLayoutState()
        XCTAssertEqual(layout.peer, "", "no call, no peer")

        layout.update(CallState(kind: .incomingRinging, callId: "c1", peer: "bob", video: false, endReason: nil))
        XCTAssertTrue(layout.showsCallScreen)
        XCTAssertEqual(layout.peer, "bob", "the shell learns whom the call is with")

        layout.update(CallState(kind: .ended, callId: "c1", peer: "bob", video: false, endReason: .missed))
        XCTAssertFalse(layout.showsCallScreen)
        XCTAssertEqual(layout.peer, "bob", "the ended snapshot still names the call")

        layout.update(.idle)
        XCTAssertEqual(layout.peer, "", "the idle snapshot clears it")
    }
}
