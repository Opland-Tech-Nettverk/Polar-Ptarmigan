import ActivityKit
import SwiftUI
import WidgetKit

/// The cool-down on the lock screen and in the Dynamic Island: the temperature now, the
/// target, and an estimate of how long it takes when the app has one.
struct CoolingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CoolingAttributes.self) { context in
            CoolingLockScreenView(
                state: context.state, coolerName: context.attributes.coolerName, isStale: context.isStale
            )
                // The card sits on a dark tint in every appearance, so its text is light in every one.
                .environment(\.colorScheme, .dark)
                .padding(16)
                .activityBackgroundTint(PtTheme.background.opacity(0.55))
                .activitySystemActionForegroundColor(PtTheme.accent)
                .widgetURL(SharedLinks.open)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: TemperatureText.degrees(state.currentC))
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                        Text("nå")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(verbatim: TemperatureText.degrees(state.targetC))
                            .font(.system(.title, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                        Text("mål")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.center) {
                    CoolingTitle(state: state, isStale: context.isStale)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .environment(\.colorScheme, .dark)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        CoolingProgressBar(state: state)
                        HStack {
                            CoolingEstimate(state: state, isStale: context.isStale)
                            Spacer(minLength: 8)
                            if let line = nameAndMode(context.attributes.coolerName, state.mode) {
                                Text(verbatim: line)
                                    .lineLimit(1)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .environment(\.colorScheme, .dark)
                }
            } compactLeading: {
                Image(systemName: state.isDone ? "checkmark.circle.fill" : "snowflake")
                    .foregroundStyle(state.isDone ? PtTheme.success : PtTheme.accent)
                    .accessibilityHidden(true)
            } compactTrailing: {
                Text(verbatim: TemperatureText.short(state.currentC))
                    .monospacedDigit()
            } minimal: {
                Text(verbatim: TemperatureText.short(state.currentC))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
            }
            .widgetURL(SharedLinks.open)
            .keylineTint(PtTheme.accent)
        }
    }
}

// MARK: - Pieces

/// "Kjøler ned", or "Målet er nådd" once the box is there.
private struct CoolingTitle: View {
    let state: CoolingAttributes.ContentState
    let isStale: Bool

    var body: some View {
        // Stale and disconnected means the app gave up on the box: the contact is lost.
        if state.isContactLost(isStale: isStale) {
            Text("Mistet kontakten")
        } else if state.isDone {
            Text("Målet er nådd")
        } else {
            Text("Kjøler ned")
        }
    }
}

/// The line about time: "ca. 12 min igjen", or a note that the numbers are old.
private struct CoolingEstimate: View {
    let state: CoolingAttributes.ContentState
    let isStale: Bool

    var body: some View {
        if !state.isConnected {
            Text("Frakoblet")
                .foregroundStyle(PtTheme.warning)
        } else if isStale {
            Text("Ikke oppdatert")
                .foregroundStyle(PtTheme.warning)
        } else if !state.isDone, let minutes = state.minutesLeft {
            Text("ca. \(minutes) min igjen")
        } else if state.isDone {
            Text("Ferdig")
        } else {
            Text("Beregner tid …")
        }
    }
}

private struct CoolingProgressBar: View {
    let state: CoolingAttributes.ContentState

    var body: some View {
        ProgressView(value: state.progress)
            .progressViewStyle(.linear)
            .tint(state.isDone ? PtTheme.success : PtTheme.accent)
            .accessibilityLabel(Text("Nedkjøling"))
            .accessibilityValue(Text(verbatim: "\(Int((state.progress * 100).rounded())) %"))
    }
}

/// "Bil 1 · MAX": the cooler's name (given while several coolers are saved) and the mode.
private func nameAndMode(_ name: String?, _ mode: String?) -> String? {
    let parts = [name, mode].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

/// The lock screen card, as in the approved sketch: title and mode, the temperature with
/// the target and the estimate, and a progress bar. The cooler's name goes with the mode when
/// there is one.
struct CoolingLockScreenView: View {
    let state: CoolingAttributes.ContentState
    var coolerName: String? = nil
    let isStale: Bool

    private var lost: Bool { state.isContactLost(isStale: isStale) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label {
                    CoolingTitle(state: state, isStale: isStale)
                        .font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: lost ? "antenna.radiowaves.left.and.right.slash" : (state.isDone ? "checkmark.circle.fill" : "snowflake"))
                        .foregroundStyle(lost ? PtTheme.warning : (state.isDone ? PtTheme.success : PtTheme.accent))
                }
                Spacer(minLength: 8)
                if let line = nameAndMode(coolerName, state.mode) {
                    Text(verbatim: line)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    current
                    Spacer(minLength: 8)
                    details(alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    current
                    details(alignment: .leading)
                }
            }
            if !lost { CoolingProgressBar(state: state) }
        }
        .opacity(lost ? 0.5 : (isStale || !state.isConnected ? 0.7 : 1))
        .accessibilityElement(children: .combine)
    }

    private var current: some View {
        Text(verbatim: TemperatureText.degrees(state.currentC))
            .font(.system(size: 34, weight: .bold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func details(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text("mål \(TemperatureText.degrees(state.targetC))")
            CoolingEstimate(state: state, isStale: isStale)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Previews

#if DEBUG
private let previewAttributes = CoolingAttributes(startedAt: .now)
private let cooling = CoolingAttributes.ContentState(currentC: 7, targetC: 2, startC: 12, minutesLeft: 12, mode: "MAX")
private let noEstimate = CoolingAttributes.ContentState(currentC: 11, targetC: 2, startC: 12, minutesLeft: nil, mode: "ECO")
private let done = CoolingAttributes.ContentState(currentC: 2, targetC: 2, startC: 12, minutesLeft: nil, mode: "MAX")

#Preview("Lock screen", as: .content, using: previewAttributes) {
    CoolingLiveActivity()
} contentStates: {
    cooling
    noEstimate
    done
}

#Preview("Lock screen, named", as: .content, using: CoolingAttributes(startedAt: .now, coolerName: "Cooler Two")) {
    CoolingLiveActivity()
} contentStates: {
    cooling
}

#Preview("Expanded", as: .dynamicIsland(.expanded), using: previewAttributes) {
    CoolingLiveActivity()
} contentStates: {
    cooling
    done
}

#Preview("Compact", as: .dynamicIsland(.compact), using: previewAttributes) {
    CoolingLiveActivity()
} contentStates: {
    cooling
}

#Preview("Minimal", as: .dynamicIsland(.minimal), using: previewAttributes) {
    CoolingLiveActivity()
} contentStates: {
    cooling
}
#endif
