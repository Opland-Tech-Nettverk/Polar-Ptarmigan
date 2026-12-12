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

/// The box the user chose, as stored in the App Group.
public struct SavedFridge: Equatable, Sendable {
    public let id: UUID
    public let mac: MacAddress
    public let name: String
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

/// Finds, connects to and talks to one box, and keeps the link up.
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
    /// Status read interval when notifications cannot be turned on.
    public nonisolated static let pollInterval: TimeInterval = 15
    public nonisolated static let logLimit = 200
    /// Info.plist key that holds the App Group identifier.
    public nonisolated static let appGroupInfoKey = "PtarmiganAppGroup"

    enum Key {
        static let id = "fridge.id"
        static let mac = "fridge.mac"
        static let name = "fridge.name"
        /// The address (12 hex digits) whose control was confirmed. `.readOnly` is never stored.
        static let verifiedMac = "fridge.verifiedMac"
    }

    public private(set) var state: ConnectionState = .idle
    public private(set) var status: FridgeStatus?
    /// When `status` was received, set again on every decoded status even if its values
    /// are the same as before; `nil` while no status has arrived on the current link
    /// (cleared when a link comes up and when the box is chosen or forgotten). `status`
    /// itself is kept when the link drops, so this tells a fresh status from a kept one.
    public private(set) var statusReceivedAt: Date?
    public private(set) var control: ControlState = .unverified
    public private(set) var readOnlyReason: ReadOnlyReason?
    /// Set by the latest `send` when it changed something else as well; cleared by the next `send`.
    public private(set) var lastSideEffect: SideEffect?
    public private(set) var discovered: [DiscoveredFridge] = []
    public private(set) var log: [LogEntry] = []
    public private(set) var savedFridge: SavedFridge?

    private let central: any BLECentral
    private let defaults: UserDefaults
    private let clock: any ConnectionClock
    private let proxy = DelegateProxy()

    /// The peripheral a connection is pending or open for.
    @ObservationIgnored private var target: UUID?
    /// The peripheral whose characteristics are ready.
    @ObservationIgnored private var connected: UUID?
    /// The user asked for a scan (the connect screen).
    @ObservationIgnored private var userScan = false
    /// Scanning because the saved box could not be retrieved by identifier.
    @ObservationIgnored private var reconnectScan = false
    @ObservationIgnored private var connectTimer: (any ScheduledAction)?
    @ObservationIgnored private var retryTimer: (any ScheduledAction)?
    @ObservationIgnored private var pollTimer: (any ScheduledAction)?
    /// Failed attempts since the last successful connection, for the retry backoff.
    @ObservationIgnored private var failureCount = 0
    /// Restored peripherals that are not the saved box; cancelled once the radio is on.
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
        let saved = Self.loadFridge(from: defaults)
        self.savedFridge = saved
        if let saved, defaults.string(forKey: Key.verifiedMac) == Self.hex(saved.mac) {
            self.control = .verified
        }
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
        if savedFridge == nil { state = .scanning }
    }

    /// Ends a scan started by `startScan`. A scan for the saved box keeps running.
    public func stopScan() {
        guard userScan else { return }
        userScan = false
        if !reconnectScan { central.stopScan() }
        if state == .scanning { state = .idle }
    }

    /// Saves `fridge` as the box to use and connects to it.
    public func choose(_ fridge: DiscoveredFridge) {
        if let target, target != fridge.id { central.cancelConnection(target) }
        stopScanning()
        resetLink()
        status = nil
        statusReceivedAt = nil
        legacyModeCodes = false
        lastSideEffect = nil
        // Control proven for this address stays proven; another address starts over.
        let sameAddress = defaults.string(forKey: Key.verifiedMac) == Self.hex(fridge.mac)
        if !sameAddress { defaults.removeObject(forKey: Key.verifiedMac) }
        control = sameAddress ? .verified : .unverified
        readOnlyReason = nil
        save(SavedFridge(id: fridge.id, mac: fridge.mac, name: fridge.name))
        beginConnecting()
    }

    /// Disconnects and forgets the saved box.
    public func forget() {
        if let target { central.cancelConnection(target) }
        stopScanning()
        resetLink()
        status = nil
        statusReceivedAt = nil
        control = .unverified
        readOnlyReason = nil
        lastSideEffect = nil
        legacyModeCodes = false
        discovered = []
        savedFridge = nil
        for key in [Key.id, Key.mac, Key.name, Key.verifiedMac] {
            defaults.removeObject(forKey: key)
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
        let previous = sendQueue
        let task = Task {
            await previous?.value
            return await self.perform(command)
        }
        sendQueue = Task { _ = await task.value }
        return await task.value
    }

    // MARK: Sending

    private enum Outcome {
        case confirmed
        case unconfirmed
        case linkLost
    }

    private func perform(_ requested: FridgeCommand) async -> SendResult {
        lastSideEffect = nil
        guard state == .connected, let peripheral = connected, let mac = savedFridge?.mac else { return .failed }
        let command = normalized(requested)

        if let status {
            // Nothing to change, and an unchanged status proves nothing about control.
            if Self.confirms(command, status) { return .confirmed }
            guard Self.canShow(command, status) else {
                record(.event, [], note: "not sent: this firmware's status cannot show the change")
                return .failed
            }
        }
        guard central.canWrite(peripheral) else {
            markNoCommandCharacteristic()
            return .failed
        }

        // Older firmware does not take a new temperature in ECO; switch to MAX first.
        if case .setTemperature = command, status?.mode == .eco, legacyModeCodes {
            let switched = await deliver(.setMode(.max, legacy: true), mac: mac, to: peripheral)
            guard switched == .confirmed else { return finish(switched) }
            markVerified()
            lastSideEffect = .switchedToMax
        }
        return finish(await deliver(command, mac: mac, to: peripheral))
    }

    /// Mode commands follow the codes the box itself reports.
    private func normalized(_ command: FridgeCommand) -> FridgeCommand {
        guard case .setMode(let mode, _) = command, status?.version == .v1 else { return command }
        return .setMode(mode, legacy: legacyModeCodes)
    }

    private func deliver(_ command: FridgeCommand, mac: MacAddress, to peripheral: UUID) async -> Outcome {
        for _ in 0..<Self.attemptsPerCommand {
            guard connected == peripheral else { return .linkLost }
            let confirmed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                // Wait for the answer before writing, so no status can slip past.
                let timer = clock.schedule(after: Self.confirmTimeout) { [weak self] in
                    self?.resolvePending(false)
                }
                pending = PendingConfirmation(command: command, continuation: continuation, timer: timer)
                central.write(command, mac: mac, to: peripheral)
                // Ask for a fresh status instead of waiting for the next notification.
                central.readStatus(peripheral)
            }
            if confirmed { return .confirmed }
        }
        return connected == peripheral ? .unconfirmed : .linkLost
    }

    private func finish(_ outcome: Outcome) -> SendResult {
        switch outcome {
        case .confirmed:
            markVerified()
            return .confirmed
        case .unconfirmed:
            if control != .verified {
                control = .readOnly
                readOnlyReason = .unconfirmed
            }
            return .failed
        case .linkLost:
            // The link dropped; that says nothing about whether writing works.
            return .failed
        }
    }

    private func markVerified() {
        control = .verified
        readOnlyReason = nil
        if let mac = savedFridge?.mac {
            defaults.set(Self.hex(mac), forKey: Key.verifiedMac)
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
            for peripheral in restoredToCancel where peripheral != savedFridge?.id {
                central.cancelConnection(peripheral)
            }
            restoredToCancel = []
            if userScan { central.startScan() }
            if savedFridge != nil {
                beginConnecting()
            } else {
                state = userScan ? .scanning : .idle
            }
        case .unauthorized:
            radioLost()
            state = .unauthorized
        case .poweredOff, .unsupported, .resetting:
            radioLost()
            state = .bluetoothOff
        case .unknown:
            break
        }
    }

    private func radioLost() {
        resolvePending(false)
        connected = nil
        reconnectScan = false
        connectTimer?.cancel()
        retryTimer?.cancel()
        pollTimer?.cancel()
    }

    /// Starts a fresh attempt for the saved box, showing `.busy` if it takes too long.
    private func beginConnecting() {
        guard central.state == .poweredOn, let saved = savedFridge else { return }
        state = .connecting
        failureCount = 0
        connectTimer?.cancel()
        connectTimer = clock.schedule(after: Self.connectTimeout) { [weak self] in
            guard let self, self.state == .connecting else { return }
            self.state = .busy
        }
        if central.retrieve(saved.id) {
            issueConnect(saved.id)
        } else {
            // Not known to the system (any more): find it by name.
            target = nil
            reconnectScan = true
            central.startScan()
        }
    }

    private func issueConnect(_ peripheral: UUID) {
        target = peripheral
        central.connect(peripheral)
    }

    /// Tries `peripheral` again after a delay that grows with each failure.
    private func scheduleRetry(_ peripheral: UUID) {
        let delay = min(Self.retryDelay * Double(1 << min(failureCount, 5)), Self.maxRetryDelay)
        failureCount += 1
        retryTimer?.cancel()
        retryTimer = clock.schedule(after: delay) { [weak self] in
            guard let self, self.target == peripheral, self.connected == nil else { return }
            self.central.connect(peripheral)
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

    private func stopScanning() {
        if userScan || reconnectScan { central.stopScan() }
        userScan = false
        reconnectScan = false
    }

    private func resetLink() {
        resolvePending(false)
        target = nil
        connected = nil
        connectTimer?.cancel()
        retryTimer?.cancel()
        pollTimer?.cancel()
    }

    private func save(_ fridge: SavedFridge) {
        savedFridge = fridge
        defaults.set(fridge.id.uuidString, forKey: Key.id)
        defaults.set(Self.hex(fridge.mac), forKey: Key.mac)
        defaults.set(fridge.name, forKey: Key.name)
    }

    private static func loadFridge(from defaults: UserDefaults) -> SavedFridge? {
        guard
            let id = defaults.string(forKey: Key.id).flatMap(UUID.init(uuidString:)),
            let macHex = defaults.string(forKey: Key.mac),
            let mac = MacAddress(advertisedName: MacAddress.namePrefix + macHex),
            let name = defaults.string(forKey: Key.name)
        else { return nil }
        return SavedFridge(id: id, mac: mac, name: name)
    }

    /// Twelve upper-case hex digits.
    private static func hex(_ mac: MacAddress) -> String {
        let digits = Array("0123456789ABCDEF")
        return String(mac.bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    // MARK: Central events

    fileprivate func handleState(_ radio: CentralState) {
        apply(radio)
    }

    fileprivate func handleRestore(_ peripherals: [UUID]) {
        restoredToCancel = peripherals.filter { $0 != savedFridge?.id }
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

        guard reconnectScan, let saved = savedFridge, fridge.id == saved.id || fridge.mac == saved.mac else { return }
        reconnectScan = false
        if !userScan { central.stopScan() }
        if fridge.id != saved.id {
            save(SavedFridge(id: fridge.id, mac: saved.mac, name: saved.name))
        }
        issueConnect(fridge.id)
    }

    fileprivate func handleConnect(_ peripheral: UUID) {
        guard peripheral == target else { return }
        connected = peripheral
        // Whatever status was held from before the link dropped is stale. It stays
        // visible while disconnected, but must not confirm a send on the new link.
        status = nil
        statusReceivedAt = nil
        readAssembler = LoggingAssembler()
        notifyAssembler = LoggingAssembler()
        connectTimer?.cancel()
        retryTimer?.cancel()
        pollTimer?.cancel()
        failureCount = 0
        state = .connected
        if !central.canWrite(peripheral) {
            markNoCommandCharacteristic()
        } else if readOnlyReason == .noCommandCharacteristic {
            // The characteristic is back (for example after a firmware change).
            let verified = savedFridge.map { defaults.string(forKey: Key.verifiedMac) == Self.hex($0.mac) } ?? false
            control = verified ? .verified : .unverified
            readOnlyReason = nil
        }
        central.readStatus(peripheral)
        central.subscribe(peripheral)
    }

    fileprivate func handleFailure(_ peripheral: UUID) {
        guard peripheral == target else { return }
        scheduleRetry(peripheral)
    }

    fileprivate func handleDisconnect(_ peripheral: UUID) {
        guard peripheral == target else { return }
        let wasConnected = connected == peripheral
        connected = nil
        pollTimer?.cancel()
        resolvePending(false)
        if wasConnected {
            state = .disconnected(since: clock.now)
            // Keep a connection attempt open so the box reconnects as soon as it is back.
            central.connect(peripheral)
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
                guard let parsed = FridgeStatus.parse(frame) else { continue }
                status = parsed
                statusReceivedAt = clock.now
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
            record(.event, [], note: "notifications failed (\(message)); reading status every 15 s")
            startPolling(peripheral)
        case .write:
            record(.event, [], note: "write failed: \(message)")
        }
    }

    private func record(_ direction: LogEntry.Direction, _ bytes: [UInt8], note: String? = nil) {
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
