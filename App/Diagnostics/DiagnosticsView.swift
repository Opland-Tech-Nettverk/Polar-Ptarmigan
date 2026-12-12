import FridgeBLE
import FridgeProtocol
import SwiftUI

/// Hidden diagnostics page: connection facts, the in-app control test and the frame log.
///
/// The entry point (five taps on the model line in settings) is wired elsewhere.
struct DiagnosticsView: View {
    let connection: FridgeConnection
    @State private var test: ControlTest
    /// Off by default: the shared log then holds only the last four digits of the address.
    @State private var includeFullAddress = false

    init(connection: FridgeConnection) {
        self.connection = connection
        _test = State(initialValue: ControlTest(connection: connection))
    }

    var body: some View {
        ZStack {
            DiagnosticsBackground()
            ScrollView {
                GlassEffectContainer(spacing: 16) {
                    VStack(spacing: 16) {
                        headerCard
                        testCard
                        logCard
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(Text("Diagnostikk", tableName: "Diagnostics"))
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
    }

    // MARK: Header

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tilstand", tableName: "Diagnostics")
                .font(.headline)
            row("Tilkobling", DiagnosticsLabels.connection(connection.state))
            row("Boks", connection.savedFridge?.name ?? "–")
            row("MAC-adresse", connection.savedFridge.map { DiagnosticsFormatter.fullHex($0.mac) } ?? "–")
            row("Protokollversjon", DiagnosticsLabels.protocolVersion(connection.status))
            row("Styring", DiagnosticsLabels.control(connection.control, reason: connection.readOnlyReason))
            row("Appversjon", Self.appVersion)
        }
        .modifier(DiagnosticsCard())
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title, tableName: "Diagnostics")
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    // MARK: Control test

    private var testCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Test styring", tableName: "Diagnostics")
                .font(.headline)
            Text(
                "Bytter til motsatt modus og tilbake igjen, og sjekker at boksen følger med. Da vet vi at MAC-adressen fra navnet stemmer.",
                tableName: "Diagnostics"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)

            Button {
                Task { await test.run() }
            } label: {
                HStack(spacing: 8) {
                    if test.isRunning {
                        ProgressView()
                        Text("Tester …", tableName: "Diagnostics")
                    } else {
                        Text("Test styring", tableName: "Diagnostics")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(test.isRunning || test.availability != .ready)

            if let reason = DiagnosticsLabels.unavailable(test.availability), !test.isRunning {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !test.steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(test.steps) { step in
                        Text(DiagnosticsLabels.step(step))
                            .font(.subheadline.monospacedDigit())
                    }
                }
                .accessibilityElement(children: .contain)
            }

            if let outcome = test.outcome {
                outcomeView(outcome)
            }
        }
        .modifier(DiagnosticsCard())
    }

    @ViewBuilder
    private func outcomeView(_ outcome: ControlTest.Outcome) -> some View {
        switch outcome {
        case .confirmed:
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text("Styring bekreftet – MAC-adressen er riktig", tableName: "Diagnostics")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                }
                .foregroundStyle(.green)
                .font(.subheadline.weight(.semibold))
                if test.steps.last?.kind == .restored, test.steps.last?.confirmed == false {
                    Text(
                        "Boksen kom ikke tilbake til opprinnelig modus. Sett modus tilbake selv i hovedvisningen.",
                        tableName: "Diagnostics"
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }
            }
        case .notConfirmed:
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(
                        "Boksen svarte ikke på kommandoen. MAC-adressen fra navnet ser ikke ut til å stemme.",
                        tableName: "Diagnostics")
                } icon: {
                    Image(systemName: "xmark.circle.fill")
                }
                .foregroundStyle(.red)
                .font(.subheadline.weight(.semibold))
                Text("Trykk «Del logg» under og send loggen, så kan feilen finnes.", tableName: "Diagnostics")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .interrupted:
            Label {
                Text("Forbindelsen ble brutt under testen. Prøv igjen når boksen er tilkoblet.", tableName: "Diagnostics")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(.orange)
            .font(.subheadline.weight(.semibold))
        }
    }

    // MARK: Log

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Logg", tableName: "Diagnostics")
                    .font(.headline)
                Spacer()
                ShareLink(
                    item: exportText,
                    subject: Text("Ptarmigan diagnostikklogg", tableName: "Diagnostics")
                ) {
                    Label {
                        Text("Del logg", tableName: "Diagnostics")
                    } icon: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .buttonStyle(.bordered)
            }

            Toggle(isOn: $includeFullAddress) {
                Text("Ta med full adresse", tableName: "Diagnostics")
            }
            .font(.subheadline)
            Group {
                if includeFullAddress {
                    Text("Den delte loggen har hele adressen. Send den bare privat til utvikleren.", tableName: "Diagnostics")
                } else {
                    Text("Den delte loggen viser bare de siste fire sifrene i adressen.", tableName: "Diagnostics")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            let entries = Array(connection.log.suffix(FridgeConnection.logLimit).reversed())
            if entries.isEmpty {
                Text("Ingen oppføringer ennå.", tableName: "Diagnostics")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        LogRow(entry: entry)
                    }
                }
            }
        }
        .modifier(DiagnosticsCard())
    }

    private var exportText: String {
        DiagnosticsFormatter.exportText(
            appVersion: Self.appVersion,
            state: connection.state,
            status: connection.status,
            control: connection.control,
            readOnlyReason: connection.readOnlyReason,
            boxName: connection.savedFridge?.name,
            mac: connection.savedFridge?.mac,
            entries: connection.log,
            includeFullAddress: includeFullAddress
        )
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

// MARK: Log row

private struct LogRow: View {
    let entry: LogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(DiagnosticsFormatter.time(entry.time))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(DiagnosticsLabels.direction(entry.direction))
                    .fontWeight(.semibold)
                    .foregroundStyle(color)
            }
            .font(.caption)
            if !entry.bytes.isEmpty {
                Text(DiagnosticsFormatter.hex(entry.bytes))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            if let note = entry.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var color: Color {
        switch entry.direction {
        case .incoming: .cyan
        case .outgoing: .mint
        case .event: .orange
        }
    }

    private var accessibilityText: String {
        var parts = [DiagnosticsFormatter.time(entry.time), DiagnosticsLabels.direction(entry.direction)]
        if !entry.bytes.isEmpty {
            parts.append(String(localized: "\(String(entry.bytes.count)) byte", table: "Diagnostics"))
        }
        if let note = entry.note { parts.append(note) }
        return parts.joined(separator: ", ")
    }
}

// MARK: Look

/// One glass card. Cards never hold other glass: buttons inside use plain styles.
private struct DiagnosticsCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

/// The calm dark background with a faint cold light, below the glass.
private struct DiagnosticsBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0x0B / 255, green: 0x0F / 255, blue: 0x15 / 255)
            RadialGradient(
                colors: [Color(red: 0.35, green: 0.70, blue: 1.0).opacity(0.18), .clear],
                center: .init(x: 0.5, y: 0.1),
                startRadius: 0,
                endRadius: 360
            )
        }
        .ignoresSafeArea()
    }
}
