import FridgeAlerts
import FridgeBLE
import FridgeProtocol
import Foundation
import Testing
@testable import Ptarmigan

// What the app does on top of the connection's list of coolers: names, the widget's snapshot, the
// Live Activity and the alert texts. The connection's own rules (migration, which cooler is
// picked, switching, forgetting, restoration) are tested in FridgeKit's tests.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func saved(_ name: String, id: UUID, nickname: String? = nil) -> SavedFridge {
    SavedFridge(id: id, mac: coolerMac(name), name: name, nickname: nickname)
}

// MARK: Names

struct CoolerNamingTests {
    @Test func theUsersNameIsShownAsItIs() {
        let one = saved(nameOne, id: idOne, nickname: "Cooler One")
        let two = saved(nameTwo, id: idTwo)
        #expect(CoolerNaming.displayName(of: one, among: [one]) == "Cooler One")
        #expect(CoolerNaming.displayName(of: one, among: [one, two]) == "Cooler One")
    }

    @Test func aCoolerWithoutANameGetsTheDefaultAndNoSuffixWhileItIsTheOnlyOne() {
        let one = saved(nameOne, id: idOne)
        let name = CoolerNaming.displayName(of: one, among: [one])
        #expect(!name.isEmpty)
        #expect(!name.contains("4E5F"))
    }

    @Test func coolersWithoutNamesAreToldApartByTheEndOfTheirAddress() {
        let one = saved(nameOne, id: idOne)
        let two = saved(nameTwo, id: idTwo)
        let first = CoolerNaming.displayName(of: one, among: [one, two])
        let second = CoolerNaming.displayName(of: two, among: [one, two])
        #expect(first.hasSuffix(" 4E5F"))
        #expect(second.hasSuffix(" 4B5A"))
        #expect(first != second)
    }

    @Test func theAdvertisedNameIsNeverShown() {
        let one = saved(nameOne, id: idOne)
        let two = saved(nameTwo, id: idTwo)
        for cooler in [one, two] {
            #expect(!CoolerNaming.displayName(of: cooler, among: [one, two]).contains("SZ_SNM"))
        }
    }

    @Test func aNameIsMentionedOnlyWhileSeveralCoolersAreSaved() {
        let one = saved(nameOne, id: idOne, nickname: "Cooler One")
        let two = saved(nameTwo, id: idTwo)
        #expect(CoolerNaming.mentionedName(of: one, among: [one]) == nil)
        #expect(CoolerNaming.mentionedName(of: one, among: [one, two]) == "Cooler One")
    }

    @Test func theMenuListsEveryCoolerAndMarksTheOneInUse() {
        let one = saved(nameOne, id: idOne, nickname: "Cooler One")
        let two = saved(nameTwo, id: idTwo, nickname: "Cooler Two")
        let list = CoolerChoice.list(of: [one, two], current: two)
        #expect(list.map(\.name) == ["Cooler One", "Cooler Two"])
        #expect(list.map(\.isCurrent) == [false, true])
        #expect(list.map(\.id) == [keyOne, keyTwo])
        #expect(CoolerChoice.list(of: [], current: nil).isEmpty)
    }

    @MainActor
    @Test func aRenameShowsUpEverywhereAtOnce() {
        let rig = CoolerRig()
        rig.add(nameTwo, id: idTwo)
        rig.connection.rename(rig.cooler(keyTwo), to: "Cooler Two")
        let current = rig.connection.savedFridge
        #expect(current.map { CoolerNaming.displayName(of: $0, among: rig.connection.savedFridges) } == "Cooler Two")
        #expect(CoolerNaming.mentionedName(in: rig.connection) == "Cooler Two")
    }
}

// MARK: Alert texts

struct AlertNamingTests {
    @Test func theTextsNameTheCoolerWhenTheyAreGivenOne() {
        for alert in [Alert.tooWarm(currentC: 9, targetC: 6), .targetReached(2), .connectionLost] {
            #expect(AlertCopy.text(for: alert, cooler: "Cooler Two").title.contains("Cooler Two"))
            #expect(!AlertCopy.text(for: alert).title.contains("Cooler Two"))
        }
    }

    @Test func theBodiesStayTheSame() {
        let alert = Alert.tooWarm(currentC: 9, targetC: 6)
        #expect(AlertCopy.text(for: alert, cooler: "Cooler Two").body == AlertCopy.text(for: alert).body)
    }
}

// MARK: The widget's snapshot

@MainActor
struct SnapshotCoolerTests {
    private func reading(_ current: Int, target: Int = 2) -> StatusReading {
        StatusReading(currentC: current, targetC: target, mode: "ECO")
    }

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func stored(_ action: SnapshotPublisherCore.Action) -> SharedSnapshot? {
        if case .write(let snapshot, _) = action { return snapshot }
        return nil
    }

    @Test func aSingleCoolerHasNoNameInTheSnapshot() {
        var core = SnapshotPublisherCore()
        let action = core.update(
            hasBox: true, connected: true, reading: reading(9), now: at(0),
            cooler: SnapshotCooler(key: keyOne, name: nil), savedKeys: [keyOne]
        )
        #expect(stored(action)?.name == nil)
        #expect(stored(action)?.coolerKey == keyOne)
    }

    @Test func theSnapshotCarriesTheNameWhileSeveralCoolersAreSaved() {
        var core = SnapshotPublisherCore()
        let action = core.update(
            hasBox: true, connected: true, reading: reading(9), now: at(0),
            cooler: SnapshotCooler(key: keyTwo, name: "Cooler Two"), savedKeys: [keyOne, keyTwo]
        )
        #expect(stored(action)?.name == "Cooler Two")
        #expect(stored(action)?.coolerKey == keyTwo)
        #expect(stored(action)?.currentC == 9)
    }

    @Test func aRenameReachesTheWidgetAtOnceAndKeepsTheValues() {
        var core = SnapshotPublisherCore()
        let one = SnapshotCooler(key: keyOne, name: "Cooler One")
        _ = core.update(
            hasBox: true, connected: true, reading: reading(9), now: at(0),
            cooler: one, savedKeys: [keyOne, keyTwo]
        )
        let renamed = SnapshotCooler(key: keyOne, name: "Back Seat")
        let action = core.update(
            hasBox: true, connected: true, reading: nil, now: at(5),
            cooler: renamed, savedKeys: [keyOne, keyTwo]
        )
        guard case .write(let snapshot, let reload) = action else {
            Issue.record("expected a write, got \(action)")
            return
        }
        #expect(snapshot.name == "Back Seat")
        #expect(snapshot.currentC == 9)
        #expect(snapshot.updated == at(0))
        #expect(reload == .now)
    }

    @Test func theValuesOfTheCoolerUsedBeforeStayUntilTheNewOneReports() {
        var core = SnapshotPublisherCore()
        let both: Set<String> = [keyOne, keyTwo]
        _ = core.update(
            hasBox: true, connected: true, reading: reading(9), now: at(0),
            cooler: SnapshotCooler(key: keyOne, name: "Cooler One"), savedKeys: both
        )
        // The second cooler is connected but has not said anything yet.
        let waiting = core.update(
            hasBox: true, connected: true, reading: nil, now: at(60),
            cooler: SnapshotCooler(key: keyTwo, name: "Cooler Two"), savedKeys: both
        )
        let kept = stored(waiting)
        #expect(kept?.name == "Cooler One")
        #expect(kept?.coolerKey == keyOne)
        #expect(kept?.currentC == 9)
        // The link that is up is not the one these values came over.
        #expect(kept?.connected == false)

        let reported = core.update(
            hasBox: true, connected: true, reading: reading(4, target: 1), now: at(90),
            cooler: SnapshotCooler(key: keyTwo, name: "Cooler Two"), savedKeys: both
        )
        #expect(stored(reported)?.name == "Cooler Two")
        #expect(stored(reported)?.coolerKey == keyTwo)
        #expect(stored(reported)?.currentC == 4)
        #expect(stored(reported)?.connected == true)
    }

    @Test func theValuesOfAForgottenCoolerAreCleared() {
        var core = SnapshotPublisherCore()
        _ = core.update(
            hasBox: true, connected: true, reading: reading(9), now: at(0),
            cooler: SnapshotCooler(key: keyOne, name: "Cooler One"), savedKeys: [keyOne, keyTwo]
        )
        let action = core.update(
            hasBox: true, connected: false, reading: nil, now: at(30),
            cooler: SnapshotCooler(key: keyTwo, name: nil), savedKeys: [keyTwo]
        )
        #expect(action == .clear)
        #expect(core.stored == nil)
    }

    @Test func aSnapshotFromAnOlderVersionTakesOnTheCoolerWithoutAFuss() {
        var core = SnapshotPublisherCore(
            stored: SharedSnapshot(currentC: 6, targetC: 2, mode: "ECO", updated: at(0), connected: true)
        )
        let action = core.update(
            hasBox: true, connected: true, reading: nil, now: at(10),
            cooler: SnapshotCooler(key: keyOne, name: nil), savedKeys: [keyOne]
        )
        // Nothing the user can see has changed.
        #expect(action == .none || stored(action)?.currentC == 6)
        #expect(core.stored?.coolerKey == keyOne)
    }

    @Test func theNameSurvivesTheJsonRoundTripAndOldSnapshotsHaveNone() throws {
        let original = SharedSnapshot(
            currentC: 7, targetC: 2, mode: "ECO", updated: t0, connected: true,
            coolerKey: keyOne, name: "Cooler One"
        )
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(SharedSnapshot.self, from: data) == original)

        let json = #"{"currentC":9,"targetC":4,"updated":\#(t0.timeIntervalSinceReferenceDate)}"#
        let old = try JSONDecoder().decode(SharedSnapshot.self, from: Data(json.utf8))
        #expect(old.name == nil)
        #expect(old.coolerKey == nil)
    }

    @Test func aNewNameOrACoolerWithAnotherNameIsPutOutAtOnce() {
        let before = SharedSnapshot(
            currentC: 7, targetC: 2, mode: "ECO", updated: t0, connected: true, coolerKey: keyOne, name: "Cooler One"
        )
        var after = before
        after.name = "Cooler Two"
        let decision = SnapshotPolicy.decide(
            previous: before, next: after, lastWrite: t0, lastReload: t0, now: t0.addingTimeInterval(1)
        )
        #expect(decision == .init(write: true, reload: .now))
    }

    @Test func thePublisherWritesTheNameOfTheCoolerThatIsConnected() async {
        let rig = CoolerRig()
        rig.add(nameTwo, id: idTwo)
        rig.connection.rename(rig.cooler(keyTwo), to: "Cooler Two")
        rig.central.becomeReady(idTwo)

        let suite = "ptarmigan-snapshot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SnapshotStore(defaults: defaults)
        let publisher = SnapshotPublisher(
            connection: rig.connection, store: store, now: { rig.clock.now }, reloadWidgets: {}
        )
        publisher.start()
        rig.central.deliver(statusFrame(current: 9, target: 4), id: idTwo)
        await settle()

        #expect(store.read()?.name == "Cooler Two")
        #expect(store.read()?.coolerKey == keyTwo)
        #expect(store.read()?.currentC == 9)

        // Back to the first cooler by hand, which has no name of its own: it gets the default
        // with the end of its address, and the widget shows the last one that was connected.
        rig.connection.switchTo(rig.cooler(keyOne))
        rig.central.becomeReady(idOne)
        rig.central.deliver(statusFrame(current: 5, target: 3), id: idOne)
        await settle()
        #expect(store.read()?.coolerKey == keyOne)
        #expect(store.read()?.name?.hasSuffix(" 4E5F") == true)
        #expect(store.read()?.currentC == 5)
    }
}

// MARK: The Live Activity

@MainActor
private final class FakeActivityHost: CoolingActivityHost {
    var isAvailable = true
    var onEndedBySystem: (@MainActor () -> Void)?
    private(set) var requested: [CoolingAttributes] = []
    private(set) var ended: [CoolingDismissal] = []

    func adoptExisting() -> (CoolingAttributes, CoolingAttributes.ContentState)? { nil }

    func request(_ attributes: CoolingAttributes, content: CoolingAttributes.ContentState) throws {
        requested.append(attributes)
    }

    func update(_ content: CoolingAttributes.ContentState) {}

    func end(_ content: CoolingAttributes.ContentState, dismissal: CoolingDismissal) {
        ended.append(dismissal)
    }
}

@MainActor
struct LiveActivityCoolerTests {
    /// A rig with the first cooler connected and cooling down, and a controller following it.
    private func start(
        nameTheFirst: String? = nil, addSecond: Bool = true
    ) async -> (CoolerRig, LiveActivityController, FakeActivityHost)? {
        let rig = CoolerRig()
        if addSecond {
            rig.add(nameTwo, id: idTwo)
            rig.central.becomeReady(idTwo)
            rig.connection.switchTo(rig.cooler(keyOne))
            rig.central.becomeReady(idOne)
        }
        if let nameTheFirst { rig.connection.rename(rig.cooler(keyOne), to: nameTheFirst) }
        rig.central.deliver(statusFrame(current: 12, target: 2), id: idOne)

        let suite = "ptarmigan-live-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let host = FakeActivityHost()
        let clock = rig.clock
        let controller = LiveActivityController(
            connection: rig.connection, defaults: defaults, host: host,
            now: { clock.now }, isForeground: { true }
        )
        controller.start()
        await settle()
        controller.userChangedSetting()
        guard host.requested.count == 1 else {
            Issue.record("the activity did not start")
            defaults.removePersistentDomain(forName: suite)
            return nil
        }
        defaults.removePersistentDomain(forName: suite)
        return (rig, controller, host)
    }

    @Test func theCardNamesTheCoolerWhileSeveralAreSaved() async {
        guard let (_, _, host) = await start(nameTheFirst: "Cooler One") else { return }
        #expect(host.requested.first?.coolerName == "Cooler One")
    }

    @Test func aSingleCoolerNeedsNoNameOnTheCard() async {
        guard let (_, _, host) = await start(addSecond: false) else { return }
        #expect(host.requested.first?.coolerName == nil)
    }

    @Test func switchingByHandEndsTheCardOfTheCoolerBefore() async {
        guard let (rig, controller, host) = await start(nameTheFirst: "Cooler One") else { return }
        defer { withExtendedLifetime(controller) {} }
        #expect(host.ended.isEmpty)

        rig.connection.switchTo(rig.cooler(keyTwo))
        await settle()
        #expect(host.ended == [.immediate])

        // The cooler now in use starts no card of its own until the user changes something.
        rig.central.becomeReady(idTwo)
        rig.central.deliver(statusFrame(current: 12, target: 2), id: idTwo)
        await settle()
        #expect(host.requested.count == 1)
        #expect(host.ended == [.immediate])
    }

    @Test func forgettingTheCoolerInUseEndsItsCardToo() async {
        guard let (rig, controller, host) = await start(nameTheFirst: "Cooler One") else { return }
        defer { withExtendedLifetime(controller) {} }
        rig.connection.forget(rig.cooler(keyOne))
        await settle()
        #expect(host.ended == [.immediate])
    }

    @Test func forgettingTheOtherCoolerLeavesTheCardAlone() async {
        guard let (rig, controller, host) = await start(nameTheFirst: "Cooler One") else { return }
        defer { withExtendedLifetime(controller) {} }
        rig.connection.forget(rig.cooler(keyTwo))
        await settle()
        #expect(host.ended.isEmpty)
    }

    @Test func renamingTheCoolerLeavesTheCardAlone() async {
        guard let (rig, controller, host) = await start(nameTheFirst: "Cooler One") else { return }
        defer { withExtendedLifetime(controller) {} }
        rig.connection.rename(rig.cooler(keyOne), to: "Back Seat")
        await settle()
        #expect(host.ended.isEmpty)
    }
}
