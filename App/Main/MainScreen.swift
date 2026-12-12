import FridgeBLE
import FridgeProtocol
import SwiftUI

/// What the main screen can ask for. The live screen forwards these to a
/// `CommandSender`; previews use empty closures.
struct MainActions {
    var setTarget: (Int) -> Void = { _ in }
    var setMode: (CoolingMode) -> Void = { _ in }
    var setProtection: (BatteryProtection) -> Void = { _ in }
    var openSettings: () -> Void = {}
}

/// The main screen: temperature, target, quick picks, mode and battery protection.
struct MainScreen: View {
    let connection: FridgeConnection
    let presets: PresetStore
    let onOpenSettings: () -> Void

    @State private var sender: CommandSender

    init(connection: FridgeConnection, presets: PresetStore, onOpenSettings: @escaping () -> Void = {}) {
        self.connection = connection
        self.presets = presets
        self.onOpenSettings = onOpenSettings
        _sender = State(initialValue: CommandSender(
            send: { await connection.send($0) },
            sideEffect: { connection.lastSideEffect }
        ))
    }

    var body: some View {
        MainContent(state: state, actions: actions)
            .task(id: sender.noticeToken) {
                guard sender.notice != nil else { return }
                let token = sender.noticeToken
                try? await Task.sleep(for: .seconds(6))
                sender.dismissNotice(token: token)
            }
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
            presets: presets.presets
        )
    }

    private var actions: MainActions {
        MainActions(
            setTarget: { sender.setTarget($0) },
            setMode: { sender.setMode($0) },
            setProtection: { sender.setProtection($0) },
            openSettings: onOpenSettings
        )
    }
}

/// The main screen as a pure function of `MainState`.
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
                        temperatureCard
                        targetCard
                        modeCard
                        protectionCard
                    }
                }
                .opacity(state.disabledReason == nil ? 1 : 0.75)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background { MainBackground() }
        .preferredColorScheme(.dark)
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
            Text(mainText("Kjøleboks"))
                .font(.system(.title, design: .rounded, weight: .bold))
            Text(verbatim: "T3-01")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var trailing: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ConnectionBadge(link: state.link)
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
    }

    // MARK: Notes

    private var hasNotes: Bool {
        state.disabledReason != nil || state.isSending || state.notice != nil
            || (state.control == .unverified && state.hasStatus)
    }

    private var notes: some View {
        VStack(spacing: 6) {
            if let reason = state.disabledReason {
                NoteLine(symbol: "lock", text: reason.explanation, tint: MainPalette.orange)
            } else if state.control == .unverified, state.hasStatus {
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
                switch notice {
                case .failed:
                    NoteLine(symbol: "exclamationmark.circle", text: notice.text, tint: MainPalette.orange)
                case .switchedToMax:
                    NoteLine(symbol: "info.circle", text: notice.text)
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
            TemperatureRing(current: state.current, target: state.target)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mainText("Mål"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: state.target.map { "\($0) °C" } ?? "– °C")
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                }
                Text(state.statusLine?.title ?? mainText("Henter status…"))
                    .font(.subheadline)
                    .foregroundStyle(state.statusLine?.tint ?? .secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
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
                    .accessibilityLabel(Text(verbatim: target.map(spokenDegrees) ?? ""))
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
            Picker(selection: modeBinding) {
                Text(verbatim: "ECO").tag(Optional(CoolingMode.eco))
                Text(verbatim: "MAX").tag(Optional(CoolingMode.max))
            } label: {
                Text(mainText("Modus"))
            }
            .pickerStyle(.segmented)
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
            Picker(selection: protectionBinding) {
                ForEach([BatteryProtection.low, .medium, .high], id: \.rawValue) { level in
                    Text(level.title).tag(Optional(level))
                }
            } label: {
                Text(mainText("Batterivern"))
            }
            .pickerStyle(.segmented)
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
        notice: CommandSender.Notice? = nil
    ) -> MainState {
        MainState(
            current: current, target: target, mode: mode, protection: protection,
            link: link, control: control, readOnlyReason: readOnlyReason,
            isSending: isSending, notice: notice, presets: PresetStore.defaultPresets
        )
    }
}

#Preview("Cooling down") {
    MainContent(state: .sample(), actions: MainActions())
}

#Preview("Holding, unverified") {
    MainContent(state: .sample(current: 2, control: .unverified), actions: MainActions())
}

#Preview("Read-only") {
    MainContent(
        state: .sample(control: .readOnly, readOnlyReason: .unconfirmed),
        actions: MainActions()
    )
}

#Preview("Sending, side effect") {
    MainContent(state: .sample(isSending: true, notice: .switchedToMax), actions: MainActions())
}

#Preview("No status yet") {
    MainContent(
        state: .sample(current: nil, target: nil, mode: nil, protection: nil, link: .connecting, control: .unverified),
        actions: MainActions()
    )
}

#Preview("Busy, large text") {
    MainContent(state: .sample(link: .busy), actions: MainActions())
        .dynamicTypeSize(.accessibility2)
}
