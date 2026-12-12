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

/// Explains a link problem (busy box, Bluetooth off, no permission) with advice
/// and, where there is one, the button that fixes it.
struct LinkProblemCard: View {
    let reason: DisabledReason
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: reason.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(PtTheme.warning)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    if let headline = reason.headline {
                        Text(headline)
                            .font(.subheadline.weight(.semibold))
                    }
                    Text(reason.explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let hint = reason.hint {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if reason == .unauthorized {
                Button(action: openSettings) {
                    Text(sharedText("Åpne Innstillinger"))
                        .foregroundStyle(PtTheme.onAccent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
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
                    .fill(isSelected ? PtTheme.accent.opacity(0.30) : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? PtTheme.accent.opacity(0.9) : Color.white.opacity(0.14), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(Text(verbatim: "\(preset.name), \(spokenDegrees(preset.targetC))"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A choice between a few values: segmented, or a menu at accessibility text
/// sizes where the segments would truncate.
struct ChoicePicker<Value: Hashable>: View {
    struct Option {
        let value: Value
        let label: Text
    }

    let title: LocalizedStringResource
    let options: [Option]
    let selection: Binding<Value?>

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    private var picker: some View {
        Picker(selection: selection) {
            ForEach(options.indices, id: \.self) { index in
                options[index].label.tag(Optional(options[index].value))
            }
        } label: {
            Text(title)
        }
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
