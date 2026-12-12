import FridgeBLE
import FridgeProtocol
import Testing
@testable import Ptarmigan

@MainActor
struct CommandSenderTests {
    /// Records what was sent and answers with `result`.
    @MainActor
    final class Recorder {
        var sent: [FridgeCommand] = []
        var result: SendResult = .confirmed
        var sideEffect: SideEffect?

        func makeSender() -> CommandSender {
            CommandSender(
                send: { [self] command in
                    sent.append(command)
                    return result
                },
                sideEffect: { [self] in sideEffect }
            )
        }
    }

    @Test func targetIsClampedAndSent() async {
        let recorder = Recorder()
        let sender = recorder.makeSender()

        await sender.setTarget(-40).value
        await sender.setTarget(25).value

        #expect(recorder.sent == [.setTemperature(-22), .setTemperature(10)])
    }

    @Test func requestedValueShowsUntilTheSendEnds() async {
        let recorder = Recorder()
        let sender = recorder.makeSender()

        let task = sender.setTarget(4)
        #expect(sender.pendingTarget == 4)
        #expect(sender.isSending)

        await task.value
        #expect(sender.pendingTarget == nil)
        #expect(!sender.isSending)
        #expect(sender.notice == nil)
    }

    @Test func failureShowsANoticeAndDropsTheRequestedValue() async {
        let recorder = Recorder()
        recorder.result = .failed
        let sender = recorder.makeSender()

        await sender.setProtection(.high).value

        #expect(sender.notice == .failed)
        #expect(sender.pendingProtection == nil)
    }

    @Test func sideEffectIsReported() async {
        let recorder = Recorder()
        recorder.sideEffect = .switchedToMax
        let sender = recorder.makeSender()

        await sender.setTarget(3).value

        #expect(sender.notice == .switchedToMax)
    }

    @Test func aNewerNoticeIsNotDismissedByAnOlderTimer() async {
        let recorder = Recorder()
        recorder.result = .failed
        let sender = recorder.makeSender()

        await sender.setMode(.max).value
        let first = sender.noticeToken
        await sender.setMode(.eco).value
        sender.dismissNotice(token: first)

        #expect(sender.notice == .failed)
        sender.dismissNotice(token: sender.noticeToken)
        #expect(sender.notice == nil)
    }
}
