import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif
import SwiftUI

/// Read-only snapshot loaded from App Group `widget_snapshot.json`.
/// Strictly ZERO Core* module links and ZERO Secret Vault exposure.
public struct WidgetSnapshotPayload: Codable, Sendable {
    public let recentTitles: [String]
    public let openTaskCount: Int
    public let generatedAt: Date

    public static func load(groupID: String = "group.com.aupidox.shared") -> WidgetSnapshotPayload {
        guard let url = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent("widget_snapshot.json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WidgetSnapshotPayload.self, from: data) else {
            return WidgetSnapshotPayload(recentTitles: [], openTaskCount: 0, generatedAt: Date())
        }
        return decoded
    }
}

#if canImport(WidgetKit)
public struct QuickNotesEntry: TimelineEntry {
    public let date: Date
    public let payload: WidgetSnapshotPayload

    public init(date: Date, payload: WidgetSnapshotPayload) {
        self.date = date
        self.payload = payload
    }
}

public struct QuickNotesTimelineProvider: TimelineProvider {
    public init() {}

    public func placeholder(in context: Context) -> QuickNotesEntry {
        QuickNotesEntry(
            date: Date(),
            payload: WidgetSnapshotPayload(
                recentTitles: ["Morning Priorities", "Reading List"],
                openTaskCount: 3,
                generatedAt: Date()
            )
        )
    }

    public func getSnapshot(in context: Context, completion: @escaping (QuickNotesEntry) -> Void) {
        completion(QuickNotesEntry(date: Date(), payload: WidgetSnapshotPayload.load()))
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<QuickNotesEntry>) -> Void) {
        let now = Date()
        let entry = QuickNotesEntry(date: now, payload: WidgetSnapshotPayload.load())
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

public struct QuickNotesWidgetEntryView: View {
    public let entry: QuickNotesEntry

    public init(entry: QuickNotesEntry) {
        self.entry = entry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("AuPiDoX")
                    .font(.caption.bold())
                    .foregroundStyle(Color(red: 0.90, green: 0.64, blue: 0.16))
                Spacer()
                Text("\(entry.payload.openTaskCount) tasks")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
            }
            if entry.payload.recentTitles.isEmpty {
                Text("No unlocked notes yet.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                ForEach(entry.payload.recentTitles.prefix(3), id: \.self) { title in
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(Color(red: 0.11, green: 0.22, blue: 0.51), for: .widget)
    }
}

public struct QuickNotesWidget: Widget {
    public let kind = "QuickNotesWidget"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: QuickNotesTimelineProvider()) { entry in
            QuickNotesWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("AuPiDoX Quick Notes")
        .description("Shows recent unlocked notes and open task count. Secret Vault notes are never shown.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
public struct AuPiDoXWidgetBundle: WidgetBundle {
    public init() {}

    public var body: some Widget {
        QuickNotesWidget()
    }
}
#endif
