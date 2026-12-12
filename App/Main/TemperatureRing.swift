import SwiftUI

/// The ring with the current temperature in the middle. Colder fills more of it.
/// Without a status it shows an empty track and a dash, never a zero.
struct TemperatureRing: View {
    let current: Int?
    let target: Int?
    /// `false` while the link is down: the numbers are the last ones the box sent.
    var isLive = true

    @ScaledMetric(relativeTo: .largeTitle) private var diameter: CGFloat = 128
    @ScaledMetric(relativeTo: .largeTitle) private var lineWidth: CGFloat = 12

    private var fraction: Double { MainMetrics.ringFraction(current: current) }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: current == nil ? 0 : fraction)
                .stroke(isLive ? PtTheme.accent : Color.secondary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: fraction)
            VStack(spacing: 0) {
                Text(mainText("Nå"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: current.map { "\($0)°" } ?? "–")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            .padding(lineWidth + 6)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        guard let current, let target else {
            return String(localized: mainText("Venter på temperatur fra boksen"))
        }
        return String(localized: mainText("Nå \(spokenDegrees(current)), mål \(spokenDegrees(target))"))
    }
}

#Preview("Ring") {
    ZStack {
        PtBackdrop()
        TemperatureRing(current: 3, target: 2)
    }
    .preferredColorScheme(.dark)
}
