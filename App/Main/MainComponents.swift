import FridgeProtocol
import SwiftUI

/// A card of the main screen: a title and content on one piece of glass.
/// Controls inside are plain, so there is never glass on glass.
struct GlassCard<Content: View>: View {
    let title: LocalizedStringResource
    let content: Content

    init(title: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
            content
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}

/// The connection badge. Glass, because it is a control-sized surface of its own.
struct ConnectionBadge: View {
    let link: LinkBadge

    var body: some View {
        HStack(spacing: 6) {
            if let symbol = link.symbol {
                Image(systemName: symbol)
                    .imageScale(.small)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
            Text(link.title)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .font(.footnote)
        .foregroundStyle(link.tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
    }
}

/// The three quick-pick temperatures.
struct PresetChips: View {
    let presets: [Preset]
    let selected: Int?
    let isEnabled: Bool
    let pick: (Preset) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            ForEach(presets) { preset in
                chip(preset)
            }
        }
    }

    private func chip(_ preset: Preset) -> some View {
        let isSelected = selected == preset.targetC
        return Button {
            pick(preset)
        } label: {
            VStack(spacing: 2) {
                Text(verbatim: preset.name)
                    .font(.footnote.weight(.semibold))
                Text(verbatim: "\(preset.targetC) °C")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? MainPalette.blue.opacity(0.30) : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? MainPalette.blue.opacity(0.9) : Color.white.opacity(0.14), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(verbatim: "\(preset.name), \(spokenDegrees(preset.targetC))"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A line of small text with an icon: notes, explanations and errors.
struct NoteLine: View {
    let symbol: String
    let text: LocalizedStringResource
    var tint: Color = .secondary

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.footnote)
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
