import Foundation
import FridgeProtocol
import Observation

public enum ConnectionState: Equatable, Sendable {
    case bluetoothOff
    case unauthorized
    /// No box chosen and no scan running.
    case idle
    case scanning
    case connecting
    /// Connecting did not finish within `FridgeConnection.connectTimeout`. Either
    /// another app holds the box's only connection, or the box is off or out of
    /// range; the two cannot be told apart. Attempts continue in the background.
    case busy
    case connected
    /// The link dropped at `since`; a new connection attempt is pending.
    case disconnected(since: Date)
}

/// Whether writing to the box is known to work.
public enum ControlState: Equatable, Sendable {
    /// Nothing has been confirmed yet.
    case unverified
    /// A write was confirmed by a status showing the new value.
    case verified
    /// The box is shown read-only; `FridgeConnection.readOnlyReason` says why.
    case readOnly
}

/// Why `control` is `.readOnly`.
public enum ReadOnlyReason: Equatable, Sendable {
    /// Writes were sent and no status ever showed the change.
    case unconfirmed
    /// The box has no writable command characteristic.
    case noCommandCharacteristic
}

/// Something a send changed besides what was asked for.
public enum SideEffect: Equatable, Sendable {
    /// Older firmware only takes a new temperature in MAX, so the box was switched
    /// from ECO to MAX first. It stays in MAX even if the temperature change then
    /// fails. (Suggested UI text: «Byttet til MAX for å kunne endre temperatur».)
    case switchedToMax
}

public enum SendResult: Equatable, Sendable {
    case confirmed
    case failed
}

/// What a send did, for callers that need more than `SendResult` (the control test).
public struct SendReport: Equatable, Sendable {
    public enum Failure: Equatable, Sendable {
        /// No link, or no saved box.
        case notConnected
        /// Not sent: a control test is running and this send is not part of it.
        case blocked
        /// Not sent: this firmware's status cannot show the change.
        case notShownByStatus
        case noCommandCharacteristic
        /// The link dropped while waiting.
        case linkLost
        /// Every write went out and no status showed the change in time.
        case unconfirmed
    }

    public let result: SendResult
    /// At least one write went out. A confirmed send that wrote nothing (the status
    /// already showed the value) proves nothing about control.
    public let wrote: Bool
    public let failure: Failure?
}

public struct DiscoveredFridge: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let mac: MacAddress

    public init(id: UUID, name: String, rssi: Int, mac: MacAddress) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.mac = mac
    }
}

/// A cooler the user has saved, as stored in the App Group.
public struct SavedFridge: Equatable, Sendable {
    /// The longest name a user can give a cooler.
    public static let maxNicknameLength = 24

    /// The identifier CoreBluetooth gave the cooler on this phone. It can change; `mac` does not.
    public let id: UUID
    public let mac: MacAddress
    /// The name the cooler advertises (`SZ_SNM…`).
    public let name: String
    /// The name the user chose, or `nil` while the cooler has none.
    public internal(set) var nickname: String?
    /// When the app was last connected to it, or `nil` if it never was.
    public internal(set) var lastUsed: Date?
    /// Control of this cooler was confirmed by a status that showed a change.
    public internal(set) var isControlVerified: Bool

    public init(
        id: UUID, mac: MacAddress, name: String,
        nickname: String? = nil, lastUsed: Date? = nil, isControlVerified: Bool = false
    ) {
        self.id = id
        self.mac = mac
        self.name = name
        self.nickname = nickname
        self.lastUsed = lastUsed
        self.isControlVerified = isControlVerified
    }

    /// Twelve upper-case hex digits: the same cooler has the same key whatever its identifier is.
    public var key: String { Self.key(for: mac) }

    public static func key(for mac: MacAddress) -> String {
        let digits = Array("0123456789ABCDEF")
        return String(mac.bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    /// A nickname as it is kept: trimmed and shortened, or `nil` when nothing is left.
    public static func cleanedNickname(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNicknameLength))
    }
}

/// How a `SavedFridge` is written to the defaults.
private struct StoredFridge: Codable {
    var id: UUID
    var mac: String
    var name: String
    var nickname: String?
    var lastUsed: Date?
    var verified: Bool

    init(_ fridge: SavedFridge) {
        id = fridge.id
        mac = fridge.key
        name = fridge.name
        nickname = fridge.nickname
        lastUsed = fridge.lastUsed
        verified = fridge.isControlVerified
    }

    var fridge: SavedFridge? {
        guard let address = MacAddress(advertisedName: MacAddress.namePrefix + mac) else { return nil }
        return SavedFridge(
            id: id, mac: address, name: name,
            nickname: nickname, lastUsed: lastUsed, isControlVerified: verified
        )
    }
}

/// One entry in the diagnostics log: a frame sent or received, bytes that were
/// rejected, or an event.
public struct LogEntry: Equatable, Sendable {
    public enum Direction: Equatable, Sendable {
        case incoming
        case outgoing
        /// Not a frame: a connection event or an error. `bytes` is empty.
        case event
    }

    public let time: Date
    public let direction: Direction
    public let bytes: [UInt8]
    /// `nil` for a valid frame. Otherwise says what happened, for example
    /// `"rejected"` for incoming bytes that were not a valid frame.
    public let note: String?

    public init(time: Date, direction: Direction, bytes: [UInt8], note: String? = nil) {
        self.time = time
        self.direction = direction
        self.bytes = bytes
        self.note = note
    }
}

/// Finds, connects to and talks to the saved coolers, one at a time, and keeps the link up.
///
/// The user can save several coolers. The app connects to whichever one it finds nearby (the
/// one used last if several are), and a cooler the user picks by hand is kept until the user
/// picks another, or the cooler has been out of reach for `pinReleaseDelay`. `savedFridge` is
/// the cooler in use: the one that is connected, or the one that is tried first.
@MainActor
@Observable
public final class FridgeConnection {
    /// After this long without a finished connection the state becomes `.busy`.
    public nonisolated static let connectTimeout: TimeInterval = 10
    /// How long a write waits for a status that shows the change.
    public nonisolated static let confirmTimeout: TimeInterval = 5
    /// Writes per command: the first try and one retry.
    public nonisolated static let attemptsPerCommand = 2
    /// Delay before a failed connection attempt is started again; doubles on each
    /// further failure, up to `maxRetryDelay`.
    public nonisolated static let retryDelay: TimeInterval = 2
    public nonisolated static let maxRetryDelay: TimeInterval = 30
    /// With several coolers saved, the one used last is tried first; the others are tried
    /// after this long if it has not answered.
    public nonisolated static let fallbackDelay: TimeInterval = 3
    /// A cooler picked by hand that stays out of reach this long is let go, so the others
    /// are tried too.
    public nonisolated static let pinReleaseDelay: TimeInterval = 60
    /// Status read interval when notifications cannot be turned on.
    public nonisolated static let pollInterval: TimeInterval = 15
    public nonisolated static let logLimit = 200
    /// While a write waits and notifications are down, the status is read this often.
    public nonisolated static let waitPollInterval: TimeInterval = 2
    /// A connected link that has carried no frame for this long is checked with a status read.
    /// How often the box notifies on its own is not documented, and a box that holds its
    /// temperature may stay quiet, so the check is a read and not a reconnect: three missed
    /// polls (`pollInterval`) of silence.
    public nonisolated static let silenceLimit: TimeInterval = 45
    /// Each time a quiet link is dropped and opened again and still nothing comes, the watchdog
    /// waits twice as long before the next check, up to this. A frame starts it over at
    /// `silenceLimit`.
    public nonisolated static let maxSilenceLimit: TimeInterval = 180
    /// How long a check read may go unanswered before the link is dropped and opened again.
    public nonisolated static let checkTimeout: TimeInterval = 5
    /// In the background a failed attempt is always tried again at once: no timer runs while the
    /// app is suspended, and only an open connection request can wake it. Each of the first this
    /// many failures in a row is logged; after that one request is simply kept open.
    public nonisolated static let backgroundImmediateRetries = 5
    /// A failure this soon after its connection request counts as instant: the request never
    /// waited for the cooler, so asking again at once would only spin.
    public nonisolated static let instantFailureWindow: TimeInterval = 2
    /// After this many instant failures in a row in the background, no more requests are made
    /// until the app is opened. The cooler only advertises its name, not a service, so iOS cannot
    /// look for it in the background (a background scan needs a service to filter on).
    public nonisolated static let instantFailureLimit = 5
    /// Info.plist key that holds the App Group identifier.
    public nonisolated static let appGroupInfoKey = "PtarmiganAppGroup"

    enum Key {
        /// The saved coolers, as JSON. `.readOnly` is never stored.
        static let list = "coolers.list"
        // The single cooler of earlier versions. Moved into the list at launch, then removed.
        static let id = "fridge.id"
        static let mac = "fridge.mac"
        static let name = "fridge.name"
        static let verifiedMac = "fridge.verifiedMac"
    }

    public private(set) var state: ConnectionState = .idle
    public private(set) var status: FridgeStatus?
    /// When `status` arrived. It stays with the status while the link is down, so the app can
    /// say how old the numbers on screen are; `nil` whenever `status` is.
    public private(set) var statusReceivedAt: Date?
    public private(set) var control: ControlState = .unverified
    public private(set) var readOnlyReason: ReadOnlyReason?
    /// Set by the latest `send` when it changed something else as well; cleared by the next `send`.
    public private(set) var lastSideEffect: SideEffect?
    public private(set) var discovered: [DiscoveredFridge] = []
    public private(set) var log: [LogEntry] = []
    /// Every saved cooler, in the order they were added.
    public private(set) var savedFridges: [SavedFridge] = []
    /// The address key of the cooler in use. `nil` only while no cooler is saved.
    private var currentKey: String?
    /// The change of the cooler in use that came last was the user's own (a pick, adding a
    /// cooler, or forgetting the one in use) and not the app taking up whichever cooler answered.
    public private(set) var lastSwitchWasDeliberate = false
    /// Counts the times a cooler that dropped, and was then replaced by another one on its own,
    /// answered again while the other one was connected. `lastReturnedKey` says which.
    public private(set) var returnCount = 0
    public private(set) var lastReturnedKey: String?
    /// The cooler in use: the connected one, or the one tried first. `nil` while none is saved.
    public var savedFridge: SavedFridge? {
        guard let currentKey else { return nil }
        return savedFridges.first { $0.key == currentKey }
    }
    /// Counts every log entry ever recorded; with `log.count` it gives each entry a stable number.
    public private(set) var logTotal = 0
    /// Increases each time the link comes up.
    public private(set) var linkGeneration = 0
    /// Increases with every status frame received.
    public private(set) var statusSequence = 0
    /// A status frame has arrived on the current link, so `status` is not left over from an earlier one.
    public private(set) var hasFreshStatus = false
    /// Notifications could not be turned on; the status is only read now and then.
    public private(set) var isPollingStatus = false
    /// A control test holds the box: other sends are refused until it ends.
    public private(set) var isControlTestRunning = false
    /// Tells one control test from the next: a test that was interrupted by a switch must not end
    /// the hold of the test that came after it.
    @ObservationIgnored private var controlTestToken = 0

    /// Connecting failed at once again and again in the background, so the app stopped asking
    /// and waits until it is opened. Cleared when a link comes up.
    public private(set) var isBackgroundReconnectPaused = false

    /// Whether the app runs in the background now. The app sets this; it decides how a failed
    /// attempt is retried and whether received frames are logged with their spacing.
    @ObservationIgnored public var isInBackground: @MainActor () -> Bool = { false }

    private let central: any BLECentral
    private let defaults: UserDefaults
    private let clock: any ConnectionClock
    private let proxy = DelegateProxy()

    /// The peripherals a connection is pending or open for.
    @ObservationIgnored private var attempts: Set<UUID> = []
    /// The peripheral whose characteristics are ready.
    @ObservationIgnored private var connected: UUID?
    /// The cooler the user picked by hand, by address key. It is kept until the user picks
    /// another or it has been out of reach for `pinReleaseDelay`.
    /// By design this is kept in memory only: after a relaunch the connection goes back to "nearest,
    /// last used first". A pick that connected is the last used one anyway, so it usually comes back;
    /// a pick that never connected is dropped, as it would be after `pinReleaseDelay`.
    @ObservationIgnored private var pinnedKey: String?
    /// A cooler that dropped and was replaced by another one on its own. Its connection attempt
    /// stays open while the other one is connected, so that it is noticed if it comes back.
    @ObservationIgnored private var watchedKey: String?
    /// The user asked for a scan (the connect screen).
    @ObservationIgnored private var userScan = false
    /// Scanning because saved coolers could not be retrieved by identifier: the address keys
    /// still to be found.
    @ObservationIgnored private var scanningFor: Set<String> = []
    @ObservationIgnored private var connectTimer: (any ScheduledAction)?
    @ObservationIgnored private var retryTimers: [UUID: any ScheduledAction] = [:]
    @ObservationIgnored private var fallbackTimer: (any ScheduledAction)?
    @ObservationIgnored private var pinTimer: (any ScheduledAction)?
    @ObservationIgnored private var pollTimer: (any ScheduledAction)?
    @ObservationIgnored private var waitPollTimer: (any ScheduledAction)?
    /// Looks for a connected link that has gone quiet (`silenceLimit`).
    @ObservationIgnored private var watchdogTimer: (any ScheduledAction)?
    /// Runs while a check read waits for its answer (`checkTimeout`).
    @ObservationIgnored private var checkTimer: (any ScheduledAction)?
    /// When the current link last carried a valid frame (or came up).
    @ObservationIgnored private var lastHeard: Date?
    /// Counts valid frames received, so a check can tell whether anything came since it began.
    @ObservationIgnored private var heardCount = 0
    /// A link the app dropped on purpose because it went quiet; its drop opens it again at once.
    @ObservationIgnored private var recycling: UUID?
    /// Opens the dropped link again if the system never reports the drop.
    @ObservationIgnored private var recycleTimer: (any ScheduledAction)?
    /// Links dropped and opened again in a row with no frame in between, for the watchdog's backoff.
    @ObservationIgnored private var recyclesInARow = 0
    /// When the previous frame arrived on the current link, for the background log lines.
    @ObservationIgnored private var lastFrameAt: Date?
    /// When each peripheral's latest connection request was made.
    @ObservationIgnored private var connectRequestedAt: [UUID: Date] = [:]
    /// Instant failures in a row in the background, per peripheral.
    @ObservationIgnored private var instantFailures: [UUID: Int] = [:]
    /// Failed attempts since the last successful connection, per peripheral, for the retry backoff.
    @ObservationIgnored private var failureCounts: [UUID: Int] = [:]
    /// Restored peripherals that are not saved coolers; cancelled once the radio is on.
    @ObservationIgnored private var restoredToCancel: [UUID] = []
    @ObservationIgnored private var readAssembler = LoggingAssembler()
    @ObservationIgnored private var notifyAssembler = LoggingAssembler()
    /// The last v1 status used the older mode codes (0 = MAX, 1 = ECO).
    @ObservationIgnored private var legacyModeCodes = false
    @ObservationIgnored private var pending: PendingConfirmation?
    @ObservationIgnored private var sendQueue: Task<Void, Never>?

    private struct PendingConfirmation {
        let command: FridgeCommand
        let continuation: CheckedContinuation<Bool, Never>
        let timer: any ScheduledAction
    }

    public init(central: any BLECentral, defaults: UserDefaults, clock: any ConnectionClock) {
        self.central = central
        self.defaults = defaults
        self.clock = clock
        let saved = Self.loadFridges(from: defaults)
        self.savedFridges = saved
        let first = Self.preferred(in: saved)
        self.currentKey = first?.key
        if first?.isControlVerified == true { self.control = .verified }
        proxy.connection = self
        central.delegate = proxy
        apply(central.state)
    }

    #if canImport(CoreBluetooth)
    /// The app's connection: CoreBluetooth with state restoration, stored in the App Group.
    ///
    /// Create exactly one, early at app launch, and keep it for the life of the
    /// process. Never create one in the widget extension: a second central manager
    /// with the same restore identifier breaks state restoration.
    public convenience init() {
        self.init(central: CoreBluetoothCentral(), defaults: Self.appGroupDefaults(), clock: SystemClock())
    }
    #endif

    /// The App Group suite named in the bundle's Info.plist, if there is one.
    public nonisolated static func appGroupSuiteName(in bundle: Bundle) -> String? {
        guard let suite = bundle.object(forInfoDictionaryKey: appGroupInfoKey) as? String, !suite.isEmpty else {
            return nil
        }
        return suite
    }

    /// The App Group defaults. Falls back to the standard defaults, which the widget
    /// cannot read, when the bundle names no App Group (a debug build stops there).
    public nonisolated static func appGroupDefaults(bundle: Bundle = .main) -> UserDefaults {
        guard let suite = appGroupSuiteName(in: bundle), let defaults = UserDefaults(suiteName: suite) else {
            assertionFailure("Info.plist has no \(appGroupInfoKey); the widget will not see the saved box")
            return .standard
        }
        return defaults
    }

    // MARK: Public API

    /// Looks for boxes nearby; results appear in `discovered`.
    public func startScan() {
        userScan = true
        discovered = []
        guard central.state == .poweredOn else { return }
        central.startScan()
        if savedFridges.isEmpty { state = .scanning }
    }

    /// Ends a scan started by `startScan`. A scan for the saved coolers keeps running.
    public func stopScan() {
        guard userScan else { return }
        userScan = false
        if scanningFor.isEmpty { central.stopScan() }
        if state == .scanning { state = .idle }
    }

    /// Saves `fridge` (a new cooler, or one already saved) as a cooler the user picked by
    /// hand, and connects to it. The picked cooler is kept until the user picks another.
    public func choose(_ fridge: DiscoveredFridge) {
        interruptControlTest()
        releaseAll(except: fridge.id)
        stopScanning()
        resetLink()
        let key = SavedFridge.key(for: fridge.mac)
        if let index = savedFridges.firstIndex(where: { $0.key == key }) {
            // The same address keeps its name and what is known about its control.
            let old = savedFridges[index]
            savedFridges[index] = SavedFridge(
                id: fridge.id, mac: fridge.mac, name: fridge.name,
                nickname: old.nickname, lastUsed: old.lastUsed, isControlVerified: old.isControlVerified
            )
        } else {
            savedFridges.append(SavedFridge(id: fridge.id, mac: fridge.mac, name: fridge.name))
        }
        persist()
        pinnedKey = key
        makeCurrent(key, deliberate: true)
        beginConnecting()
    }

    /// Picks a saved cooler by hand and connects to it. Ends the link to the one in use. The
    /// choice is kept until the user picks another, or this cooler has been out of reach for
    /// `pinReleaseDelay`.
    public func switchTo(_ fridge: SavedFridge) {
        guard let cooler = savedFridges.first(where: { $0.key == fridge.key }) else { return }
        pinnedKey = cooler.key
        if currentKey == cooler.key {
            // Already the one in use: only the choice is new.
            if connected == nil { restartPinTimer() }
            return
        }
        interruptControlTest()
        releaseAll(except: cooler.id)
        endReconnectScan()
        resetLink()
        makeCurrent(cooler.key, deliberate: true)
        beginConnecting()
    }

    /// What `rename` did.
    public enum RenameResult: Equatable, Sendable {
        case renamed
        /// The name was empty: the cooler has no name of its own again.
        case cleared
        /// Nothing to change.
        case unchanged
        /// Another saved cooler already has this name (the comparison ignores case).
        case nameTaken
        case unknownCooler
    }

    /// Gives a saved cooler a name of the user's choice. An empty name takes it away again.
    /// Two coolers never have the same name.
    @discardableResult
    public func rename(_ fridge: SavedFridge, to nickname: String) -> RenameResult {
        guard let index = savedFridges.firstIndex(where: { $0.key == fridge.key }) else { return .unknownCooler }
        let cleaned = SavedFridge.cleanedNickname(nickname)
        guard savedFridges[index].nickname != cleaned else { return .unchanged }
        if let cleaned {
            let taken = savedFridges.contains { other in
                other.key != fridge.key && other.nickname?.lowercased() == cleaned.lowercased()
            }
            if taken { return .nameTaken }
        }
        savedFridges[index].nickname = cleaned
        persist()
        return cleaned == nil ? .cleared : .renamed
    }

    /// Disconnects and forgets the cooler in use. The others stay saved.
    public func forget() {
        guard let current = savedFridge else { return }
        forget(current)
    }

    /// Forgets one saved cooler. If it is the one in use, the link ends and the connection
    /// goes on with another saved cooler, if there is one.
    public func forget(_ fridge: SavedFridge) {
        guard let index = savedFridges.firstIndex(where: { $0.key == fridge.key }) else { return }
        let removed = savedFridges[index]
        if pinnedKey == removed.key { pinnedKey = nil }
        guard removed.key == currentKey else {
            central.cancelConnection(removed.id)
            attempts.remove(removed.id)
            retryTimers.removeValue(forKey: removed.id)?.cancel()
            failureCounts[removed.id] = nil
            scanningFor.remove(removed.key)
            if watchedKey == removed.key { watchedKey = nil }
            savedFridges.remove(at: index)
            persist()
            if scanningFor.isEmpty { endReconnectScan() }
            return
        }

        interruptControlTest()
        stopScanning()
        releaseAll(except: nil)
        resetLink()
        savedFridges.remove(at: index)
        persist()
        status = nil
        statusReceivedAt = nil
        hasFreshStatus = false
        control = .unverified
        readOnlyReason = nil
        lastSideEffect = nil
        legacyModeCodes = false
        discovered = []
        pinnedKey = nil
        if let next = Self.preferred(in: savedFridges) {
            makeCurrent(next.key, deliberate: true)
        } else {
            currentKey = nil
        }
        apply(central.state)
    }

    /// Sends one command and waits until a status shows it took effect.
    ///
    /// Commands run one at a time. A command whose value the status already shows
    /// returns `.confirmed` without writing. Otherwise each write waits up to
    /// `confirmTimeout` and is retried once. The first confirmed write sets
    /// `control` to `.verified`; a failure before any confirmation sets it to
    /// `.readOnly`. Mode commands use the mode codes the box reports, whatever
    /// `legacy` the caller passed.
    public func send(_ command: FridgeCommand) async -> SendResult {
        await sendReporting(command).result
    }

    /// Like `send`, and says whether anything was written and why a send failed.
    ///
    /// `asControlTest` is for the control test only: while it holds the box
    /// (`beginControlTest`), every other send is refused.
    ///
    /// `onlyOn` is for the control test too: the cooler (address key) and link generation the test
    /// started on. If either has changed by the time the send runs, nothing is written.
    public func sendReporting(
        _ command: FridgeCommand, asControlTest: Bool = false, onlyOn link: (key: String, generation: Int)? = nil
    ) async -> SendReport {
        let previous = sendQueue
        let task = Task {
            await previous?.value
            return await self.perform(command, asControlTest: asControlTest, onlyOn: link)
        }
        sendQueue = Task { _ = await task.value }
        return await task.value
    }

    /// Takes the box for a control test. `false` when another test already holds it.
    /// Returns a token for `endControlTest`, or `nil` when another test already holds the box.
    func beginControlTest() -> Int? {
        guard !isControlTestRunning else { return nil }
        isControlTestRunning = true
        controlTestToken += 1
        return controlTestToken
    }

    /// Lets the box go. Does nothing if the test it belongs to was interrupted already.
    func endControlTest(_ token: Int) {
        guard token == controlTestToken else { return }
        isControlTestRunning = false
    }

    /// A deliberate switch or forget ends the hold at once, so the cooler the user switched to is
    /// not blocked. The test itself notices the change and stops without writing.
    private func interruptControlTest() {
        guard isControlTestRunning else { return }
        isControlTestRunning = false
        controlTestToken += 1
    }

    /// Reads the status again now, if connected.
    public func refreshStatus() {
        guard state == .connected, let connected else { return }
        central.readStatus(connected)
    }

    /// Call when the app comes to the foreground.
    ///
    /// While the app was suspended the system may have kept the link up with nothing arriving on
    /// it, and the timers that would have noticed did not run. So the status is read at once,
    /// and if nothing answers within `checkTimeout` the link is dropped and opened again, which
    /// reads the status and turns notifications on afresh. A reconnect that is waiting out a
    /// retry delay is started now instead.
    public func appDidBecomeActive() {
        guard central.state == .poweredOn else { return }
        if state == .connected, let connected {
            check(connected, note: "app is active again; reading the status")
        } else {
            resumePausedReconnects()
            retryNow()
        }
    }

    /// Waits `seconds` on the connection's clock.
    public func pause(for seconds: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            _ = clock.schedule(after: seconds) { continuation.resume() }
        }
    }

    /// Marks control as verified when a write that was first reported as not confirmed
    /// turned out to have worked: the latest status, received on this link, shows the
    /// change. Returns whether it did.
    func confirmLate(_ command: FridgeCommand) -> Bool {
        guard hasFreshStatus, let status, Self.confirms(normalized(command), status) else { return false }
        record(.event, [], note: "change confirmed late by a later status")
        markVerified()
        return true
    }

    // MARK: Sending

    private enum Outcome {
        case confirmed
        case unconfirmed
        case linkLost
    }

    private func perform(
        _ requested: FridgeCommand, asControlTest: Bool, onlyOn link: (key: String, generation: Int)?
    ) async -> SendReport {
        lastSideEffect = nil
        func report(_ failure: SendReport.Failure, wrote: Bool = false) -> SendReport {
            SendReport(result: .failed, wrote: wrote, failure: failure)
        }
        if let link, currentKey != link.key || linkGeneration != link.generation {
            record(.event, [], note: "not sent: the cooler or the link changed since the test began")
            return report(.linkLost)
        }
        if isControlTestRunning, !asControlTest {
            record(.event, [], note: "not sent: a control test is running")
            return report(.blocked)
        }
        guard state == .connected, let peripheral = connected, let mac = savedFridge?.mac else {
            return report(.notConnected)
        }
        let command = normalized(requested)
        // The cooler this send is for. The send finishes on a later turn, and the user may
        // have switched by then: what it proved belongs to this cooler.
        let sendKey = currentKey

        if let status {
            // Nothing to change, and an unchanged status proves nothing about control.
            if Self.confirms(command, status) { return SendReport(result: .confirmed, wrote: false, failure: nil) }
            guard Self.canShow(command, status) else {
                record(.event, [], note: "not sent: this firmware's status cannot show the change")
                return report(.notShownByStatus)
            }
        }
        guard central.canWrite(peripheral) else {
            markNoCommandCharacteristic()
            return report(.noCommandCharacteristic)
        }

        var wrote = false
        // Older firmware does not take a new temperature in ECO; switch to MAX first.
        if case .setTemperature = command, status?.mode == .eco, legacyModeCodes {
            let switched = await deliver(.setMode(.max, legacy: true), mac: mac, to: peripheral, wrote: &wrote)
            guard switched == .confirmed else { return finish(switched, wrote: wrote, key: sendKey) }
            markVerified(for: sendKey)
            if currentKey == sendKey { lastSideEffect = .switchedToMax }
        }
        let outcome = await deliver(command, mac: mac, to: peripheral, wrote: &wrote)
        return finish(outcome, wrote: wrote, key: sendKey)
    }

    /// Mode commands follow the codes the box itself reports.
    private func normalized(_ command: FridgeCommand) -> FridgeCommand {
        guard case .setMode(let mode, _) = command, status?.version == .v1 else { return command }
        return .setMode(mode, legacy: legacyModeCodes)
    }

    private func deliver(
        _ command: FridgeCommand, mac: MacAddress, to peripheral: UUID, wrote: inout Bool
    ) async -> Outcome {
        for _ in 0..<Self.attemptsPerCommand {
            guard connected == peripheral else { return .linkLost }
            wrote = true
            let confirmed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // Wait for the answer before writing, so no status can slip past.
                let timer = clock.schedule(after: Self.confirmTimeout) { [weak self] in
                    self?.resolvePending(false)
                }
                pending = PendingConfirmation(command: command, continuation: continuation, timer: timer)
                central.write(command, mac: mac, to: peripheral)
                // Ask for a fresh status instead of waiting for the next notification.
                central.readStatus(peripheral)
                pollWhileWaiting(peripheral)
            }
            if confirmed { return .confirmed }
        }
        return connected == peripheral ? .unconfirmed : .linkLost
    }

    private func finish(_ outcome: Outcome, wrote: Bool, key: String?) -> SendReport {
        switch outcome {
        case .confirmed:
            markVerified(for: key)
            return SendReport(result: .confirmed, wrote: wrote, failure: nil)
        case .unconfirmed:
            if currentKey == key, control != .verified {
                control = .readOnly
                readOnlyReason = .unconfirmed
            }
            return SendReport(result: .failed, wrote: wrote, failure: .unconfirmed)
        case .linkLost:
            // The link dropped; that says nothing about whether writing works.
            return SendReport(result: .failed, wrote: wrote, failure: .linkLost)
        }
    }

    /// With notifications down, read the status every few seconds while a write waits.
    private func pollWhileWaiting(_ peripheral: UUID) {
        guard isPollingStatus else { return }
        waitPollTimer?.cancel()
        waitPollTimer = clock.schedule(after: Self.waitPollInterval) { [weak self] in
            guard let self, self.pending != nil, self.connected == peripheral else { return }
            self.central.readStatus(peripheral)
            self.pollWhileWaiting(peripheral)
        }
    }

    /// Control of the cooler with address key `key` (the one in use, if none is given) was
    /// proven. It is kept for that cooler, also if another has become the one in use since.
    private func markVerified(for key: String? = nil) {
        let key = key ?? currentKey
        if key == currentKey {
            control = .verified
            readOnlyReason = nil
        }
        if let key, let index = savedFridges.firstIndex(where: { $0.key == key }),
            !savedFridges[index].isControlVerified
        {
            savedFridges[index].isControlVerified = true
            persist()
        }
    }

    private func markNoCommandCharacteristic() {
        if readOnlyReason != .noCommandCharacteristic {
            record(.event, [], note: "no writable command characteristic; read-only")
        }
        control = .readOnly
        readOnlyReason = .noCommandCharacteristic
    }

    private func resolvePending(_ confirmed: Bool) {
        guard let current = pending else { return }
        pending = nil
        waitPollTimer?.cancel()
        current.timer.cancel()
        current.continuation.resume(returning: confirmed)
    }

    private static func confirms(_ command: FridgeCommand, _ status: FridgeStatus) -> Bool {
        switch command {
        case .setTemperature(let celsius):
            let range = FridgeCommand.temperatureRange
            return status.targetC == min(max(celsius, range.lowerBound), range.upperBound)
        case .setMode(let mode, _):
            return status.mode == mode
        case .setProtection(let protection):
            return status.protection == protection
        }
    }

    /// Whether `status` has the field that would confirm `command`.
    private static func canShow(_ command: FridgeCommand, _ status: FridgeStatus) -> Bool {
        switch command {
        case .setTemperature: true
        case .setMode: status.mode != nil
        case .setProtection: status.protection != nil
        }
    }

    // MARK: Connecting

    private func apply(_ radio: CentralState) {
        switch radio {
        case .poweredOn:
            for peripheral in restoredToCancel where !savedFridges.contains(where: { $0.id == peripheral }) {
                central.cancelConnection(peripheral)
            }
            restoredToCancel = []
            if userScan { central.startScan() }
            if !savedFridges.isEmpty {
                beginConnecting()
            } else {
                state = userScan ? .scanning : .idle
            }
        case .unauthorized:
            radioLost()
            state = .unauthorized
        case .poweredOff, .unsupported:
            radioLost()
            state = .bluetoothOff
        case .resetting:
            // The system is restarting Bluetooth, which comes back by itself, usually within
            // seconds. The user has not switched anything off, so this is a dropped link
            // (with a reconnect to follow) and not "Bluetooth off". The state is left alone
            // if it already says Bluetooth is off or not allowed, or that the link is down
            // (which keeps the time it dropped).
            let previous = state
            radioLost()
            switch previous {
            case .bluetoothOff, .unauthorized, .disconnected:
                break
            default:
                state = !savedFridges.isEmpty ? .disconnected(since: clock.now) : (userScan ? .scanning : .idle)
            }
        case .unknown:
            break
        }
    }

    private func radioLost() {
        resolvePending(false)
        connected = nil
        attempts = []
        watchedKey = nil
        hasFreshStatus = false
        scanningFor = []
        connectTimer?.cancel()
        cancelRetries()
        fallbackTimer?.cancel()
        pinTimer?.cancel()
        pollTimer?.cancel()
        stopLinkChecks()
        endRecycling()
        recyclesInARow = 0
        instantFailures = [:]
        isBackgroundReconnectPaused = false
    }

    /// The saved coolers in the order they are tried: the picked one alone, or all of them with
    /// the one used last first.
    private func candidates() -> [SavedFridge] {
        if let pinnedKey, let pinned = savedFridges.first(where: { $0.key == pinnedKey }) {
            return [pinned]
        }
        return Self.ordered(savedFridges)
    }

    /// The saved coolers, the one used last first. Coolers never used keep their order.
    private static func ordered(_ fridges: [SavedFridge]) -> [SavedFridge] {
        fridges.enumerated().sorted { lhs, rhs in
            switch (lhs.element.lastUsed, rhs.element.lastUsed) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private static func preferred(in fridges: [SavedFridge]) -> SavedFridge? {
        ordered(fridges).first
    }

    /// Starts a fresh attempt for the saved coolers, showing `.busy` if it takes too long.
    private func beginConnecting() {
        guard central.state == .poweredOn, !savedFridges.isEmpty else { return }
        state = .connecting
        failureCounts = [:]
        connectTimer?.cancel()
        connectTimer = clock.schedule(after: Self.connectTimeout) { [weak self] in
            guard let self, self.state == .connecting else { return }
            self.state = .busy
        }
        restartPinTimer()
        openCandidates()
    }

    /// Opens the connection to the cooler to try first now, and to the others if it has not
    /// answered after `fallbackDelay`.
    private func openCandidates() {
        fallbackTimer?.cancel()
        fallbackTimer = nil
        let list = candidates()
        guard let first = list.first else { return }
        // The cooler to try first is the one in use, unless the user's pick decides.
        if currentKey != first.key, connected == nil { makeCurrent(first.key, deliberate: false) }
        open(first)
        if list.count > 1 { scheduleFallback() }
    }

    /// Opens the connection to the other candidates if nothing has connected by then.
    private func scheduleFallback() {
        fallbackTimer?.cancel()
        fallbackTimer = clock.schedule(after: Self.fallbackDelay) { [weak self] in
            guard let self, self.connected == nil, self.central.state == .poweredOn else { return }
            self.fallbackTimer = nil
            for cooler in self.candidates() { self.open(cooler) }
        }
    }

    /// Connects to `cooler` if the system knows it, otherwise looks for it by name.
    private func open(_ cooler: SavedFridge) {
        guard !attempts.contains(cooler.id), !scanningFor.contains(cooler.key) else { return }
        if central.retrieve(cooler.id) {
            issueConnect(cooler.id)
        } else {
            // Not known to the system (any more): find it by name.
            scanningFor.insert(cooler.key)
            central.startScan()
        }
    }

    private func issueConnect(_ peripheral: UUID) {
        attempts.insert(peripheral)
        requestConnect(peripheral)
    }

    /// Every connection request goes through here, so a failure can tell how long it waited.
    private func requestConnect(_ peripheral: UUID) {
        connectRequestedAt[peripheral] = clock.now
        central.connect(peripheral)
    }

    /// Tries `peripheral` again after a delay that grows with each failure.
    private func scheduleRetry(_ peripheral: UUID) {
        let failures = failureCounts[peripheral, default: 0]
        if isInBackground() {
            // No timer runs while the app is suspended, so a retry on a timer would wait until the
            // app is opened. A connection request that is left open never times out, costs nothing
            // while it waits, and the system wakes the app when the cooler answers it. So there is
            // always one, however often the attempts fail.
            failureCounts[peripheral] = failures + 1
            retryTimers.removeValue(forKey: peripheral)?.cancel()
            // A request that failed at once never waited for the cooler. Asking again at once
            // would spin, and no timer can pace it, so after a few the app stops and waits.
            let waited = connectRequestedAt[peripheral].map { clock.now.timeIntervalSince($0) } ?? .infinity
            let instant = waited < Self.instantFailureWindow ? instantFailures[peripheral, default: 0] + 1 : 0
            instantFailures[peripheral] = instant
            if instant >= Self.instantFailureLimit {
                if !isBackgroundReconnectPaused {
                    isBackgroundReconnectPaused = true
                    record(.event, [], note: "in the background: connecting fails at once; waiting until the app is opened")
                }
                return
            }
            if failures < Self.backgroundImmediateRetries {
                record(.event, [], note: "in the background: connecting again at once")
            } else if failures == Self.backgroundImmediateRetries {
                record(.event, [], note: "in the background: attempts keep failing; keeping one connection request open")
            }
            requestConnect(peripheral)
            return
        }
        let delay = min(Self.retryDelay * Double(1 << min(failures, 5)), Self.maxRetryDelay)
        failureCounts[peripheral] = failures + 1
        retryTimers[peripheral]?.cancel()
        retryTimers[peripheral] = clock.schedule(after: delay) { [weak self] in
            guard let self, self.attempts.contains(peripheral), self.connected == nil else { return }
            self.requestConnect(peripheral)
        }
    }

    private func cancelRetries() {
        for timer in retryTimers.values { timer.cancel() }
        retryTimers = [:]
    }

    /// A cooler the user picked that stays out of reach is let go after a while.
    private func restartPinTimer() {
        pinTimer?.cancel()
        pinTimer = nil
        guard pinnedKey != nil, savedFridges.count > 1, connected == nil, central.state == .poweredOn else { return }
        pinTimer = clock.schedule(after: Self.pinReleaseDelay) { [weak self] in
            guard let self, self.connected == nil, self.pinnedKey != nil else { return }
            self.pinTimer = nil
            self.pinnedKey = nil
            for cooler in self.candidates() { self.open(cooler) }
        }
    }

    private func startPolling(_ peripheral: UUID) {
        pollTimer?.cancel()
        pollTimer = clock.schedule(after: Self.pollInterval) { [weak self] in
            guard let self, self.connected == peripheral else { return }
            self.central.readStatus(peripheral)
            self.startPolling(peripheral)
        }
    }

    // MARK: Keeping the link honest

    /// How long the current link may be quiet before it is checked: `silenceLimit`, doubled for
    /// each drop in a row that brought nothing back, up to `maxSilenceLimit`.
    private var currentSilenceLimit: TimeInterval {
        min(Self.silenceLimit * Double(1 << min(recyclesInARow, 8)), Self.maxSilenceLimit)
    }

    /// Looks again when the current link will have been quiet for `currentSilenceLimit`. Time is
    /// the clock's wall time, so a link that went quiet while the phone slept is checked as soon
    /// as the timer gets to run.
    private func armWatchdog() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        guard let peripheral = connected else { return }
        let quiet = clock.now.timeIntervalSince(lastHeard ?? clock.now)
        watchdogTimer = clock.schedule(after: max(currentSilenceLimit - quiet, 0)) { [weak self] in
            guard let self, self.connected == peripheral else { return }
            self.watchdogTimer = nil
            let quiet = self.clock.now.timeIntervalSince(self.lastHeard ?? self.clock.now)
            if quiet >= self.currentSilenceLimit {
                self.check(peripheral, note: "nothing from the cooler for \(Int(quiet)) s; reading the status")
            } else {
                self.armWatchdog()
            }
        }
    }

    /// Reads the status, and drops and reopens the link if no frame answers within `checkTimeout`.
    private func check(_ peripheral: UUID, note: String) {
        // One check at a time; the running one decides.
        guard checkTimer == nil else { return }
        record(.event, [], note: note)
        let heard = heardCount
        central.readStatus(peripheral)
        decideCheck(on: peripheral, heard: heard, generation: linkGeneration, after: Self.checkTimeout, held: false)
    }

    /// After `delay`, keeps the link if a frame came since the check began, and otherwise drops
    /// and reopens it.
    ///
    /// Never while a change is being confirmed (a write waits for its status) or a control test
    /// holds the box: cutting the link then would cost the write its retry and end the test as
    /// interrupted. The write has its own timeout and retry, so the decision waits until it is
    /// done; then, if still nothing came, the status is read once more before the link is cut.
    private func decideCheck(on peripheral: UUID, heard: Int, generation: Int, after delay: TimeInterval, held: Bool) {
        checkTimer = clock.schedule(after: delay) { [weak self] in
            guard let self else { return }
            self.checkTimer = nil
            guard self.connected == peripheral, self.linkGeneration == generation else { return }
            if self.heardCount != heard {
                self.armWatchdog()
            } else if self.pending != nil || self.isControlTestRunning {
                self.decideCheck(
                    on: peripheral, heard: heard, generation: generation, after: Self.confirmTimeout, held: true)
            } else if held {
                self.check(peripheral, note: "change finished with nothing from the cooler; reading the status")
            } else {
                self.recycle(peripheral)
            }
        }
    }

    private func stopLinkChecks() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        checkTimer?.cancel()
        checkTimer = nil
    }

    /// Drops a link that has stopped answering and opens it again. The fresh connection finds
    /// the characteristics again, reads the status and turns notifications back on.
    private func recycle(_ peripheral: UUID) {
        record(.event, [], note: "no answer from the cooler; connecting again")
        recyclesInARow += 1
        recycling = peripheral
        central.cancelConnection(peripheral)
        // The link is treated as lost now, without waiting for the system to report it.
        connected = nil
        hasFreshStatus = false
        pollTimer?.cancel()
        stopLinkChecks()
        resolvePending(false)
        state = .disconnected(since: clock.now)
        if candidates().count > 1 { scheduleFallback() }
        restartPinTimer()
        recycleTimer?.cancel()
        recycleTimer = clock.schedule(after: Self.retryDelay) { [weak self] in
            // The system has not reported the drop: open the link again anyway.
            guard let self, self.recycling == peripheral else { return }
            self.endRecycling()
            if self.attempts.contains(peripheral), self.connected == nil { self.requestConnect(peripheral) }
        }
    }

    private func endRecycling() {
        recycling = nil
        recycleTimer?.cancel()
        recycleTimer = nil
    }

    /// Call when the app goes to the background. Timers stop running then, so a reconnect that
    /// waits on one is turned into an open connection request now, which wakes the app when the
    /// cooler answers. The count of failed attempts starts over.
    public func appDidEnterBackground() {
        guard central.state == .poweredOn else { return }
        failureCounts = [:]
        instantFailures = [:]
        if let peripheral = recycling {
            // The drop the app asked for has not been reported yet: do not wait for it.
            endRecycling()
            if attempts.contains(peripheral), connected == nil { requestConnect(peripheral) }
        }
        retryNow()
    }

    /// Asks again for the coolers whose requests kept failing at once in the background.
    private func resumePausedReconnects() {
        let paused = instantFailures.filter { $0.value >= Self.instantFailureLimit }.map(\.key)
        instantFailures = [:]
        guard connected == nil else { return }
        for peripheral in paused where attempts.contains(peripheral) && retryTimers[peripheral] == nil {
            requestConnect(peripheral)
        }
    }

    /// Starts every reconnect that is waiting out a retry delay now, with the backoff reset.
    private func retryNow() {
        guard connected == nil, !retryTimers.isEmpty else { return }
        let waiting = Array(retryTimers.keys)
        cancelRetries()
        failureCounts = [:]
        for peripheral in waiting where attempts.contains(peripheral) {
            requestConnect(peripheral)
        }
    }

    private func stopScanning() {
        if userScan || !scanningFor.isEmpty { central.stopScan() }
        userScan = false
        scanningFor = []
    }

    /// Ends the scan for coolers that could not be retrieved, unless the user's scan needs it.
    private func endReconnectScan() {
        guard !scanningFor.isEmpty else { return }
        scanningFor = []
        if !userScan { central.stopScan() }
    }

    private func resetLink() {
        resolvePending(false)
        attempts = []
        watchedKey = nil
        connected = nil
        hasFreshStatus = false
        connectTimer?.cancel()
        cancelRetries()
        fallbackTimer?.cancel()
        fallbackTimer = nil
        pinTimer?.cancel()
        pinTimer = nil
        pollTimer?.cancel()
        stopLinkChecks()
        endRecycling()
        recyclesInARow = 0
        instantFailures = [:]
        isBackgroundReconnectPaused = false
    }

    /// Cancels the connection to every saved cooler except `keep`, and except the one that is
    /// watched if `keepWatched` says so (only when another cooler wins by itself: the user's
    /// own switch, adding a cooler or forgetting one lets the watched one go too).
    private func releaseAll(except keep: UUID?, keepWatched: Bool = false) {
        var ids = Set(attempts)
        if let connected { ids.insert(connected) }
        for fridge in savedFridges { ids.insert(fridge.id) }
        let watched = keepWatched ? watchedFridgeID : nil
        for id in ids where id != keep && id != watched { central.cancelConnection(id) }
    }

    private var watchedFridgeID: UUID? {
        guard let watchedKey else { return nil }
        return savedFridges.first { $0.key == watchedKey }?.id
    }

    /// Makes `key` the cooler in use. What was known about the one before no longer applies.
    /// A cooler that dropped and is replaced on the app's own account is watched from then on.
    private func makeCurrent(_ key: String, deliberate: Bool) {
        guard let cooler = savedFridges.first(where: { $0.key == key }) else { return }
        // The first cooler to be used since launch, or since none was saved, is not a switch.
        let changed = currentKey != nil && currentKey != key
        if changed {
            lastSwitchWasDeliberate = deliberate
            if deliberate {
                watchedKey = nil
            } else if case .disconnected = state {
                watchedKey = currentKey
            }
        }
        currentKey = key
        status = nil
        statusReceivedAt = nil
        hasFreshStatus = false
        isPollingStatus = false
        legacyModeCodes = false
        lastSideEffect = nil
        // Control proven for this address stays proven; another address starts over.
        control = cooler.isControlVerified ? .verified : .unverified
        readOnlyReason = nil
        if changed { record(.event, [], note: "now using another cooler (…\(key.suffix(4)))") }
    }

    private func persist() {
        let stored = savedFridges.map(StoredFridge.init)
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Key.list)
        }
    }

    /// The saved coolers. The single cooler of earlier versions moves into the list, with
    /// what was known about its control, and its old keys are removed.
    private static func loadFridges(from defaults: UserDefaults) -> [SavedFridge] {
        if let data = defaults.data(forKey: Key.list) {
            let stored = (try? JSONDecoder().decode([StoredFridge].self, from: data)) ?? []
            var seen: Set<String> = []
            return stored.compactMap(\.fridge).filter { seen.insert($0.key).inserted }
        }
        guard
            let id = defaults.string(forKey: Key.id).flatMap(UUID.init(uuidString:)),
            let macHex = defaults.string(forKey: Key.mac),
            let mac = MacAddress(advertisedName: MacAddress.namePrefix + macHex),
            let name = defaults.string(forKey: Key.name)
        else { return [] }
        let fridge = SavedFridge(
            id: id, mac: mac, name: name,
            isControlVerified: defaults.string(forKey: Key.verifiedMac) == SavedFridge.key(for: mac)
        )
        if let data = try? JSONEncoder().encode([StoredFridge(fridge)]) {
            defaults.set(data, forKey: Key.list)
            for key in [Key.id, Key.mac, Key.name, Key.verifiedMac] { defaults.removeObject(forKey: key) }
        }
        return [fridge]
    }

    // MARK: Central events

    fileprivate func handleState(_ radio: CentralState) {
        apply(radio)
    }

    fileprivate func handleRestore(_ peripherals: [UUID]) {
        restoredToCancel = peripherals.filter { peripheral in !savedFridges.contains { $0.id == peripheral } }
    }

    fileprivate func handleDiscovery(_ advertisement: Advertisement) {
        guard
            let name = advertisement.name, name.hasPrefix(MacAddress.namePrefix),
            let mac = MacAddress(advertisedName: name)
        else { return }

        let fridge = DiscoveredFridge(id: advertisement.id, name: name, rssi: advertisement.rssi, mac: mac)
        if let index = discovered.firstIndex(where: { $0.id == fridge.id }) {
            discovered[index] = fridge
        } else {
            discovered.append(fridge)
        }

        let key = SavedFridge.key(for: mac)
        guard scanningFor.contains(key), let index = savedFridges.firstIndex(where: { $0.key == key }) else { return }
        scanningFor.remove(key)
        if scanningFor.isEmpty, !userScan { central.stopScan() }
        let saved = savedFridges[index]
        if fridge.id != saved.id {
            // The cooler shows up under a new identifier; the address in its name is the same.
            savedFridges[index] = SavedFridge(
                id: fridge.id, mac: saved.mac, name: saved.name,
                nickname: saved.nickname, lastUsed: saved.lastUsed, isControlVerified: saved.isControlVerified
            )
            persist()
        }
        issueConnect(fridge.id)
    }

    fileprivate func handleConnect(_ peripheral: UUID) {
        if !attempts.contains(peripheral) {
            // A connection the app did not open, for example one the system kept across a
            // restoration. A saved cooler that is a candidate is taken up when nothing is
            // connected; anything else is let go, so that it does not hold a cooler's only link.
            guard
                connected == nil,
                let known = savedFridges.first(where: { $0.id == peripheral }),
                candidates().contains(where: { $0.key == known.key })
            else {
                central.cancelConnection(peripheral)
                return
            }
            attempts.insert(peripheral)
        }
        if let other = connected, other != peripheral {
            // Another cooler answered first: this one is let go. If it is the one that dropped
            // before the other took over, say that it is back.
            attempts.remove(peripheral)
            central.cancelConnection(peripheral)
            if let key = savedFridges.first(where: { $0.id == peripheral })?.key, key == watchedKey {
                watchedKey = nil
                returnCount += 1
                lastReturnedKey = key
                record(.event, [], note: "a cooler that was lost answers again")
            }
            return
        }
        guard let index = savedFridges.firstIndex(where: { $0.id == peripheral }) else { return }
        // The cooler that answers is the one in use, and the one used last from now on.
        let cooler = savedFridges[index]
        if cooler.key == watchedKey { watchedKey = nil }
        if currentKey != cooler.key { makeCurrent(cooler.key, deliberate: false) }
        savedFridges[index].lastUsed = clock.now
        persist()
        releaseAll(except: peripheral, keepWatched: true)
        attempts = [peripheral]
        if let watched = watchedFridgeID { attempts.insert(watched) }
        endReconnectScan()
        fallbackTimer?.cancel()
        fallbackTimer = nil
        pinTimer?.cancel()
        pinTimer = nil
        cancelRetries()

        endRecycling()
        instantFailures = [:]
        isBackgroundReconnectPaused = false
        connected = peripheral
        linkGeneration += 1
        hasFreshStatus = false
        isPollingStatus = false
        // Whatever status was held from before the link dropped is stale. It stays
        // visible while disconnected, but must not confirm a send on the new link.
        status = nil
        statusReceivedAt = nil
        readAssembler = LoggingAssembler()
        notifyAssembler = LoggingAssembler()
        connectTimer?.cancel()
        pollTimer?.cancel()
        failureCounts = [:]
        state = .connected
        if !central.canWrite(peripheral) {
            markNoCommandCharacteristic()
        } else if readOnlyReason == .noCommandCharacteristic {
            // The characteristic is back (for example after a firmware change).
            control = savedFridge?.isControlVerified == true ? .verified : .unverified
            readOnlyReason = nil
        }
        central.readStatus(peripheral)
        central.subscribe(peripheral)
        // A link that comes up counts as heard from; if neither the read nor a notification
        // follows, the watchdog finds out.
        stopLinkChecks()
        lastHeard = clock.now
        lastFrameAt = nil
        armWatchdog()
    }

    fileprivate func handleFailure(_ peripheral: UUID) {
        guard attempts.contains(peripheral) else { return }
        scheduleRetry(peripheral)
    }

    fileprivate func handleDisconnect(_ peripheral: UUID) {
        guard attempts.contains(peripheral) else { return }
        if recycling == peripheral {
            // The drop the app asked for, of a link that had gone quiet: open it again at once.
            endRecycling()
            if connected == nil { requestConnect(peripheral) }
            return
        }
        let wasConnected = connected == peripheral
        connected = nil
        hasFreshStatus = false
        pollTimer?.cancel()
        stopLinkChecks()
        resolvePending(false)
        if wasConnected {
            state = .disconnected(since: clock.now)
            // Keep a connection attempt open so the box reconnects as soon as it is back.
            requestConnect(peripheral)
            // With other coolers saved, they are tried too if this one does not come back soon.
            if candidates().count > 1 { scheduleFallback() }
            restartPinTimer()
        } else {
            // Dropped before it was ready (for example discovery failed): back off.
            scheduleRetry(peripheral)
        }
    }

    fileprivate func handleData(_ bytes: [UInt8], from source: ValueSource, peripheral: UUID) {
        guard peripheral == connected else { return }
        let segments: [LoggingAssembler.Segment]
        switch source {
        case .statusRead: segments = readAssembler.push(bytes)
        case .notification: segments = notifyAssembler.push(bytes)
        }
        for segment in segments {
            switch segment {
            case .rejected(let dropped):
                record(.incoming, dropped, note: "rejected")
            case .frame(let frame):
                record(.incoming, frame.encode())
                if isInBackground() {
                    // Shows how often the cooler really reports while the app is not on screen.
                    let note = lastFrameAt.map {
                        "in the background: frame \(Int(clock.now.timeIntervalSince($0).rounded())) s after the previous one"
                    } ?? "in the background: first frame on this link"
                    record(.event, [], note: note)
                }
                lastFrameAt = clock.now
                // Any valid frame shows the link is alive.
                lastHeard = clock.now
                heardCount += 1
                if recyclesInARow > 0 {
                    // The link carries frames again: back to the normal check interval.
                    recyclesInARow = 0
                    armWatchdog()
                }
                guard let parsed = FridgeStatus.parse(frame) else { continue }
                status = parsed
                statusReceivedAt = clock.now
                hasFreshStatus = true
                statusSequence += 1
                if parsed.version == .v1, let modeByte = frame.payload.last {
                    legacyModeCodes = modeByte <= 1
                }
                if let current = pending, Self.confirms(current.command, parsed) {
                    resolvePending(true)
                }
            }
        }
    }

    fileprivate func handleWrite(_ bytes: [UInt8], to peripheral: UUID) {
        record(.outgoing, bytes)
    }

    fileprivate func handleError(_ operation: BLEOperation, peripheral: UUID, message: String) {
        guard peripheral == connected else { return }
        switch operation {
        case .subscribe:
            record(.event, [], note: "notifications failed (\(message)); reading status every 15 s; no updates while the app is in the background")
            isPollingStatus = true
            startPolling(peripheral)
        case .write:
            record(.event, [], note: "write failed: \(message)")
        }
    }

    private func record(_ direction: LogEntry.Direction, _ bytes: [UInt8], note: String? = nil) {
        logTotal += 1
        log.append(LogEntry(time: clock.now, direction: direction, bytes: bytes, note: note))
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
    }
}

/// A `FrameAssembler` that also reports the bytes it threw away, in order.
struct LoggingAssembler {
    enum Segment: Equatable {
        case frame(Frame)
        case rejected([UInt8])
    }

    private var assembler = FrameAssembler()
    /// Mirror of the bytes the assembler holds back (always a suffix of its input).
    private var held: [UInt8] = []

    mutating func push(_ chunk: [UInt8]) -> [Segment] {
        let input = held + chunk
        let frames = assembler.push(chunk)
        let kept = assembler.pendingByteCount
        let consumedEnd = input.count - kept

        var segments: [Segment] = []
        var cursor = 0
        for frame in frames {
            let encoded = frame.encode()
            // The assembler takes frames in order, skipping only bytes that are not one.
            let found = stride(from: cursor, through: consumedEnd - encoded.count, by: 1).first {
                input[$0..<($0 + encoded.count)].elementsEqual(encoded)
            }
            if let found, found > cursor { segments.append(.rejected(Array(input[cursor..<found]))) }
            segments.append(.frame(frame))
            if let found { cursor = found + encoded.count }
        }
        if consumedEnd > cursor { segments.append(.rejected(Array(input[cursor..<consumedEnd]))) }
        held = Array(input[consumedEnd...])
        return segments
    }
}

/// Receives the central's events without making them part of the public API.
@MainActor
private final class DelegateProxy: BLECentralDelegate {
    weak var connection: FridgeConnection?

    func centralDidUpdateState(_ state: CentralState) { connection?.handleState(state) }
    func centralDidDiscover(_ advertisement: Advertisement) { connection?.handleDiscovery(advertisement) }
    func centralDidConnect(_ peripheral: UUID) { connection?.handleConnect(peripheral) }
    func centralDidFailToConnect(_ peripheral: UUID) { connection?.handleFailure(peripheral) }
    func centralDidDisconnect(_ peripheral: UUID) { connection?.handleDisconnect(peripheral) }
    func centralDidReceive(_ bytes: [UInt8], from source: ValueSource, peripheral: UUID) {
        connection?.handleData(bytes, from: source, peripheral: peripheral)
    }
    func centralDidWrite(_ bytes: [UInt8], to peripheral: UUID) { connection?.handleWrite(bytes, to: peripheral) }
    func centralDidFail(_ operation: BLEOperation, peripheral: UUID, message: String) {
        connection?.handleError(operation, peripheral: peripheral, message: message)
    }
    func centralDidRestore(_ peripherals: [UUID]) { connection?.handleRestore(peripherals) }
}
