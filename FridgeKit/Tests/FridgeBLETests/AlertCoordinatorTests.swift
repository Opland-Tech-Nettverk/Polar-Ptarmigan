import Foundation
import Testing
import FridgeAlerts
import FridgeBLE
import FridgeProtocol

// Drives a real `FridgeConnection` through the fake radio from ConnectionTests.swift and
// checks what reaches a fake notification center. Names, addresses and temperatures are
// synthetic.

private let fridgeName = "SZ_SNM0A1B2C3D4E5F"
private let fridgeHex = "0A1B2C3D4E5F"
private let secondName = "SZ_SNM0F1E2D3C4B5A"
private let fridgeID = UUID(uuidString: "6E0C2A51-3B7D-4F1A-9C2E-0A1B2C3D4E5F")!
private let otherID = UUID(uuidString: "0F9E8D7C-6B5A-4932-8170-FEDCBA987654")!
private let fridgeKey = fridgeHex
private let otherKey = "0F1E2D3C4B5A"
private let lostID = Notifier.identifier(for: .connectionLost, cooler: fridgeKey)
private let plainLostID = Notifier.identifier(for: .connectionLost)
private let otherLostID = Notifier.identifier(for: .connectionLost, cooler: otherKey)

private func statusFrame(current: Int, target: Int) -> [UInt8] {
    var bytes: [UInt8] = [
        0x68, 0x09, 0x02, 0x00, UInt8(bitPattern: Int8(current)), 0x00,
        0x01, UInt8(bitPattern: Int8(target)), 0x00, 0x00, 0x03,
    ]
    bytes.append(bytes.reduce(0, &+))
    bytes.append(0x16)
    return bytes
}

// MARK: Test doubles

@MainActor
private final class FakeNotificationCenter: NotificationCenterProviding {
    var status: NotificationAuthorization = .allowed
    var isAppActive = true
    var promptAnswer = true
    /// Keeps the permission prompt open until `answerPrompt`.
    var holdPrompt = false
    private(set) var promptCount = 0
    private var open: CheckedContinuation<Bool, Never>?

    /// Scheduled and not delivered yet, by identifier (a new request replaces the old).
    private(set) var pending: [String: LocalNotification] = [:]
    private(set) var delivered: [LocalNotification] = []

    func authorization() async -> NotificationAuthorization { status }

    func requestAuthorization() async -> Bool {
        promptCount += 1
        let answer: Bool
        if holdPrompt {
            answer = await withCheckedContinuation { open = $0 }
        } else {
            answer = promptAnswer
        }
        status = answer ? .allowed : .denied
        return answer
    }

    func answerPrompt(_ allow: Bool) {
        open?.resume(returning: allow)
        open = nil
    }

    func add(_ notification: LocalNotification) async throws {
        if notification.delay == nil {
            pending[notification.identifier] = nil
            delivered.append(notification)
        } else {
            pending[notification.identifier] = notification
        }
    }

    func removeDelivered(identifiers: [String]) {
        delivered.removeAll { identifiers.contains($0.identifier) }
    }

    func removePending(identifiers: [String]) {
        for id in identifiers { pending[id] = nil }
    }

    /// The system delivers everything that was scheduled.
    func deliverDue() {
        delivered.append(contentsOf: pending.values)
        pending = [:]
    }

    func delivered(_ kind: AlertKind) -> [LocalNotification] {
        let base = Notifier.identifier(for: kind)
        return delivered.filter { $0.identifier == base || $0.identifier.hasPrefix(base + ".") }
    }
}

/// A moment `seconds` after the start of the manual clock.
private func later(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000 + seconds)
}

private func words(_ alert: Alert) -> AlertText {
    AlertText(title: "\(alert.kind)", body: "\(alert)")
}

@MainActor
private final class Harness {
    let central = FakeCentral()
    let clock = ManualClock()
    let center: FakeNotificationCenter
    let suite: String
    let defaults: UserDefaults
    let connection: FridgeConnection
    let notifier: Notifier
    let coordinator: AlertCoordinator
    private let ownsSuite: Bool

    /// - Parameters:
    ///   - suite: reuse another harness's storage, to simulate a relaunch.
    ///   - namedAlerts: the title of an alert ends with the nickname of the cooler in use at the
    ///     moment the notification is made, as the app does.
    init(suite: String? = nil, namedAlerts: Bool = false, center: FakeNotificationCenter? = nil) {
        self.center = center ?? FakeNotificationCenter()
        self.suite = suite ?? "ptarmigan-alert-tests-\(UUID().uuidString)"
        ownsSuite = suite == nil
        defaults = UserDefaults(suiteName: self.suite)!
        let connection = FridgeConnection(central: central, defaults: defaults, clock: clock)
        self.connection = connection
        let clock = self.clock
        let text: @MainActor (Alert) -> AlertText = { alert in
            guard namedAlerts else { return words(alert) }
            return AlertText(title: "\(alert.kind) \(connection.savedFridge?.nickname ?? "")", body: "\(alert)")
        }
        notifier = Notifier(center: self.center, text: text, now: { clock.now })
        coordinator = AlertCoordinator(connection: connection, notifier: notifier, defaults: defaults, clock: clock)
        coordinator.start()
    }

    deinit {
        if ownsSuite { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    /// Powers on, picks the synthetic box and brings the link up. Does not wait.
    func connect() {
        central.setState(.poweredOn)
        central.known.insert(fridgeID)
        connection.startScan()
        central.advertise(fridgeName)
        connection.choose(connection.discovered[0])
        central.becomeReady()
    }

    /// The box reports a status, and answers a read on this link with it from then on, as a
    /// real box does: the connection reads the status of a link that has been quiet for a while.
    func send(current: Int, target: Int) {
        central.readAnswer = statusFrame(current: current, target: target)
        central.deliver(statusFrame(current: current, target: target))
    }

    /// Lets observation callbacks and queued notification work run.
    func settle() async {
        for _ in 0..<3 {
            for _ in 0..<50 { await Task.yield() }
            await notifier.waitUntilIdle()
        }
    }

    /// Moves time forward in small steps, letting everything settle after each.
    func advance(_ seconds: TimeInterval) async {
        var left = seconds
        while left > 0 {
            let step = min(10, left)
            clock.advance(by: step)
            left -= step
            await settle()
        }
    }
}

// MARK: Forgetting and swapping the box

@MainActor
struct AlertCoordinatorTests {
    @Test func forgettingTheBoxIsNotALostConnection() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.connection.forget()
        await h.settle()
        #expect(h.connection.state == .idle)
        #expect(h.center.pending.isEmpty)
        await h.advance(600)
        #expect(h.center.pending.isEmpty)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func forgettingAfterADropWithdrawsTheScheduledNotification() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 300)

        h.connection.forget()
        await h.settle()
        #expect(h.center.pending.isEmpty)
        await h.advance(600)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func choosingAnotherBoxIsNotALostConnection() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.connection.startScan()
        h.central.advertise(secondName, id: otherID)
        guard let second = h.connection.discovered.first(where: { $0.id == otherID }) else {
            Issue.record("the second box was not discovered")
            return
        }
        h.connection.choose(second)
        await h.settle()
        #expect(h.center.pending.isEmpty)
        await h.advance(600)
        #expect(h.center.pending.isEmpty)
        #expect(h.center.delivered.isEmpty)
    }

    /// Saves a second cooler next to the connected one and connects to it, as the user does
    /// from the connect screen. Returns it.
    private func addSecondCooler(_ h: Harness) -> SavedFridge? {
        h.central.known.insert(otherID)
        h.connection.startScan()
        h.central.advertise(secondName, id: otherID)
        guard let found = h.connection.discovered.first(where: { $0.id == otherID }) else {
            Issue.record("the second cooler was not discovered")
            return nil
        }
        h.connection.choose(found)
        h.central.becomeReady(otherID)
        return h.connection.savedFridge
    }

    @Test func switchingByHandIsNotALostConnection() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        guard addSecondCooler(h) != nil else { return }
        h.central.deliver(statusFrame(current: 6, target: 4), id: otherID)
        await h.settle()

        // Back to the first cooler by hand, while the second one was cooling.
        h.connection.switchTo(h.connection.savedFridges[0])
        await h.settle()
        #expect(h.center.pending.isEmpty)
        await h.advance(900)
        #expect(h.center.pending.isEmpty)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func switchingByHandAfterADropWithdrawsTheScheduledNotification() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 300)

        guard addSecondCooler(h) != nil else { return }
        await h.settle()
        #expect(h.center.pending.isEmpty)
        await h.advance(900)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func switchingByHandStartsTheAlertEngineOver() async {
        let h = Harness()
        h.connect()
        h.send(current: 9, target: 6)
        await h.settle()
        await h.advance(300)

        guard addSecondCooler(h) != nil else { return }
        h.central.deliver(statusFrame(current: 9, target: 6), id: otherID)
        h.central.readAnswer = statusFrame(current: 9, target: 6)
        await h.settle()
        // The five minutes the first cooler was warm do not count for the second one.
        await h.advance(400)
        #expect(h.center.delivered(.tooWarm).isEmpty)
        await h.advance(240)
        #expect(h.center.delivered(.tooWarm).count == 1)
    }

    @Test func theCoolerInUseIsWatchedAfterASwitch() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        guard addSecondCooler(h) != nil else { return }
        h.central.deliver(statusFrame(current: 6, target: 4), id: otherID)
        await h.settle()

        // The second cooler was cooling and is lost: that is reported, once.
        h.central.disconnect(otherID)
        await h.settle()
        #expect(h.center.pending[otherLostID]?.delay == 300)
        #expect(h.center.pending[lostID] == nil)
        await h.advance(310)
        h.center.deliverDue()
        #expect(h.center.delivered(.connectionLost).count == 1)
    }

    // MARK: Automatic switch after a drop

    /// Two saved coolers, "Cooler One" used last and "Cooler Two" next, in a fresh launch where the
    /// system knows both and the radio is on. Cooler One is connected and cooling. The first
    /// harness owns the stored list and has to stay alive.
    private func launchWithTwo() async -> (owner: Harness, h: Harness)? {
        let seed = Harness()
        seed.connect()
        seed.connection.rename(seed.connection.savedFridges[0], to: "Cooler One")
        seed.clock.advance(by: 1)
        guard addSecondCooler(seed) != nil else { return nil }
        seed.connection.rename(seed.connection.savedFridges[1], to: "Cooler Two")
        seed.clock.advance(by: 1)
        seed.connection.switchTo(seed.connection.savedFridges[0])
        seed.central.becomeReady(fridgeID)

        let h = Harness(suite: seed.suite, namedAlerts: true)
        h.central.known = [fridgeID, otherID]
        h.central.setState(.poweredOn)
        h.central.becomeReady(fridgeID)
        h.send(current: 6, target: 4)
        await h.settle()
        guard h.connection.savedFridge?.nickname == "Cooler One", h.connection.state == .connected else {
            Issue.record("the launch did not connect to the cooler used last")
            return nil
        }
        return (seed, h)
    }

    @Test func aCoolerLostWhileCoolingStillAlertsWhenAnotherTakesOver() async {
        guard let (owner, h) = await launchWithTwo() else { return }
        h.central.disconnect(fridgeID)
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 300)

        // The other cooler is nearby and takes over on its own.
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(otherID)
        await h.settle()
        #expect(h.connection.savedFridge?.nickname == "Cooler Two")
        #expect(!h.connection.lastSwitchWasDeliberate)
        #expect(h.center.pending[lostID] != nil)

        await h.advance(300)
        h.center.deliverDue()
        let alerts = h.center.delivered(.connectionLost)
        #expect(alerts.count == 1)
        // The words are for the cooler that was lost, not the one now in use.
        #expect(alerts.first?.title == "connectionLost Cooler One")
        withExtendedLifetime(owner) {}
    }

    /// The first cooler dropped while cooling and the second one took over on its own.
    private func afterTakeover() async -> (owner: Harness, h: Harness)? {
        guard let (owner, h) = await launchWithTwo() else { return nil }
        h.central.disconnect(fridgeID)
        await h.settle()
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(otherID)
        await h.settle()
        guard h.connection.savedFridge?.nickname == "Cooler Two", h.center.pending[lostID] != nil else {
            Issue.record("the takeover did not leave the first cooler's alert pending")
            return nil
        }
        return (owner, h)
    }

    @Test func aBlipOfTheNewCoolerLeavesTheLostCoolersAlertAlone() async {
        guard let (owner, h) = await afterTakeover() else { return }
        h.send(current: 6, target: 4)  // not on the second cooler's id: nothing known about it
        h.central.disconnect(otherID)
        await h.settle()
        await h.advance(30)
        h.central.becomeReady(otherID)
        await h.settle()
        #expect(h.center.pending[lostID] != nil)

        await h.advance(300)
        h.center.deliverDue()
        let alerts = h.center.delivered(.connectionLost)
        #expect(alerts.map(\.title) == ["connectionLost Cooler One"])
        withExtendedLifetime(owner) {}
    }

    @Test func bothCoolersAlertEachWithItsOwnNameWhenTheSecondOneIsLostToo() async {
        guard let (owner, h) = await afterTakeover() else { return }
        h.central.deliver(statusFrame(current: 6, target: 4), id: otherID)
        await h.settle()
        await h.advance(60)
        h.central.disconnect(otherID)
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 300)
        #expect(h.center.pending[otherLostID]?.delay == 300)

        await h.advance(310)
        h.center.deliverDue()
        let titles = h.center.delivered(.connectionLost).map(\.title).sorted()
        #expect(titles == ["connectionLost Cooler One", "connectionLost Cooler Two"])
        withExtendedLifetime(owner) {}
    }

    @Test func theSecondCoolersOwnReturnLeavesTheFirstOnesAlert() async {
        guard let (owner, h) = await afterTakeover() else { return }
        h.central.deliver(statusFrame(current: 6, target: 4), id: otherID)
        await h.settle()
        h.central.disconnect(otherID)
        await h.settle()
        h.central.becomeReady(otherID)
        await h.settle()
        #expect(h.center.pending[otherLostID] == nil)
        #expect(h.center.pending[lostID] != nil)
        withExtendedLifetime(owner) {}
    }

    @Test func aRelaunchKeepsTheLostCoolersAlert() async {
        guard let (owner, h) = await afterTakeover() else { return }
        // The pending notification is remembered in the stored settings.
        let stored = h.defaults.dictionary(forKey: AlertCoordinator.lostKey) as? [String: Double]
        #expect(stored?.keys.contains(fridgeKey) == true)

        // The system starts the app again (state restoration); the second cooler connects.
        let again = Harness(suite: h.suite, namedAlerts: true, center: h.center)
        again.central.known = [fridgeID, otherID]
        again.central.setState(.poweredOn)
        again.central.becomeReady(otherID)
        await again.settle()
        #expect(again.connection.savedFridge?.nickname == "Cooler Two")
        #expect(again.center.pending[lostID] != nil)

        await again.advance(305)
        again.center.deliverDue()
        #expect(again.center.delivered(.connectionLost).map(\.title) == ["connectionLost Cooler One"])
        withExtendedLifetime((owner, h)) {}
    }

    @Test func aRelaunchWhereTheLostCoolerIsBackWithdrawsItsAlert() async {
        guard let (owner, h) = await afterTakeover() else { return }
        let again = Harness(suite: h.suite, namedAlerts: true, center: h.center)
        again.central.known = [fridgeID]
        again.central.setState(.poweredOn)
        again.central.becomeReady(fridgeID)
        await again.settle()
        #expect(again.center.pending.isEmpty)
        let stored = again.defaults.dictionary(forKey: AlertCoordinator.lostKey) as? [String: Double]
        #expect(stored?.isEmpty == true)
        withExtendedLifetime((owner, h)) {}
    }

    @Test func aForgottenCoolersAlertIsWithdrawnAtTheNextLaunch() async {
        guard let (owner, h) = await afterTakeover() else { return }
        h.connection.forget(h.connection.savedFridges[0])
        await h.settle()
        #expect(h.center.pending.isEmpty)
        let stored = h.defaults.dictionary(forKey: AlertCoordinator.lostKey) as? [String: Double]
        #expect(stored?.isEmpty == true)
        withExtendedLifetime(owner) {}
    }

    @Test func aLostCoolerThatAnswersAgainWithinFiveMinutesGivesNoAlert() async {
        guard let (owner, h) = await launchWithTwo() else { return }
        h.central.disconnect(fridgeID)
        await h.settle()
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(otherID)
        await h.settle()
        #expect(h.center.pending[lostID] != nil)

        await h.advance(120)
        h.central.becomeReady(fridgeID)
        await h.settle()
        #expect(h.center.pending.isEmpty)
        await h.advance(600)
        h.center.deliverDue()
        #expect(h.center.delivered.isEmpty)
        withExtendedLifetime(owner) {}
    }

    @Test func aLostCoolerThatTakesOverAgainGivesNoAlert() async {
        guard let (owner, h) = await launchWithTwo() else { return }
        h.central.disconnect(fridgeID)
        await h.settle()
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(otherID)
        await h.settle()
        // The second one drops too, and the first is back before either has been missed for long.
        h.central.disconnect(otherID)
        await h.settle()
        h.central.becomeReady(fridgeID)
        await h.settle()
        #expect(h.connection.savedFridge?.nickname == "Cooler One")
        #expect(h.center.pending.isEmpty)
        await h.advance(900)
        h.center.deliverDue()
        #expect(h.center.delivered.isEmpty)
        withExtendedLifetime(owner) {}
    }

    @Test func aSwitchByHandAfterADropGivesNoAlertEvenWhenTheCoolerWasCooling() async {
        guard let (owner, h) = await launchWithTwo() else { return }
        h.central.disconnect(fridgeID)
        await h.settle()
        #expect(h.center.pending[lostID] != nil)

        h.connection.switchTo(h.connection.savedFridges[1])
        h.central.becomeReady(otherID)
        await h.settle()
        #expect(h.connection.lastSwitchWasDeliberate)
        #expect(h.center.pending.isEmpty)
        await h.advance(900)
        h.center.deliverDue()
        #expect(h.center.delivered.isEmpty)
        withExtendedLifetime(owner) {}
    }

    @Test func forgettingTheLostCoolerAfterTheTakeoverWithdrawsItsAlert() async {
        guard let (owner, h) = await launchWithTwo() else { return }
        h.central.disconnect(fridgeID)
        await h.settle()
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(otherID)
        await h.settle()
        #expect(h.center.pending[lostID] != nil)

        h.connection.forget(h.connection.savedFridges[0])
        await h.settle()
        #expect(h.center.pending.isEmpty)
        withExtendedLifetime(owner) {}
    }

    @Test func aCoolerThatHeldItsTemperatureLeavesNothingBehindWhenAnotherTakesOver() async {
        guard let (owner, h) = await launchWithTwo() else { return }
        h.send(current: 4, target: 4)
        await h.settle()
        h.central.disconnect(fridgeID)
        await h.settle()
        #expect(h.center.pending.isEmpty)
        h.clock.advance(by: FridgeConnection.fallbackDelay)
        h.central.becomeReady(otherID)
        await h.settle()
        await h.advance(900)
        h.center.deliverDue()
        #expect(h.center.delivered.isEmpty)
        withExtendedLifetime(owner) {}
    }

    @Test func aNewBoxStartsWithoutTheOldBoxsState() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.connection.forget()
        await h.settle()
        // Back to a box that drops before it has said anything: no cooling status to go on.
        h.connect()
        await h.settle()
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending.isEmpty)
    }

    // MARK: Connection lost

    @Test func aSteadyCoolingBoxCountsAsCoolingUntilTheLinkDrops() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        // Four steady minutes with the link up: the box sends nothing new on its own and answers
        // the connection's status reads with the same values.
        await h.advance(240)
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 300)
    }

    @Test func aBoxThatHeldItsTemperatureIsNotReported() async {
        let h = Harness()
        h.connect()
        h.send(current: 4, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending.isEmpty)
    }

    @Test func comingBackCancelsTheScheduledNotification() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending[lostID] != nil)

        await h.advance(120)
        h.central.becomeReady()
        await h.settle()
        #expect(h.center.pending.isEmpty)
        await h.advance(600)
        #expect(h.center.delivered(.connectionLost).isEmpty)
    }

    @Test func theInAppAlertDoesNotDoubleTheScheduledOne() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()

        // Gone for just over five minutes. The system delivers its notification on time;
        // the app's own tick then raises the same alert a moment later.
        await h.advance(301)
        h.center.deliverDue()
        await h.advance(60)
        #expect(h.center.delivered(.connectionLost).count == 1)
    }

    @Test func aNotificationLeftByAnEarlierRunIsWithdrawnWhenTheBoxIsConnected() async throws {
        let h = Harness()
        // An earlier run of the app scheduled it; this run has not seen the drop.
        try await h.center.add(LocalNotification(identifier: lostID, title: "t", body: "b", delay: 300))
        #expect(h.center.pending[lostID] != nil)
        h.connect()
        await h.settle()
        #expect(h.center.pending.isEmpty)
    }

    @Test func aNotificationLeftByAnEarlierRunIsWithdrawnAtStartWhenAlreadyConnected() async throws {
        let h = Harness()
        h.connect()
        await h.settle()
        try await h.center.add(LocalNotification(identifier: lostID, title: "t", body: "b", delay: 300))

        // A second coordinator, as after a relaunch with the link already up.
        let again = AlertCoordinator(
            connection: h.connection, notifier: h.notifier, defaults: h.defaults, clock: h.clock
        )
        again.start()
        await h.settle()
        #expect(h.center.pending.isEmpty)
    }

    @Test func theKeylessNotificationOfAnOlderBuildIsWithdrawnAtStartEvenWhenNotConnected() async throws {
        let h = Harness()
        // Saved earlier, but the radio is off and nothing is connected after the relaunch.
        try await h.center.add(LocalNotification(identifier: plainLostID, title: "t", body: "b", delay: 300))
        #expect(h.connection.state != .connected)

        let again = AlertCoordinator(
            connection: h.connection, notifier: h.notifier, defaults: h.defaults, clock: h.clock
        )
        again.start()
        await h.settle()
        #expect(h.center.pending[plainLostID] == nil)
    }

    @Test func aDeliveredNotificationIsRemovedWhenTheBoxIsBack() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        await h.advance(301)
        h.center.deliverDue()
        #expect(h.center.delivered(.connectionLost).count == 1)

        h.central.becomeReady()
        await h.settle()
        #expect(h.center.delivered(.connectionLost).isEmpty)
    }

    @Test func aStatusMinutesOldOnTheSameLinkStillCountsAsCooling() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        // The phone is locked in a pocket: no tick runs, no new status arrives, and the box
        // drives out of range four minutes later.
        h.clock.skip(by: 240)
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 300)
    }

    @Test func aStatusFromAnEarlierLinkDoesNotCountAsCooling() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        h.central.becomeReady()
        await h.settle()
        h.clock.skip(by: 240)
        // The new link never brought a status.
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending.isEmpty)
    }

    @Test func permissionIsAskedForWhenAlertsAreOnAndNothingWasDecided() async {
        let h = Harness()
        h.center.status = .notDetermined
        #expect(await h.coordinator.requestAuthorizationIfWanted())
        #expect(h.center.promptCount == 1)
        // Asking again does not prompt again: the answer is known.
        #expect(await h.coordinator.requestAuthorizationIfWanted())
        #expect(h.center.promptCount == 1)
    }

    @Test func permissionIsNotAskedForWhenEveryAlertIsOff() async {
        let h = Harness()
        h.center.status = .notDetermined
        h.coordinator.enabled = []
        #expect(!(await h.coordinator.requestAuthorizationIfWanted()))
        #expect(h.center.promptCount == 0)
    }

    @Test func permissionIsNotAskedForInTheBackgroundOrAfterADenial() async {
        let h = Harness()
        h.center.status = .notDetermined
        h.center.isAppActive = false
        #expect(!(await h.coordinator.requestAuthorizationIfWanted()))
        #expect(h.center.promptCount == 0)

        h.center.isAppActive = true
        h.center.status = .denied
        #expect(!(await h.coordinator.requestAuthorizationIfWanted()))
        #expect(h.center.promptCount == 0)
    }

    @Test func turningBluetoothOffIsNotALostConnection() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.setState(.poweredOff)
        await h.settle()
        #expect(h.connection.state == .bluetoothOff)
        #expect(h.center.pending.isEmpty)
        await h.advance(600)
        #expect(h.center.pending.isEmpty)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func turningBluetoothOffAfterADropWithdrawsTheNotification() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending[lostID] != nil)

        h.central.setState(.poweredOff)
        await h.settle()
        #expect(h.center.pending.isEmpty)
        await h.advance(600)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func aTooWarmStretchRestartsAfterBluetoothWasOffForMoreThanFiveMinutes() async {
        let h = Harness()
        h.connect()
        h.send(current: 9, target: 6)
        await h.settle()
        await h.advance(300)
        h.central.setState(.poweredOff)
        await h.settle()
        await h.advance(600)
        h.central.setState(.poweredOn)
        h.central.becomeReady()
        h.send(current: 9, target: 6)
        await h.settle()
        // The five minutes before the gap do not count: nothing is known about the gap.
        #expect(h.center.delivered(.tooWarm).isEmpty)
        await h.advance(540)
        #expect(h.center.delivered(.tooWarm).isEmpty)
        await h.advance(90)
        #expect(h.center.delivered(.tooWarm).count == 1)
    }

    @Test func aTooWarmStretchSurvivesBluetoothBeingOffForAShortWhile() async {
        let h = Harness()
        h.connect()
        h.send(current: 9, target: 6)
        await h.settle()
        await h.advance(300)
        h.central.setState(.poweredOff)
        await h.settle()
        await h.advance(120)
        h.central.setState(.poweredOn)
        h.central.becomeReady()
        h.send(current: 9, target: 6)
        await h.settle()
        await h.advance(240)
        #expect(h.center.delivered(.tooWarm).count == 1)
    }

    @Test func aTooWarmStretchRestartsAfterPermissionWasRevokedForMoreThanFiveMinutes() async {
        let h = Harness()
        h.connect()
        h.send(current: 9, target: 6)
        await h.settle()
        await h.advance(300)
        h.central.setState(.unauthorized)
        await h.settle()
        await h.advance(600)
        h.central.setState(.poweredOn)
        h.central.becomeReady()
        h.send(current: 9, target: 6)
        await h.settle()
        #expect(h.center.delivered(.tooWarm).isEmpty)
        await h.advance(630)
        #expect(h.center.delivered(.tooWarm).count == 1)
    }

    @Test func aRestartOfBluetoothCountsAsADrop() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.setState(.resetting)
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 300)
        h.central.setState(.poweredOn)
        h.central.becomeReady()
        await h.settle()
        #expect(h.center.pending.isEmpty)
    }

    @Test func revokedPermissionIsNotALostConnection() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.setState(.unauthorized)
        await h.settle()
        #expect(h.connection.state == .unauthorized)
        await h.advance(600)
        #expect(h.center.pending.isEmpty)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func aDropWhileTheAlertIsOffSchedulesNothingUntilItIsTurnedOn() async {
        let h = Harness()
        h.coordinator.enabled.remove(.connectionLost)
        h.connect()
        h.send(current: 6, target: 4)
        await h.settle()
        h.central.disconnect()
        await h.settle()
        #expect(h.center.pending.isEmpty)

        await h.advance(100)
        h.coordinator.enabled.insert(.connectionLost)
        await h.settle()
        #expect(h.center.pending[lostID]?.delay == 200)

        h.coordinator.enabled.remove(.connectionLost)
        await h.settle()
        #expect(h.center.pending.isEmpty)
    }

    // MARK: Statuses

    @Test func identicalStatusesAreStillSeen() async {
        let h = Harness()
        h.connect()
        h.send(current: 9, target: 6)
        await h.settle()
        // The same status again and again, as a steady box sends it.
        for _ in 0..<4 {
            await h.advance(150)
            h.send(current: 9, target: 6)
            await h.settle()
        }
        #expect(h.center.delivered(.tooWarm).count == 1)
        await h.advance(900)
        #expect(h.center.delivered(.tooWarm).count == 1)
    }

    @Test func aStatusInTheSameTurnAsTheConnectionIsTaken() async {
        let h = Harness()
        h.connect()
        // No settling between the link coming up and the status.
        h.send(current: 9, target: 6)
        await h.settle()
        // The clock starts with the status, not with the first tick after it.
        await h.advance(600)
        #expect(h.center.delivered(.tooWarm).count == 1)
    }

    @Test func targetReachedAfterACoolingChangeOnly() async {
        let h = Harness()
        h.connect()
        h.send(current: 6, target: 6)
        await h.settle()
        h.send(current: 7, target: 2)
        await h.settle()
        #expect(h.center.delivered.isEmpty)
        h.send(current: 2, target: 2)
        await h.settle()
        #expect(h.center.delivered(.targetReached).count == 1)

        // Raising the target above the temperature is not a request to cool.
        h.send(current: 2, target: 8)
        await h.settle()
        h.send(current: 8, target: 8)
        await h.settle()
        #expect(h.center.delivered(.targetReached).count == 1)
    }

    @Test func noPermissionPromptWhileTheAppIsInTheBackground() async {
        let h = Harness()
        h.center.status = .notDetermined
        h.center.isAppActive = false
        h.connect()
        h.send(current: 6, target: 6)
        await h.settle()
        h.send(current: 7, target: 2)
        await h.settle()
        h.send(current: 2, target: 2)
        await h.settle()
        #expect(h.center.promptCount == 0)
        #expect(h.center.delivered.isEmpty)
    }

    @Test func theEnabledKindsAreSavedAndLoaded() async {
        let h = Harness()
        #expect(h.coordinator.enabled == Set(AlertKind.allCases))
        h.coordinator.enabled = [.tooWarm, .connectionLost]
        #expect(h.defaults.stringArray(forKey: AlertCoordinator.enabledKey) == ["tooWarm", "connectionLost"])

        let again = AlertCoordinator(
            connection: h.connection, notifier: h.notifier, defaults: h.defaults, clock: h.clock
        )
        #expect(again.enabled == [.tooWarm, .connectionLost])
    }
}

// MARK: Notifier

@MainActor
struct NotifierTests {
    private func make() -> (FakeNotificationCenter, Notifier) {
        let center = FakeNotificationCenter()
        return (center, Notifier(center: center, text: words, now: { later(0) }))
    }

    private func yieldUntil(_ condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { await Task.yield() }
    }

    @Test func aCancelIsNotOvertakenByAScheduleWaitingForPermission() async {
        let (center, notifier) = make()
        center.status = .notDetermined
        center.holdPrompt = true
        notifier.scheduleConnectionLost(at: later(300))
        notifier.cancelConnectionLost()
        await yieldUntil { center.promptCount == 1 }
        center.answerPrompt(true)
        await notifier.waitUntilIdle()
        #expect(center.pending.isEmpty)
    }

    @Test func aLaterScheduleSurvivesAnEarlierCancel() async {
        let (center, notifier) = make()
        notifier.scheduleConnectionLost(at: later(100))
        notifier.cancelConnectionLost()
        notifier.scheduleConnectionLost(at: later(200))
        await notifier.waitUntilIdle()
        #expect(center.pending[plainLostID]?.delay == 200)
    }

    @Test func aDenialIsNotRemembered() async {
        let (center, notifier) = make()
        center.status = .denied
        notifier.post(.targetReached(3))
        await notifier.waitUntilIdle()
        #expect(center.delivered.isEmpty)

        // The user allows notifications in Settings while the app runs.
        center.status = .allowed
        notifier.post(.targetReached(3))
        await notifier.waitUntilIdle()
        #expect(center.delivered.count == 1)

        // And takes the permission away again.
        center.status = .denied
        notifier.post(.targetReached(2))
        await notifier.waitUntilIdle()
        #expect(center.delivered.count == 1)
    }

    @Test func theAuthorizationIsReadFromTheCenterEveryTime() async {
        let (center, notifier) = make()
        center.status = .notDetermined
        #expect(await notifier.authorization() == .notDetermined)
        center.status = .denied
        #expect(await notifier.authorization() == .denied)
        center.status = .allowed
        #expect(await notifier.authorization() == .allowed)
        // Asking for the state never shows the prompt.
        #expect(center.promptCount == 0)
    }

    @Test func asksOnlyWhileTheAppIsActive() async {
        let (center, notifier) = make()
        center.status = .notDetermined
        center.isAppActive = false
        notifier.post(.targetReached(3))
        await notifier.waitUntilIdle()
        #expect(center.promptCount == 0)
        #expect(center.delivered.isEmpty)

        center.isAppActive = true
        notifier.post(.targetReached(3))
        await notifier.waitUntilIdle()
        #expect(center.promptCount == 1)
        #expect(center.delivered.count == 1)
    }

    @Test func concurrentRequestsShareOnePrompt() async {
        let (center, notifier) = make()
        center.status = .notDetermined
        center.holdPrompt = true
        async let first = notifier.requestAuthorizationIfNeeded()
        async let second = notifier.requestAuthorizationIfNeeded()
        await yieldUntil { center.promptCount >= 1 }
        for _ in 0..<50 { await Task.yield() }
        center.answerPrompt(true)
        #expect(await first)
        #expect(await second)
        #expect(center.promptCount == 1)
    }

    @Test func aScheduledConnectionLostReplacesNothingElse() async {
        let (center, notifier) = make()
        notifier.post(.targetReached(3))
        notifier.scheduleConnectionLost(at: later(300))
        await notifier.waitUntilIdle()
        #expect(center.delivered(.targetReached).count == 1)
        #expect(center.pending[plainLostID] != nil)
        // The immediate alert is the same one the system will deliver, so it is not repeated.
        notifier.post(.connectionLost)
        await notifier.waitUntilIdle()
        #expect(center.delivered(.connectionLost).isEmpty)
    }

    @Test func connectionLostIsPostedImmediatelyWhenNothingIsScheduled() async {
        let (center, notifier) = make()
        notifier.post(.connectionLost)
        await notifier.waitUntilIdle()
        #expect(center.delivered(.connectionLost).count == 1)
    }

    @Test func aScheduleThatWaitedForPermissionStillFiresOnTime() async {
        let center = FakeNotificationCenter()
        let clock = ManualClock()
        let notifier = Notifier(center: center, text: words, now: { clock.now })
        center.status = .notDetermined
        center.holdPrompt = true
        notifier.scheduleConnectionLost(at: clock.now.addingTimeInterval(300))
        await yieldUntil { center.promptCount == 1 }
        // The prompt stays open for 100 seconds.
        clock.skip(by: 100)
        center.answerPrompt(true)
        await notifier.waitUntilIdle()
        #expect(center.pending[plainLostID]?.delay == 200)
    }

    @Test func aDeadlineThatHasPassedIsDeliveredAtOnce() async {
        let center = FakeNotificationCenter()
        let clock = ManualClock()
        let notifier = Notifier(center: center, text: words, now: { clock.now })
        notifier.scheduleConnectionLost(at: clock.now.addingTimeInterval(-10))
        await notifier.waitUntilIdle()
        #expect(center.pending.isEmpty)
        #expect(center.delivered(.connectionLost).count == 1)
        // And the in-app alert for the same drop does not repeat it.
        notifier.post(.connectionLost)
        await notifier.waitUntilIdle()
        #expect(center.delivered(.connectionLost).count == 1)
    }
}
