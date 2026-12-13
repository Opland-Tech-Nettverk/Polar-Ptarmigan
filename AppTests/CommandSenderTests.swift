import FridgeBLE
import FridgeProtocol
import Testing
@testable import Ptarmigan

/// A `send` that waits until the test lets each command finish, so overlapping
/// taps can be tested.
@MainActor
final class GatedSend {
    private(set) var sent: [FridgeCommand] = []
    private var waiting: [CheckedContinuation<CommandSender.Delivery, Never>] = []

    var inFlightCount: Int { waiting.count }

    func send(_ command: FridgeCommand) async -> CommandSender.Delivery {
        sent.append(command)
        return await withCheckedContinuation { waiting.append($0) }
    }

    /// Lets the oldest waiting command finish and gives the sender time to move on.
    func finish(_ delivery: CommandSender.Delivery = .confirmed) async {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().resume(returning: delivery)
        await settle()
    }

    /// Lets the sender's task run until it waits for the next `finish`.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func makeSender() -> CommandSender {
        CommandSender(send: { [self] in await send($0) })
    }
}

@MainActor
struct CommandSenderTests {
    @Test func aCoolerSwitchDropsWhatWaitsAndHidesTheLateAnswer() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        sender.setTarget(4)
        sender.setMode(.max)
        #expect(sender.pendingTarget == 4)

        sender.coolerChanged()
        #expect(sender.pendingTarget == nil)
        #expect(sender.pendingMode == nil)

        // The command that was on its way ends as a failure: it is not this cooler's to show.
        await gate.finish(.failed)
        await sender.settled()
        #expect(gate.sent == [.setTemperature(3)])
        #expect(sender.notice == nil)
        #expect(sender.pendingTarget == nil)
        #expect(!sender.isSending)

        // The next command works as usual.
        sender.setTarget(2)
        await gate.settle()
        await gate.finish()
        await sender.settled()
        #expect(gate.sent == [.setTemperature(3), .setTemperature(2)])
        #expect(sender.notice == nil)
    }

    @Test func targetIsClampedAndSent() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(-40)
        await gate.settle()
        await gate.finish()
        sender.setTarget(25)
        await gate.settle()
        await gate.finish()
        await sender.settled()

        #expect(gate.sent == [.setTemperature(-22), .setTemperature(10)])
    }

    @Test func requestedValueShowsUntilTheSendEnds() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(4)
        await gate.settle()
        #expect(sender.pendingTarget == 4)
        #expect(sender.isSending)

        await gate.finish()
        await sender.settled()
        #expect(sender.pendingTarget == nil)
        #expect(!sender.isSending)
        #expect(sender.notice == nil)
    }

    @Test func rapidTapsAreCoalescedAndEndOnTheLastValue() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        #expect(gate.sent == [.setTemperature(3)])

        // Three more taps while the first is on its way: only the last one is kept.
        sender.setTarget(4)
        sender.setTarget(5)
        sender.setTarget(6)
        #expect(sender.pendingTarget == 6)
        #expect(gate.sent == [.setTemperature(3)])

        await gate.finish()
        #expect(gate.sent == [.setTemperature(3), .setTemperature(6)])
        #expect(sender.pendingTarget == 6)

        await gate.finish()
        await sender.settled()
        #expect(gate.sent.count == 2)
        #expect(sender.pendingTarget == nil)
        #expect(sender.notice == nil)
    }

    @Test func tenQuickTapsCostAtMostTwoWrites() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        for value in 1...10 { sender.setTarget(value) }
        await gate.settle()
        while gate.inFlightCount > 0 { await gate.finish() }
        await sender.settled()

        #expect(gate.sent.count <= 2)
        #expect(gate.sent.last == .setTemperature(10))
    }

    @Test func failureDropsTheQueuedTapsAndShowsTheBoxsValue() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        sender.setTarget(4)
        sender.setTarget(5)
        await gate.finish(.failed)
        await sender.settled()

        #expect(gate.sent == [.setTemperature(3)])
        #expect(gate.inFlightCount == 0)
        #expect(sender.pendingTarget == nil)
        #expect(sender.notice == .failed)
        #expect(!sender.isSending)
    }

    @Test func differentCommandsRunInOrderEachWithItsLatestValue() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        sender.setMode(.max)
        sender.setProtection(.high)
        sender.setTarget(5)
        sender.setTarget(6)
        #expect(sender.pendingMode == .max)
        #expect(sender.pendingProtection == .high)

        await gate.finish()
        await gate.finish()
        await gate.finish()
        await gate.finish()
        await sender.settled()

        #expect(gate.sent == [
            .setTemperature(3), .setMode(.max, legacy: false), .setProtection(.high), .setTemperature(6),
        ])
        #expect(sender.pendingMode == nil)
        #expect(sender.pendingProtection == nil)
        #expect(sender.pendingTarget == nil)
    }

    @Test func aFinishedKindStopsShowingItsRequestedValueAtOnce() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setMode(.max)
        await gate.settle()
        sender.setTarget(5)
        await gate.finish()

        #expect(sender.pendingMode == nil)
        #expect(sender.pendingTarget == 5)
        await gate.finish()
        await sender.settled()
    }

    @Test func sideEffectIsReportedOnSuccess() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        await gate.finish(.init(result: .confirmed, sideEffect: .switchedToMax))
        await sender.settled()

        #expect(sender.notice == .switchedToMax)
    }

    @Test func sideEffectIsStillReportedWhenTheCommandFails() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        await gate.finish(.init(result: .failed, sideEffect: .switchedToMax))
        await sender.settled()

        #expect(sender.notice == .failedAfterSwitchToMax)
        #expect(sender.notice?.showsFailure == true)
        #expect(sender.notice?.showsSwitch == true)
    }

    @Test func aNewTapClearsAnOldNote() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        await gate.finish(.init(result: .confirmed, sideEffect: .switchedToMax))
        sender.setMode(.eco)
        await gate.settle()
        // A new tap clears the old note, so the switch is not claimed twice.
        await gate.finish(.failed)
        await sender.settled()

        #expect(sender.notice == .failed)
    }

    @Test func unsentRequestsAreDroppedButTheOneOnItsWayFinishes() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setTarget(3)
        await gate.settle()
        sender.setTarget(4)
        sender.setMode(.max)
        sender.cancelUnsent()
        await gate.finish()
        await sender.settled()

        #expect(gate.sent == [.setTemperature(3)])
        #expect(sender.pendingTarget == nil)
        #expect(sender.pendingMode == nil)
        #expect(!sender.isSending)
    }

    @Test func aNewerNoticeIsNotDismissedByAnOlderTimer() async {
        let gate = GatedSend()
        let sender = gate.makeSender()

        sender.setMode(.max)
        await gate.settle()
        await gate.finish(.failed)
        await sender.settled()
        let first = sender.noticeToken

        sender.setMode(.eco)
        await gate.settle()
        await gate.finish(.failed)
        await sender.settled()
        sender.dismissNotice(token: first)

        #expect(sender.notice == .failed)
        sender.dismissNotice(token: sender.noticeToken)
        #expect(sender.notice == nil)
    }

    @Test func tapsWithoutASendAreDroppedAsFailures() async {
        let sender = CommandSender()

        sender.setTarget(3)
        await sender.settled()

        #expect(sender.notice == .failed)
        #expect(sender.pendingTarget == nil)
    }
}
