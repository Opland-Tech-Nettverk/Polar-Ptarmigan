import ActivityKit
import Foundation

/// The part of ActivityKit the controller uses, so the controller does not depend on it.
@MainActor
protocol CoolingActivityHost: AnyObject {
    /// The system lets this app show Live Activities (the user has not switched them off).
    var isAvailable: Bool { get }
    /// Called when the user dismisses the activity or the system ends it.
    var onEndedBySystem: (@MainActor () -> Void)? { get set }

    /// The activity left over from an earlier run, if there is one. Any further ones are ended.
    func adoptExisting() -> (CoolingAttributes, CoolingAttributes.ContentState)?
    func request(_ attributes: CoolingAttributes, content: CoolingAttributes.ContentState) throws
    func update(_ content: CoolingAttributes.ContentState)
    func end(_ content: CoolingAttributes.ContentState, dismissal: CoolingDismissal)
}

/// ActivityKit's side: one activity at a time, with its calls kept in order.
@MainActor
final class ActivityKitHost: CoolingActivityHost {
    /// The system marks an activity as old this long after its last update.
    static let staleAfter: TimeInterval = 25 * 60

    var onEndedBySystem: (@MainActor () -> Void)?

    private var activity: Activity<CoolingAttributes>?
    private var tail: Task<Void, Never>?
    private var watcher: Task<Void, Never>?

    var isAvailable: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func adoptExisting() -> (CoolingAttributes, CoolingAttributes.ContentState)? {
        let running = Activity<CoolingAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        guard let first = running.first else { return nil }
        for extra in running.dropFirst() {
            let box = ActivityBox(activity: extra)
            Task { await box.activity.end(nil, dismissalPolicy: .immediate) }
        }
        activity = first
        watch(first)
        return (first.attributes, first.content.state)
    }

    func request(_ attributes: CoolingAttributes, content: CoolingAttributes.ContentState) throws {
        // A finished activity may still be waiting out its dismissal; never show two cards.
        for old in Activity<CoolingAttributes>.activities where old.id != activity?.id {
            let box = ActivityBox(activity: old)
            enqueue { await box.activity.end(nil, dismissalPolicy: .immediate) }
        }
        let started = try Activity.request(
            attributes: attributes,
            content: ActivityContent(state: content, staleDate: Self.staleDate(for: content)),
            pushType: nil
        )
        activity = started
        watch(started)
    }

    func update(_ content: CoolingAttributes.ContentState) {
        guard let activity else { return }
        let stale = Self.staleDate(for: content)
        let box = ActivityBox(activity: activity)
        enqueue { await box.activity.update(ActivityContent(state: content, staleDate: stale)) }
    }

    func end(_ content: CoolingAttributes.ContentState, dismissal: CoolingDismissal) {
        guard let activity else { return }
        // Let go of it now: a new activity may be requested before this one has finished ending.
        self.activity = nil
        watcher?.cancel()
        let box = ActivityBox(activity: activity)
        let dismissAt = Date().addingTimeInterval(TimeInterval(minutes(of: dismissal) * 60))
        enqueue {
            let policy: ActivityUIDismissalPolicy = dismissal == .immediate ? .immediate : .after(dismissAt)
            await box.activity.end(ActivityContent(state: content, staleDate: nil), dismissalPolicy: policy)
        }
    }

    // MARK: Private

    /// While the box is away the card goes stale at the moment the app would give up on it
    /// (the drop plus the limit): that is the one change of look that needs no app running, and
    /// the card then shows the contact as lost. Otherwise it goes stale a while after its last update.
    static func staleDate(for content: CoolingAttributes.ContentState, now: Date = Date()) -> Date {
        if let since = content.disconnectedSince {
            return since.addingTimeInterval(CoolingPlanner.linkLostAfter)
        }
        return now.addingTimeInterval(staleAfter)
    }

    private func minutes(of dismissal: CoolingDismissal) -> Int {
        if case .afterMinutes(let minutes) = dismissal { return minutes }
        return 0
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await work()
        }
    }

    private func watch(_ activity: Activity<CoolingAttributes>) {
        watcher?.cancel()
        let id = activity.id
        let box = ActivityBox(activity: activity)
        watcher = Task { @MainActor [weak self] in
            for await state in box.activity.activityStateUpdates {
                guard state == .ended || state == .dismissed else { continue }
                // An activity this app has already let go of ending is not news.
                if self?.activity?.id == id {
                    self?.activity = nil
                    self?.onEndedBySystem?()
                }
                return
            }
        }
    }
}

/// ActivityKit's `Activity` is not marked `Sendable`, but its methods are meant to be called
/// from any context, so this carries it into the tasks that update and end it.
private struct ActivityBox: @unchecked Sendable {
    let activity: Activity<CoolingAttributes>
}
