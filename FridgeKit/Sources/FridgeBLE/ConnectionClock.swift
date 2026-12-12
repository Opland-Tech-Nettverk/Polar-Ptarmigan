import Foundation

/// A scheduled action that can be called off.
@MainActor
public protocol ScheduledAction: AnyObject {
    func cancel()
}

/// Time and timers for `FridgeConnection`, so tests can control them.
@MainActor
public protocol ConnectionClock: AnyObject {
    var now: Date { get }
    /// Runs `action` on the main actor after `seconds`, unless cancelled first.
    func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any ScheduledAction
}

/// The real clock: wall time and `Task.sleep`.
@MainActor
public final class SystemClock: ConnectionClock {
    public init() {}

    public var now: Date { Date() }

    public func schedule(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any ScheduledAction {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
        return TaskAction(task: task)
    }

    private final class TaskAction: ScheduledAction {
        private let task: Task<Void, Never>
        init(task: Task<Void, Never>) { self.task = task }
        func cancel() { task.cancel() }
    }
}
