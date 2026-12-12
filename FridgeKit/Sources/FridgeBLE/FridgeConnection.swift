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
    /// Connecting did not finish in time; the box likely has another connection
    /// (for example the maker's app). Attempts continue in the background.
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
    /// Writes were tried and never confirmed; the box is shown read-only.
    case readOnly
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

/// One frame sent or received, for the diagnostics screen.
public struct LogEntry: Equatable, Sendable {
    public enum Direction: Equatable, Sendable {
        case incoming
        case outgoing
    }

    public let time: Date
    public let direction: Direction
    public let bytes: [UInt8]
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
    /// Delay before a failed connection attempt is started again.
    public nonisolated static let retryDelay: TimeInterval = 2
    public nonisolated static let logLimit = 200
    /// Info.plist key that holds the App Group identifier.
    public nonisolated static let appGroupInfoKey = "PtarmiganAppGroup"

    enum Key {
        static let id = "fridge.id"
        static let mac = "fridge.mac"
        static let name = "fridge.name"
    }

    public private(set) var state: ConnectionState = .idle
    public private(set) var status: FridgeStatus?
    public private(set) var control: ControlState = .unverified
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
    @ObservationIgnored private var readAssembler = FrameAssembler()
    @ObservationIgnored private var notifyAssembler = FrameAssembler()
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
        self.savedFridge = Self.loadFridge(from: defaults)
        proxy.owner = self
        central.delegate = proxy
        apply(central.state)
    }

    #if canImport(CoreBluetooth)
    /// The app's connection: CoreBluetooth with state restoration, stored in the App Group.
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

    /// The App Group defaults, or the standard defaults when the bundle names no App Group.
    public nonisolated static func appGroupDefaults(bundle: Bundle = .main) -> UserDefaults {
        appGroupSuiteName(in: bundle).flatMap { UserDefaults(suiteName: $0) } ?? .standard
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

    /// Saves `fridge` as the box to use and connects to it.
    public func choose(_ fridge: DiscoveredFridge) {
        if let target, target != fridge.id { central.cancelConnection(target) }
        stopScanning()
        resetLink()
        status = nil
        control = .unverified
        legacyModeCodes = false
        save(SavedFridge(id: fridge.id, mac: fridge.mac, name: fridge.name))
        beginConnecting()
    }

    /// Disconnects and forgets the saved box.
    public func forget() {
        if let target { central.cancelConnection(target) }
        stopScanning()
        resetLink()
        status = nil
        control = .unverified
        legacyModeCodes = false
        discovered = []
        savedFridge = nil
        defaults.removeObject(forKey: Key.id)
        defaults.removeObject(forKey: Key.mac)
        defaults.removeObject(forKey: Key.name)
        apply(central.state)
    }

    /// Sends one command and waits until a status shows it took effect.
    ///
    /// Commands run one at a time. Each write waits up to `confirmTimeout` and is
    /// retried once. The first confirmed write sets `control` to `.verified`; a
    /// failure before any confirmation sets it to `.readOnly`.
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

    private func perform(_ command: FridgeCommand) async -> SendResult {
        guard state == .connected, let peripheral = connected, let mac = savedFridge?.mac else { return .failed }

        // Older firmware does not take a new temperature in ECO; switch to MAX first.
        if case .setTemperature = command, status?.mode == .eco, legacyModeCodes {
            let switched = await deliver(.setMode(.max, legacy: true), mac: mac, to: peripheral)
            guard switched == .confirmed else { return finish(switched) }
        }
        return finish(await deliver(command, mac: mac, to: peripheral))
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
            control = .verified
            return .confirmed
        case .unconfirmed:
            if control != .verified { control = .readOnly }
            return .failed
        case .linkLost:
            // The link dropped; that says nothing about whether writing works.
            return .failed
        }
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

    // MARK: Connecting

    private func apply(_ radio: CentralState) {
        switch radio {
        case .poweredOn:
            if savedFridge != nil {
                beginConnecting()
            } else if userScan {
                central.startScan()
                state = .scanning
            } else {
                state = .idle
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
    }

    /// Starts a fresh attempt for the saved box, showing `.busy` if it takes too long.
    private func beginConnecting() {
        guard central.state == .poweredOn, let saved = savedFridge else { return }
        state = .connecting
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
    }

    private func save(_ fridge: SavedFridge) {
        savedFridge = fridge
        defaults.set(fridge.id.uuidString, forKey: Key.id)
        defaults.set(fridge.mac.bytes.map(hexByte).joined(), forKey: Key.mac)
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

    // MARK: Central events

    fileprivate func handleState(_ radio: CentralState) {
        apply(radio)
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
        readAssembler = FrameAssembler()
        notifyAssembler = FrameAssembler()
        connectTimer?.cancel()
        retryTimer?.cancel()
        state = .connected
        central.readStatus(peripheral)
        central.subscribe(peripheral)
    }

    fileprivate func handleFailure(_ peripheral: UUID) {
        guard peripheral == target else { return }
        retryTimer?.cancel()
        retryTimer = clock.schedule(after: Self.retryDelay) { [weak self] in
            guard let self, self.target == peripheral, self.connected == nil else { return }
            self.central.connect(peripheral)
        }
    }

    fileprivate func handleDisconnect(_ peripheral: UUID) {
        guard peripheral == target else { return }
        let wasConnected = connected == peripheral
        connected = nil
        resolvePending(false)
        if wasConnected { state = .disconnected(since: clock.now) }
        // Keep a connection attempt open so the box reconnects as soon as it is back.
        central.connect(peripheral)
    }

    fileprivate func handleData(_ bytes: [UInt8], from source: ValueSource, peripheral: UUID) {
        guard peripheral == connected else { return }
        let frames: [Frame]
        switch source {
        case .statusRead: frames = readAssembler.push(bytes)
        case .notification: frames = notifyAssembler.push(bytes)
        }
        for frame in frames {
            record(.incoming, frame.encode())
            guard let parsed = FridgeStatus.parse(frame) else { continue }
            status = parsed
            if parsed.version == .v1, let modeByte = frame.payload.last {
                legacyModeCodes = modeByte <= 1
            }
            if let current = pending, Self.confirms(current.command, parsed) {
                resolvePending(true)
            }
        }
    }

    fileprivate func handleWrite(_ bytes: [UInt8], to peripheral: UUID) {
        record(.outgoing, bytes)
    }

    private func record(_ direction: LogEntry.Direction, _ bytes: [UInt8]) {
        log.append(LogEntry(time: clock.now, direction: direction, bytes: bytes))
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
    }
}

private func hexByte(_ byte: UInt8) -> String {
    let digits = Array("0123456789ABCDEF")
    return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
}

/// Receives the central's events without making them part of the public API.
@MainActor
private final class DelegateProxy: BLECentralDelegate {
    weak var owner: FridgeConnection?

    func centralDidUpdateState(_ state: CentralState) { owner?.handleState(state) }
    func centralDidDiscover(_ advertisement: Advertisement) { owner?.handleDiscovery(advertisement) }
    func centralDidConnect(_ peripheral: UUID) { owner?.handleConnect(peripheral) }
    func centralDidFailToConnect(_ peripheral: UUID) { owner?.handleFailure(peripheral) }
    func centralDidDisconnect(_ peripheral: UUID) { owner?.handleDisconnect(peripheral) }
    func centralDidReceive(_ bytes: [UInt8], from source: ValueSource, peripheral: UUID) {
        owner?.handleData(bytes, from: source, peripheral: peripheral)
    }
    func centralDidWrite(_ bytes: [UInt8], to peripheral: UUID) { owner?.handleWrite(bytes, to: peripheral) }
}
