import SwiftUI
import WidgetKit

/// One moment of the widget: what the snapshot said, and when the widget is drawn.
struct FridgeEntry: TimelineEntry {
    let date: Date
    let snapshot: SharedSnapshot?

    var age: TimeInterval? { snapshot?.age(at: date) }
    var isStale: Bool { snapshot?.isStale(at: date) ?? false }

    /// A symbol for the Lock Screen families, which cannot colour text: old values, or no link.
    /// What the symbol means, for VoiceOver.
    var hintLabel: LocalizedStringKey? {
        if isStale { return "Gamle verdier" }
        if let snapshot, !snapshot.connected { return "Frakoblet" }
        return nil
    }

    var hintSymbol: String? {
        if isStale { return "exclamationmark.triangle" }
        if let snapshot, !snapshot.connected { return "antenna.radiowaves.left.and.right.slash" }
        return nil
    }
}

struct FridgeProvider: TimelineProvider {
    func placeholder(in context: Context) -> FridgeEntry {
        FridgeEntry(date: .now, snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (FridgeEntry) -> Void) {
        let snapshot = context.isPreview ? SharedSnapshot.sample : SnapshotStore.appGroup()?.read()
        completion(FridgeEntry(date: .now, snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<FridgeEntry>) -> Void) {
        let now = Date()
        let snapshot = SnapshotStore.appGroup()?.read()
        guard let snapshot else {
            // The app reloads the widget when it has something to show.
            completion(Timeline(entries: [FridgeEntry(date: now, snapshot: nil)], policy: .never))
            return
        }
        let plan = WidgetTimelinePlan.plan(age: snapshot.age(at: now))
        let entries = plan.offsets.map { FridgeEntry(date: now.addingTimeInterval($0), snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(plan.refreshAfter))))
    }
}

extension SharedSnapshot {
    /// Made-up values for the widget gallery and previews.
    static let sample = SharedSnapshot(
        currentC: 7, targetC: 2, mode: "ECO", updated: Date().addingTimeInterval(-12 * 60), connected: true
    )
}

struct FridgeWidget: Widget {
    static let kind = "net.opland.ptarmigan.fridge"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: FridgeProvider()) { entry in
            FridgeWidgetView(entry: entry)
                .containerBackground(for: .widget) { PtBackdrop() }
                .widgetURL(SharedLinks.open)
        }
        .configurationDisplayName("Kjøleboks")
        .description("Temperaturen i kjøleboksen, sist kjent.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Views

struct FridgeWidgetView: View {
    let entry: FridgeEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular: CircularView(entry: entry)
        case .accessoryRectangular: RectangularView(entry: entry)
        case .accessoryInline: InlineView(entry: entry)
        default: SmallView(entry: entry)
        }
    }
}

/// The age line, "for 12 min siden", in words.
private struct AgeText: View {
    let age: TimeInterval

    var body: some View {
        switch AgeLabel(seconds: age) {
        case .justNow: Text("akkurat nå")
        case .minutes(let minutes): Text("for \(minutes) min siden")
        case .hours(let hours): Text("for \(hours) t siden")
        case .days(let days): Text("for \(days) d siden")
        }
    }
}

/// "Kjøleboks", or the cooler's own name while several coolers are saved.
private func coolerTitle(_ snapshot: SharedSnapshot) -> Text {
    if let name = snapshot.name { return Text(verbatim: name) }
    return Text("Kjøleboks")
}

private func goalText(_ snapshot: SharedSnapshot) -> String {
    let goal = String(localized: "mål \(TemperatureText.degrees(snapshot.targetC))")
    guard let mode = snapshot.mode else { return goal }
    return "\(goal) · \(mode)"
}

private struct SmallView: View {
    let entry: FridgeEntry

    var body: some View {
        Group {
            if let snapshot = entry.snapshot, let age = entry.age {
                content(snapshot, age: age)
            } else {
                EmptyState()
            }
        }
        // The backdrop is dark in every appearance, so the text is light in every appearance.
        .environment(\.colorScheme, .dark)
    }

    private func content(_ snapshot: SharedSnapshot, age: TimeInterval) -> some View {
        let stale = entry.isStale
        return VStack(alignment: .leading, spacing: 2) {
            Label {
                coolerTitle(snapshot)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            } icon: {
                Image(systemName: "snowflake")
                    .foregroundStyle(PtTheme.accent)
            }
            .labelStyle(.titleAndIcon)
            Spacer(minLength: 0)
            Text(verbatim: TemperatureText.degrees(snapshot.currentC))
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .opacity(stale ? 0.5 : 1)
            Text(verbatim: goalText(snapshot))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(spacing: 4) {
                if !snapshot.connected {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .accessibilityLabel(Text("Frakoblet"))
                }
                AgeText(age: age)
            }
            .font(.caption2)
            .foregroundStyle(stale ? PtTheme.warning : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// No box has been chosen, or the app has not heard from it yet.
private struct EmptyState: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "snowflake")
                .font(.title2)
                .foregroundStyle(PtTheme.accent)
            Spacer(minLength: 0)
            Text("Ingen kjøleboks")
                .font(.headline)
            Text("Åpne appen for å koble til")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct CircularView: View {
    let entry: FridgeEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            Gauge(value: TemperatureScale.ringFraction(current: snapshot.currentC)) {
                HintIcon(entry: entry)
            } currentValueLabel: {
                Text(verbatim: TemperatureText.short(snapshot.currentC))
                    .monospacedDigit()
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .opacity(entry.isStale ? 0.5 : 1)
            .accessibilityLabel(coolerTitle(snapshot))
            .accessibilityValue(Text(verbatim: "\(TemperatureText.degrees(snapshot.currentC)), \(goalText(snapshot))"))
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "snowflake")
            }
            .accessibilityLabel(Text("Ingen kjøleboks"))
        }
    }
}

private struct RectangularView: View {
    let entry: FridgeEntry

    var body: some View {
        if let snapshot = entry.snapshot, let age = entry.age {
            VStack(alignment: .leading, spacing: 1) {
                Label {
                    coolerTitle(snapshot)
                        .font(.headline)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: "snowflake")
                }
                .widgetAccentable()
                Text(verbatim: "\(TemperatureText.degrees(snapshot.currentC)) · \(goalText(snapshot))")
                    .font(.body)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .opacity(entry.isStale ? 0.6 : 1)
                HStack(spacing: 4) {
                    if entry.hintSymbol != nil {
                        HintIcon(entry: entry)
                    }
                    AgeText(age: age)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Label {
                    Text("Ingen kjøleboks")
                        .font(.headline)
                } icon: {
                    Image(systemName: "snowflake")
                }
                Text("Åpne appen for å koble til")
                    .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct InlineView: View {
    let entry: FridgeEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            Label {
                // Short on purpose: the inline slot is one line of about 20 characters, so no mode here.
                Text(verbatim: String(localized: "\(TemperatureText.degrees(snapshot.currentC)) · mål \(TemperatureText.degrees(snapshot.targetC))"))
            } icon: {
                HintIcon(entry: entry)
            }
        } else {
            Label {
                Text("Ingen kjøleboks")
            } icon: {
                HintIcon(entry: entry)
            }
        }
    }
}

// MARK: - Previews

#Preview("Small", as: .systemSmall) {
    FridgeWidget()
} timeline: {
    FridgeEntry(date: .now, snapshot: .sample)
    FridgeEntry(date: .now.addingTimeInterval(40 * 60), snapshot: .sample)
    FridgeEntry(date: .now, snapshot: nil)
}

#Preview("Circular", as: .accessoryCircular) {
    FridgeWidget()
} timeline: {
    FridgeEntry(date: .now, snapshot: .sample)
    FridgeEntry(date: .now, snapshot: nil)
}

#Preview("Rectangular", as: .accessoryRectangular) {
    FridgeWidget()
} timeline: {
    FridgeEntry(date: .now, snapshot: .sample)
    FridgeEntry(date: .now, snapshot: nil)
}

/// The snowflake, or a symbol that says the values are old or the link is lost, with a
/// spoken label for the symbol.
private struct HintIcon: View {
    let entry: FridgeEntry

    var body: some View {
        if let symbol = entry.hintSymbol, let label = entry.hintLabel {
            Image(systemName: symbol)
                .accessibilityLabel(Text(label))
        } else {
            Image(systemName: "snowflake")
        }
    }
}
