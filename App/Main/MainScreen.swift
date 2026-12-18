import FridgeBLE
import FridgeProtocol
import SwiftUI
import UIKit

/// What the main screen can ask for. The live screen forwards these to a
/// `CommandSender`; previews use empty closures.
struct MainActions {
    var setTarget: (Int) -> Void = { _ in }
    var setMode: (CoolingMode) -> Void = { _ in }
    var setProtection: (BatteryProtection) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var openSystemSettings: () -> Void = {}
    /// Use the saved cooler with this address key.
    var switchCooler: (String) -> Void = { _ in }
    var addCooler: () -> Void = {}
}

/// The main screen: temperature, target, quick picks, mode and battery protection.
struct MainScreen: View {
    let connection: FridgeConnection
    let presets: PresetStore
    let liveActivity: LiveActivityController?
    let onOpenSettings: () -> Void
    let onAddCooler: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var sender = CommandSender()

    init(
        connection: FridgeConnection,
        presets: PresetStore,
        liveActivity: LiveActivityController? = nil,
        onOpenSettings: @escaping () -> Void = {},
        onAddCooler: @escaping () -> Void = {}
    ) {
        self.connection = connection
        self.presets = presets
        self.liveActivity = liveActivity
        self.onOpenSettings = onOpenSettings
        self.onAddCooler = onAddCooler
    }

    var body: some View {
        MainContent(state: state, actions: actions)
            .onAppear(perform: bindSender)
            .onChange(of: ObjectIdentifier(connection)) { bindSender() }
            .onDisappear { sender.cancelUnsent() }
            .task(id: sender.noticeToken) {
                guard sender.notice != nil else { return }
                let token = sender.noticeToken
                try? await Task.sleep(for: .seconds(6))
                sender.dismissNotice(token: token)
            }
            // What was asked for belongs to the cooler that was in use.
            .onChange(of: connection.savedFridge?.key) { sender.coolerChanged() }
            .onChange(of: connection.state) { old, new in
                // Tell VoiceOver when the link runs into a problem; the card is easy to miss.
                guard LinkBadge(old) != LinkBadge(new) else { return }
                let reason = MainState.problem(for: LinkBadge(new))
                if let text = reason?.announcement { announce(text) }
            }
            .onChange(of: sender.noticeToken) {
                if let notice = sender.notice, notice.showsFailure {
                    announce(String(localized: notice.failureText))
                }
            }
    }

    private func bindSender() {
        let connection = connection
        let liveActivity = liveActivity
        sender.send = { command in
            let result = await connection.send(command)
            // A confirmed change of temperature or mode is the moment to start the cool-down
            // Live Activity: the app is in the foreground, and the box now has the new target.
            if result == .confirmed {
                switch command {
                case .setTemperature, .setMode: liveActivity?.userChangedSetting()
                case .setProtection: break
                }
            }
            return CommandSender.Delivery(result: result, sideEffect: connection.lastSideEffect)
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    private var state: MainState {
        let status = connection.status
        return MainState(
            current: status?.currentC,
            target: sender.pendingTarget ?? status?.targetC,
            mode: sender.pendingMode ?? status?.mode,
            protection: sender.pendingProtection ?? status?.protection,
            link: LinkBadge(connection.state),
            control: connection.control,
            readOnlyReason: connection.readOnlyReason,
            isSending: sender.isSending,
            notice: sender.notice,
            presets: presets.presets,
            controlTestRunning: connection.isControlTestRunning,
            coolerName: connection.savedFridge.map {
                CoolerNaming.displayName(of: $0, among: connection.savedFridges)
            },
            coolers: CoolerChoice.list(of: connection.savedFridges, current: connection.savedFridge),
            updatedAt: connection.statusReceivedAt
        )
    }

    private var actions: MainActions {
        MainActions(
            setTarget: { sender.setTarget($0) },
            setMode: { sender.setMode($0) },
            setProtection: { sender.setProtection($0) },
            openSettings: onOpenSettings,
            openSystemSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            },
            switchCooler: { key in
                if let cooler = connection.savedFridges.first(where: { $0.key == key }) {
                    connection.switchTo(cooler)
                }
            },
            addCooler: onAddCooler
        )
    }
}

/// The main screen as a pure function of `MainState`. It draws no background:
/// the root view puts the backdrop behind it.
struct MainContent: View {
    let state: MainState
    let actions: MainActions

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                header
                if hasNotes { notes }
                GlassEffectContainer {
                    VStack(spacing: 12) {
                        if let reason = state.disabledReason, reason.isLinkProblem {
                            LinkProblemCard(reason: reason, openSettings: actions.openSystemSettings)
                        }
                        temperatureCard
                        targetCard
                        modeCard
                        protectionCard
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(.smooth, value: state.notice)
        .animation(.smooth, value: state.isSending)
    }

    // MARK: Header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title
                Spacer(minLength: 8)
                trailing
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    title
                    Spacer(minLength: 8)
                    settingsButton
                }
                ConnectionBadge(link: state.link)
            }
        }
        .padding(.top, 8)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            coolerMenu
            Text(verbatim: "T3-01")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// The cooler's name. A tap opens the saved coolers, with a way to add one.
    private var coolerMenu: some View {
        Menu {
            ForEach(state.coolers) { cooler in
                Button {
                    actions.switchCooler(cooler.id)
                } label: {
                    if cooler.isCurrent {
                        Label { Text(verbatim: cooler.name) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: cooler.name)
                    }
                }
            }
            Divider()
            Button(action: actions.addCooler) {
                Label { Text(mainText("Legg til kjøleboks")) } icon: { Image(systemName: "plus") }
            }
            .accessibilityIdentifier("main.addCooler")
        } label: {
            HStack(spacing: 6) {
                coolerNameText
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(coolerNameText)
        .accessibilityHint(Text(mainText("Bytter kjøleboks eller legger til en ny")))
        .accessibilityIdentifier("main.coolerMenu")
    }

    private var coolerNameText: Text {
        if let name = state.coolerName { return Text(verbatim: name) }
        return Text(mainText("Kjøleboks"))
    }

    private var trailing: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ConnectionBadge(link: state.link)
                    // One line while it fits; if not, the other layout in `header` takes over.
                    .fixedSize(horizontal: true, vertical: false)
                settingsButton
            }
        }
    }

    private var settingsButton: some View {
        Button(action: actions.openSettings) {
            Image(systemName: "gearshape")
                .font(.body.weight(.semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityLabel(Text(mainText("Innstillinger")))
        .accessibilityIdentifier("main.settings")
    }

    // MARK: Notes

    /// The link problems have a card of their own; everything else is a line here.
    private var line: DisabledReason? {
        guard let reason = state.disabledReason, !reason.isLinkProblem else { return nil }
        return reason
    }

    private var hasNotes: Bool {
        line != nil || state.isSending || state.notice != nil
            || (state.control == .unverified && state.hasStatus && state.disabledReason == nil)
    }

    private var notes: some View {
        VStack(spacing: 6) {
            if let reason = line {
                NoteLine(symbol: reason.symbol, text: reason.explanation, tint: PtTheme.warning)
            } else if state.control == .unverified, state.hasStatus, state.disabledReason == nil {
                NoteLine(symbol: "questionmark.circle", text: mainText("Styring ikke bekreftet ennå"))
            }
            if state.isSending {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(mainText("Sender…"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            if let notice = state.notice {
                if notice.showsFailure {
                    NoteLine(symbol: "exclamationmark.circle", text: notice.failureText, tint: PtTheme.warning)
                }
                if notice.showsSwitch {
                    NoteLine(symbol: "info.circle", text: notice.switchText)
                }
            }
        }
    }

    // MARK: Cards

    private var temperatureCard: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(spacing: 20))
        return layout {
            TemperatureRing(current: state.current, target: state.target, isLive: state.isLive)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mainText("Mål"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: state.target.map { "\($0) °C" } ?? "– °C")
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                }
                Text(state.statusLine?.title ?? state.link.placeholder)
                    .font(.subheadline)
                    .foregroundStyle(state.isLive ? (state.statusLine?.tint ?? .secondary) : .secondary)
                readingAge
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    /// "Updated 3 min ago" once the numbers are more than a minute old, so an old reading is
    /// never taken for a current one. Redrawn every few seconds from then on, not before.
    @ViewBuilder private var readingAge: some View {
        if let updatedAt = state.updatedAt, state.hasStatus {
            TimelineView(ReadingAgeSchedule(updatedAt: updatedAt)) { context in
                if let minutes = ReadingAge.minutes(since: updatedAt, now: context.date) {
                    Text(verbatim: readingAgeText(minutes: minutes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var targetCard: some View {
        let target = state.target
        return GlassCard(title: mainText("Innstilt temperatur")) {
            HStack {
                stepButton(symbol: "minus", label: mainText("Senk temperaturen"), delta: -1)
                Spacer(minLength: 8)
                Text(verbatim: target.map { "\($0) °C" } ?? "– °C")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .accessibilityLabel(Text(verbatim: target.map { spokenDegrees($0) } ?? ""))
                Spacer(minLength: 8)
                stepButton(symbol: "plus", label: mainText("Øk temperaturen"), delta: 1)
            }
            PresetChips(
                presets: state.presets,
                selected: target,
                isEnabled: state.controlsEnabled,
                pick: { actions.setTarget($0.targetC) }
            )
        }
    }

    private func stepButton(symbol: String, label: LocalizedStringResource, delta: Int) -> some View {
        let target = state.target
        let next = target.map { MainMetrics.clamped($0 + delta) }
        let atLimit = next == target
        return Button {
            if let next { actions.setTarget(next) }
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .disabled(!state.controlsEnabled || atLimit)
        .accessibilityLabel(Text(label))
    }

    private var modeCard: some View {
        GlassCard(title: mainText("Modus")) {
            ChoicePicker(
                title: mainText("Modus"),
                options: [
                    ChoicePicker<CoolingMode>.Option(value: CoolingMode.eco, label: Text(verbatim: "ECO")),
                    ChoicePicker<CoolingMode>.Option(value: CoolingMode.max, label: Text(verbatim: "MAX")),
                ],
                selection: modeBinding
            )
            .disabled(!state.controlsEnabled || state.mode == nil)
            if let mode = state.mode {
                Text(mode == .eco
                    ? mainText("Stillere og bruker mindre strøm.")
                    : mainText("Kjøler raskest, bruker mer strøm."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var protectionCard: some View {
        GlassCard(title: mainText("Batterivern")) {
            ChoicePicker(
                title: mainText("Batterivern"),
                options: [BatteryProtection.low, .medium, .high].map {
                    ChoicePicker<BatteryProtection>.Option(value: $0, label: Text($0.title))
                },
                selection: protectionBinding
            )
            .disabled(!state.controlsEnabled || state.protection == nil)
            Text(mainText("Slår av boksen før bilbatteriet blir for lavt."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var modeBinding: Binding<CoolingMode?> {
        Binding(
            get: { state.mode },
            set: { if let mode = $0, mode != state.mode { actions.setMode(mode) } }
        )
    }

    private var protectionBinding: Binding<BatteryProtection?> {
        Binding(
            get: { state.protection },
            set: { if let level = $0, level != state.protection { actions.setProtection(level) } }
        )
    }
}

/// When the age line is redrawn: once when the reading turns a minute old, then every
/// `interval` seconds. A fresh reading is not redrawn for nothing.
struct ReadingAgeSchedule: TimelineSchedule {
    static let interval: TimeInterval = 15
    let updatedAt: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> UnfoldSequence<Date, (Date?, Bool)> {
        let shownFrom = updatedAt.addingTimeInterval(ReadingAge.showAfter)
        return sequence(first: startDate) { date in
            date < shownFrom ? shownFrom : date.addingTimeInterval(Self.interval)
        }
    }
}

// MARK: Previews

private extension MainState {
    static func sample(
        current: Int? = 5,
        target: Int? = 2,
        mode: CoolingMode? = .eco,
        protection: BatteryProtection? = .low,
        link: LinkBadge = .connected,
        control: ControlState = .verified,
        readOnlyReason: ReadOnlyReason? = nil,
        isSending: Bool = false,
        notice: CommandSender.Notice? = nil,
        controlTestRunning: Bool = false,
        coolerName: String? = nil,
        coolers: [CoolerChoice] = [],
        updatedAt: Date? = nil
    ) -> MainState {
        MainState(
            current: current, target: target, mode: mode, protection: protection,
            link: link, control: control, readOnlyReason: readOnlyReason,
            isSending: isSending, notice: notice, presets: PresetStore.defaultPresets,
            controlTestRunning: controlTestRunning, coolerName: coolerName, coolers: coolers,
            updatedAt: updatedAt
        )
    }
}

private struct MainPreview: View {
    let state: MainState

    var body: some View {
        ZStack {
            PtBackdrop()
            MainContent(state: state, actions: MainActions())
        }
        .preferredColorScheme(.dark)
    }
}

#Preview("Cooling down") { MainPreview(state: .sample()) }
#Preview("Holding, unverified") { MainPreview(state: .sample(current: 2, control: .unverified)) }
#Preview("Read-only") {
    MainPreview(state: .sample(control: .readOnly, readOnlyReason: .unconfirmed))
}
#Preview("Sending, side effect") {
    MainPreview(state: .sample(isSending: true, notice: .switchedToMax))
}
#Preview("Failed after switch") { MainPreview(state: .sample(notice: .failedAfterSwitchToMax)) }
#Preview("No status yet") {
    MainPreview(state: .sample(
        current: nil, target: nil, mode: nil, protection: nil, link: .connecting, control: .unverified
    ))
}
#Preview("Busy, no status") {
    MainPreview(state: .sample(current: nil, target: nil, mode: nil, protection: nil, link: .busy, control: .unverified))
}
#Preview("No permission") {
    MainPreview(state: .sample(current: nil, target: nil, mode: nil, protection: nil, link: .unauthorized, control: .unverified))
}
private let twoCoolers = [
    CoolerChoice(id: "0A1B2C3D4E5F", name: "Cooler One", isCurrent: true),
    CoolerChoice(id: "0F1E2D3C4B5A", name: "Cooler Two", isCurrent: false),
]
#Preview("Two coolers") { MainPreview(state: .sample(coolerName: "Cooler One", coolers: twoCoolers)) }
#Preview("Two coolers, large text") {
    MainPreview(state: .sample(coolerName: "A Long Name For The Cooler", coolers: twoCoolers))
        .dynamicTypeSize(.accessibility2)
}
#Preview("Control test running") { MainPreview(state: .sample(controlTestRunning: true)) }
#Preview("Link lost, stale status") { MainPreview(state: .sample(link: .disconnected)) }
#Preview("Old reading") {
    MainPreview(state: .sample(link: .disconnected, updatedAt: Date().addingTimeInterval(-180)))
}
#Preview("Busy, large text") {
    MainPreview(state: .sample(link: .busy)).dynamicTypeSize(.accessibility2)
}
