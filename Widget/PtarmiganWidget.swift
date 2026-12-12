import SwiftUI
import WidgetKit

/// Empty placeholder so the extension target builds. The real widget comes later.
struct PlaceholderEntry: TimelineEntry {
    let date: Date
}

struct PlaceholderProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlaceholderEntry {
        PlaceholderEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (PlaceholderEntry) -> Void) {
        completion(PlaceholderEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<PlaceholderEntry>) -> Void) {
        completion(Timeline(entries: [PlaceholderEntry(date: .now)], policy: .never))
    }
}

struct PlaceholderWidgetView: View {
    var entry: PlaceholderEntry

    var body: some View {
        Text("Ptarmigan")
            .font(.headline)
            .foregroundStyle(.white)
    }
}

struct PlaceholderWidget: Widget {
    let kind = "net.opland.ptarmigan.placeholder"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PlaceholderProvider()) { entry in
            PlaceholderWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(red: 0x0B / 255, green: 0x0F / 255, blue: 0x15 / 255)
                }
        }
        .configurationDisplayName("Ptarmigan")
        .description("Kommer snart.")
        .supportedFamilies([.systemSmall])
    }
}

@main
struct PtarmiganWidgetBundle: WidgetBundle {
    var body: some Widget {
        PlaceholderWidget()
    }
}
