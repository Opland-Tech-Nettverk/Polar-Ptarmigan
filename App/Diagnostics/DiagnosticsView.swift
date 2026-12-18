import FridgeBLE
import FridgeProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Hidden diagnostics page: connection facts, the in-app control test and the frame log.
///
/// It is opened from the settings screen: five quick taps on the model line, or the
/// "Diagnostikk" accessibility action on that line.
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
                // Plain cards that never morph into each other, so no glass container.
                VStack(spacing: 16) {
                    headerCard
                    testCard
                    logCard
                }
                .padding(16)
            }
        }
        .navigationTitle(Text("Diagnostikk", tableName: "Diagnostics"))
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(.dark)
        .onChange(of: test.outcome) { _, outcome in
            guard let outcome else { return }
            AccessibilityNotification.Announcement(DiagnosticsLabels.outcome(outcome)).post()
        }
    }

    // MARK: Header

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tilstand", tableName: "Diagnostics")
                .font(.headline)
            row("Tilkobling", DiagnosticsLabels.connection(connection.state))
            coolerRow
            row("MAC-adresse", connection.savedFridge.map { DiagnosticsFormatter.fullHex($0.mac) } ?? "–")
            row("Protokollversjon", DiagnosticsLabels.protocolVersion(connection.status))
            row("Styring", DiagnosticsLabels.control(connection.control, reason: connection.readOnlyReason))
            row(
                "Bakgrunnsoppdatering",
                DiagnosticsLabels.backgroundUpdates(
                    state: connection.state, isPollingStatus: connection.isPollingStatus,
                    reconnectPaused: connection.isBackgroundReconnectPaused))
            row("Appversjon", Self.appVersion)
        }
        .modifier(DiagnosticsCard())
    }

    /// The cooler's own name, with the name it advertises underneath.
    private var coolerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Boks", tableName: "Diagnostics")
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if let cooler = connection.savedFridge {
                    Text(verbatim: CoolerNaming.displayName(of: cooler, among: connection.savedFridges))
                    Text(verbatim: cooler.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "–")
                }
            }
            .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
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
                            .accessibilityLabel(DiagnosticsLabels.spokenStep(step))
                    }
                }
                .accessibilityElement(children: .contain)
            }

            if let outcome = test.outcome {
                outcomeView(outcome)
            }
            if let mode = test.possiblyLeftIn, !test.isRunning {
                Label {
                    Text(DiagnosticsLabels.leftInMode(mode))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        }
        .modifier(DiagnosticsCard())
    }

    @ViewBuilder
    private func outcomeView(_ outcome: ControlTest.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(DiagnosticsLabels.outcome(outcome))
            } icon: {
                Image(systemName: outcomeSymbol(outcome))
            }
            .foregroundStyle(outcomeColor(outcome))
            .font(.subheadline.weight(.semibold))
            if outcome == .notConfirmed || outcome == .inconclusive {
                Text("Trykk «Del logg» under og send loggen, så kan feilen finnes.", tableName: "Diagnostics")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func outcomeSymbol(_ outcome: ControlTest.Outcome) -> String {
        switch outcome {
        case .confirmed: "checkmark.circle.fill"
        case .notConfirmed: "xmark.circle.fill"
        case .inconclusive, .notSent, .interrupted, .noCommandCharacteristic: "exclamationmark.triangle.fill"
        }
    }

    private func outcomeColor(_ outcome: ControlTest.Outcome) -> Color {
        switch outcome {
        case .confirmed: .green
        case .notConfirmed: .red
        case .inconclusive, .notSent, .interrupted, .noCommandCharacteristic: .orange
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
                    item: logExport,
                    preview: SharePreview(String(localized: "Ptarmigan diagnostikklogg", table: "Diagnostics"))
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

            let rows = logRows
            if rows.isEmpty {
                Text("Ingen oppføringer ennå.", tableName: "Diagnostics")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        LogRow(entry: row.entry)
                    }
                }
            }
        }
        .modifier(DiagnosticsCard())
    }

    private struct IdentifiedEntry: Identifiable {
        let id: Int
        let entry: LogEntry
    }

    /// The last entries, newest first. Each keeps its number when older ones are dropped.
    private var logRows: [IdentifiedEntry] {
        let log = connection.log.suffix(FridgeConnection.logLimit)
        let first = connection.logTotal - log.count
        return log.enumerated().reversed().map { IdentifiedEntry(id: first + $0.offset, entry: $0.element) }
    }

    /// The text is built when the user shares, not on every redraw.
    private var logExport: LogExport {
        let connection = connection
        let includeFullAddress = includeFullAddress
        return LogExport {
            DiagnosticsFormatter.exportText(
                appVersion: Self.appVersion,
                state: connection.state,
                status: connection.status,
                control: connection.control,
                readOnlyReason: connection.readOnlyReason,
                boxName: connection.savedFridge?.name,
                mac: connection.savedFridge?.mac,
                entries: connection.log,
                isPollingStatus: connection.isPollingStatus,
                isBackgroundReconnectPaused: connection.isBackgroundReconnectPaused,
                includeFullAddress: includeFullAddress
            )
        }
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

// MARK: Export

/// The shared log as a text file, rendered only when it is actually shared.
private struct LogExport: Transferable {
    let makeText: @MainActor @Sendable () -> String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { export in
            await MainActor.run { Data(export.makeText().utf8) }
        }
        .suggestedFileName("ptarmigan-diagnostics.txt")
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
            parts.append(String(localized: "\(entry.bytes.count) byte", table: "Diagnostics"))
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
