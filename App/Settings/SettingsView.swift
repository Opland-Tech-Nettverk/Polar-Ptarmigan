import FridgeAlerts
import FridgeBLE
import FridgeProtocol
import SwiftUI
import UIKit

/// Settings: alerts, quick picks, the saved coolers, the one in use, and about. Pushed from the
/// gear on the main screen.
///
/// Cards are glass; the rows inside them are plain, so there is never glass on glass.
/// The hidden entry to diagnostics is five quick taps on the model line (see
/// `TapSequenceDetector`), which VoiceOver users reach as the "Diagnostikk" action.
struct SettingsView: View {
    let connection: FridgeConnection
    let presets: PresetStore
    let alerts: AlertCoordinator
    let notifier: Notifier
    let liveActivity: LiveActivityController
    let onOpenDiagnostics: () -> Void
    let onAddCooler: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization: NotificationAuthorization = .allowed
    @State private var activitiesAllowed = true
    /// The cooler being given a name, and what is typed so far.
    @State private var renaming: CoolerChoice?
    @State private var nameDraft = ""
    /// The cooler the user is asked to confirm forgetting.
    @State private var forgetting: CoolerChoice?
    @State private var taps = TapSequenceDetector()
    /// Counts resets of the quick picks, so a name being edited gives way to the defaults.
    @State private var presetResets = 0

    static let repositoryURL = URL(string: "https://github.com/Opland-Tech-Nettverk/Polar-Ptarmigan")!

    init(
        connection: FridgeConnection,
        presets: PresetStore,
        alerts: AlertCoordinator,
        notifier: Notifier,
        liveActivity: LiveActivityController,
        onOpenDiagnostics: @escaping () -> Void = {},
        onAddCooler: @escaping () -> Void = {}
    ) {
        self.connection = connection
        self.presets = presets
        self.alerts = alerts
        self.notifier = notifier
        self.liveActivity = liveActivity
        self.onOpenDiagnostics = onOpenDiagnostics
        self.onAddCooler = onAddCooler
    }

    var body: some View {
        ScrollView {
            GlassEffectContainer {
                VStack(alignment: .leading, spacing: 12) {
                    alertsSection
                    liveActivitySection
                    presetsSection
                    coolersSection
                    boxSection
                    aboutSection
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background { PtBackdrop() }
        .navigationTitle(Text("Innstillinger", tableName: "Settings"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            activitiesAllowed = liveActivity.systemAllows
            await refreshAuthorization(askingIfUndecided: true)
        }
        // The user may have changed the permission in the system's Settings.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                activitiesAllowed = liveActivity.systemAllows
                Task { await refreshAuthorization(askingIfUndecided: true) }
            }
        }
        .confirmationDialog(
            Text("Glem kjøleboksen?", tableName: "Settings"),
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
            titleVisibility: .visible,
            presenting: forgetting
        ) { cooler in
            Button(role: .destructive) {
                if let saved = savedCooler(cooler.id) { connection.forget(saved) }
            } label: {
                Text("Glem \(cooler.name)", tableName: "Settings")
            }
            Button(role: .cancel) {} label: {
                Text("Avbryt", tableName: "Settings")
            }
        } message: { _ in
            Text(
                "Appen kobler ikke til denne kjøleboksen igjen før du legger den til på nytt.",
                tableName: "Settings"
            )
        }
        .alert(
            Text("Gi nytt navn", tableName: "Settings"),
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
        ) {
            TextField(text: $nameDraft) {
                Text("Navn", tableName: "Settings")
            }
            Button(role: .cancel) {} label: {
                Text("Avbryt", tableName: "Settings")
            }
            Button {
                if let cooler = renaming, let saved = savedCooler(cooler.id) {
                    connection.rename(saved, to: nameDraft)
                }
            } label: {
                Text("Lagre", tableName: "Settings")
            }
        } message: {
            Text(
                "Navnet vises på hovedskjermen, i varsler og på låseskjermen. Et tomt navn gir boksen standardnavnet tilbake.",
                tableName: "Settings"
            )
        }
    }

    private func savedCooler(_ key: String) -> SavedFridge? {
        connection.savedFridges.first { $0.key == key }
    }

    // MARK: Alerts

    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: Text("Varsler", tableName: "Settings"))
            SettingsCard {
                ForEach(Array(AlertKind.allCases.enumerated()), id: \.element) { index, kind in
                    if index > 0 { Divider() }
                    alertRow(kind)
                }
                if NotificationHint.isShown(authorization: authorization, enabled: alerts.enabled) {
                    Divider()
                    notificationHint
                }
            }
        }
    }

    private func alertRow(_ kind: AlertKind) -> some View {
        Toggle(isOn: binding(for: kind)) {
            VStack(alignment: .leading, spacing: 2) {
                kind.title
                    .font(.body)
                kind.detail
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .tint(PtTheme.success)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
    }

    private var notificationHint: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(
                    "Varsler er slått av for \(FridgeDisplay.appName). Slå dem på i Innstillinger, ellers får du ikke beskjed.",
                    tableName: "Settings"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "bell.slash")
                    .foregroundStyle(PtTheme.warning)
            }
            Button(action: openNotificationSettings) {
                Text("Åpne Innstillinger", tableName: "Settings")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func binding(for kind: AlertKind) -> Binding<Bool> {
        Binding(
            get: { alerts.enabled.contains(kind) },
            set: { isOn in
                if isOn {
                    alerts.enabled.insert(kind)
                    // Turning an alert on is the moment to ask for permission.
                    Task {
                        await notifier.requestAuthorizationIfNeeded()
                        await refreshAuthorization()
                    }
                } else {
                    alerts.enabled.remove(kind)
                }
            }
        )
    }

    /// Reads what the user has decided about notifications. While nothing is decided, and an
    /// alert is on, it also asks, so the prompt does not wait for the first alert to be missed.
    private func refreshAuthorization(askingIfUndecided: Bool = false) async {
        authorization = await notifier.authorization()
        if askingIfUndecided, authorization == .notDetermined {
            await alerts.requestAuthorizationIfWanted()
            authorization = await notifier.authorization()
        }
    }

    private func openNotificationSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }

    // MARK: Live Activity

    private var liveActivitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: Text("Låseskjerm", tableName: "Settings"))
            SettingsCard {
                Toggle(isOn: Bindable(liveActivity).isEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Live Activity under nedkjøling", tableName: "Settings")
                            .font(.body)
                        Text("Viser temperaturen på låseskjermen mens boksen kjøler ned", tableName: "Settings")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(PtTheme.success)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                if liveActivity.isEnabled, !activitiesAllowed {
                    Divider()
                    liveActivityHint
                }
            }
        }
    }

    private var liveActivityHint: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(
                    "Live Activities er slått av for \(FridgeDisplay.appName). Slå dem på i Innstillinger for å se nedkjølingen på låseskjermen.",
                    tableName: "Settings"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "lock.display")
                    .foregroundStyle(PtTheme.warning)
            }
            Button(action: openAppSettings) {
                Text("Åpne Innstillinger", tableName: "Settings")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    // MARK: Quick picks

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: Text("Hurtigvalg", tableName: "Settings"))
            SettingsCard {
                ForEach(presets.presets) { preset in
                    PresetRow(preset: preset, resets: presetResets) { updated in update(updated) }
                    Divider()
                }
                Button {
                    // Tells the rows to drop what is being typed first, so it cannot overwrite the defaults.
                    presetResets += 1
                    presets.resetToDefaults()
                } label: {
                    Text("Tilbakestill til standard", tableName: "Settings")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PtTheme.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .disabled(!PresetEditing.differsFromDefaults(presets.presets))
            }
        }
    }

    private func update(_ preset: Preset) {
        guard let index = presets.presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets.presets[index] = preset
    }

    // MARK: The coolers

    private var coolerChoices: [CoolerChoice] {
        CoolerChoice.list(of: connection.savedFridges, current: connection.savedFridge)
    }

    private var coolersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: Text("Kjølebokser", tableName: "Settings"))
            SettingsCard {
                ForEach(coolerChoices) { cooler in
                    coolerRow(cooler)
                    Divider()
                }
                Button(action: onAddCooler) {
                    Label {
                        Text("Legg til kjøleboks", tableName: "Settings")
                    } icon: {
                        Image(systemName: "plus")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PtTheme.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
            }
        }
    }

    /// A cooler's name, what it is doing if it is the one in use, and a menu to rename or forget it.
    private func coolerRow(_ cooler: CoolerChoice) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: cooler.name)
                    .font(.body)
                if cooler.isCurrent {
                    Text(connection.state.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Menu {
                Button {
                    nameDraft = savedCooler(cooler.id)?.nickname ?? ""
                    renaming = cooler
                } label: {
                    Label { Text("Gi nytt navn", tableName: "Settings") } icon: { Image(systemName: "pencil") }
                }
                Button(role: .destructive) {
                    forgetting = cooler
                } label: {
                    Label { Text("Glem", tableName: "Settings") } icon: { Image(systemName: "trash") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Valg for \(cooler.name)", tableName: "Settings"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
    }

    // MARK: The box in use

    private var boxSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: boxTitle)
            SettingsCard {
                modelRow
                Divider()
                ValueRow(
                    title: Text("Tilkobling", tableName: "Settings"),
                    value: connection.state.statusText
                )
            }
        }
    }

    /// The name of the cooler in use, over what is known about it.
    private var boxTitle: Text {
        guard let cooler = connection.savedFridge else { return Text("Kjøleboksen", tableName: "Settings") }
        return Text(verbatim: CoolerNaming.displayName(of: cooler, among: connection.savedFridges))
    }

    /// "T3-01 · protokoll v1", or just "T3-01" while the protocol version is not known.
    private var modelText: String {
        guard let number = ModelLine.protocolNumber(connection.status?.version) else {
            return String(localized: "T3-01", table: "Settings")
        }
        return String(localized: "T3-01 · protokoll v\(number)", table: "Settings")
    }

    /// The model line. Five quick taps open diagnostics; VoiceOver gets an action for it.
    private var modelRow: some View {
        ValueRow(
            title: Text("Modell", tableName: "Settings"),
            value: modelText
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if taps.tap(at: Date()) { onOpenDiagnostics() }
        }
        .accessibilityAction(named: Text("Diagnostikk", tableName: "Settings")) {
            onOpenDiagnostics()
        }
    }

    // MARK: About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: Text("Om appen", tableName: "Settings"))
            SettingsCard {
                ValueRow(title: Text("Versjon", tableName: "Settings"), value: AppVersion.text())
                Divider()
                HStack {
                    Text("Kildekode", tableName: "Settings")
                    Spacer(minLength: 8)
                    Link(destination: Self.repositoryURL) {
                        Text(verbatim: "GitHub")
                    }
                }
                .font(.body)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isLink)
                Divider()
                ValueRow(title: Text("Lisens", tableName: "Settings"), value: "PolyForm Strict 1.0.0")
            }
        }
    }

}

// MARK: - Alert texts

private extension AlertKind {
    var title: Text {
        switch self {
        case .tooWarm: Text("Varsle hvis det blir for varmt", tableName: "Settings")
        case .targetReached: Text("Varsle når målet er nådd", tableName: "Settings")
        case .connectionLost: Text("Varsle hvis forbindelsen brytes", tableName: "Settings")
        }
    }

    var detail: Text {
        switch self {
        case .tooWarm: Text("Når temperaturen er 3 °C over målet i 10 min", tableName: "Settings")
        case .targetReached: Text("Fint når du har lagt inn varm mat eller drikke", tableName: "Settings")
        case .connectionLost: Text("For eksempel hvis 12 V-uttaket slår seg av", tableName: "Settings")
        }
    }
}

// MARK: - Pieces

private struct SectionHeader: View {
    let title: Text

    var body: some View {
        title
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A glass card around rows. The rows draw no background of their own.
private struct SettingsCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

/// A title on the left and a value on the right. At large text sizes they stack.
private struct ValueRow: View {
    let title: Text
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                title
                Spacer(minLength: 8)
                Text(value)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                title
                Text(value)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.body)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One quick pick: a name field and a stepper for the temperature.
///
/// The name is edited in a draft and kept when the user is done (return, leaving the field,
/// leaving the screen), so an empty or half-typed name never reaches the main screen.
private struct PresetRow: View {
    let preset: Preset
    /// Goes up whenever the quick picks are reset; the draft then gives way to the new name.
    let resets: Int
    let onChange: (Preset) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: String
    @FocusState private var isEditing: Bool

    init(preset: Preset, resets: Int, onChange: @escaping (Preset) -> Void) {
        self.preset = preset
        self.resets = resets
        self.onChange = onChange
        _draft = State(initialValue: preset.name)
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            TextField(text: $draft) {
                Text("Navn", tableName: "Settings")
            }
            .focused($isEditing)
            .submitLabel(.done)
            .onSubmit(commit)
            .onChange(of: draft) { _, new in
                if new.count > PresetEditing.maxNameLength {
                    draft = String(new.prefix(PresetEditing.maxNameLength))
                }
            }
            .onChange(of: isEditing) { _, editing in
                if !editing { commit() }
            }
            .accessibilityLabel(Text("Navn på hurtigvalg", tableName: "Settings"))
            Stepper(value: temperature, in: MainMetrics.temperatureRange) {
                Text(verbatim: "\(preset.targetC) °C")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
            .accessibilityLabel(Text("Temperatur for \(preset.name)", tableName: "Settings"))
            .accessibilityValue(spokenDegrees(preset.targetC))
        }
        .font(.body)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        // A reset from outside, or a name the store changed, replaces the draft.
        .onChange(of: preset.name) { _, new in
            if !isEditing { draft = new }
        }
        .onChange(of: resets) {
            isEditing = false
            draft = preset.name
        }
        .onDisappear(perform: commit)
    }

    private var temperature: Binding<Int> {
        Binding(
            get: { preset.targetC },
            set: { value in
                var changed = preset
                changed.targetC = PresetEditing.temperature(value)
                onChange(changed)
            }
        )
    }

    private func commit() {
        let name = PresetEditing.committedName(draft, previous: preset.name)
        draft = name
        guard name != preset.name else { return }
        var changed = preset
        changed.name = name
        onChange(changed)
    }
}
