import AppIntents
import Foundation
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Read-only snapshot loaded from App Group `widget_snapshot.json`.
/// Strictly ZERO Core* module links and ZERO Secret Vault exposure.
public struct WidgetSnapshotPayload: Codable, Sendable {
    public let recentTitles: [String]
    public let openTaskCount: Int
    public let generatedAt: Date

    public init(recentTitles: [String], openTaskCount: Int, generatedAt: Date) {
        self.recentTitles = recentTitles
        self.openTaskCount = openTaskCount
        self.generatedAt = generatedAt
    }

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

public struct QuickCaptureIntent: AppIntent {
    public static let title: LocalizedStringResource = "Quick Note in AuPiDoX"
    public static let openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        .result()
    }
}

#if canImport(WidgetKit)
public struct AuPiDoXWidgetEntry: TimelineEntry {
    public let date: Date
    public let payload: WidgetSnapshotPayload

    public init(date: Date, payload: WidgetSnapshotPayload) {
        self.date = date
        self.payload = payload
    }
}

public struct AuPiDoXTimelineProvider: TimelineProvider {
    public init() {}

    public func placeholder(in context: Context) -> AuPiDoXWidgetEntry {
        let sample = WidgetSnapshotPayload(
            recentTitles: ["Quick Ideas", "Grocery List"],
            openTaskCount: 2,
            generatedAt: Date()
        )
        return AuPiDoXWidgetEntry(date: Date(), payload: sample)
    }

    public func getSnapshot(in context: Context, completion: @escaping (AuPiDoXWidgetEntry) -> Void) {
        completion(AuPiDoXWidgetEntry(date: Date(), payload: WidgetSnapshotPayload.load()))
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<AuPiDoXWidgetEntry>) -> Void) {
        let entry = AuPiDoXWidgetEntry(date: Date(), payload: WidgetSnapshotPayload.load())
        let next = Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

public struct AuPiDoXQuickNotesWidget: Widget {
    public let kind: String = "com.aupidox.widget.quicknotes"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AuPiDoXTimelineProvider()) { entry in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("AuPiDoX")
                        .font(.caption.bold())
                    Spacer()
                    Text("\(entry.payload.openTaskCount) tasks")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                ForEach(entry.payload.recentTitles.prefix(3), id: \.self) { title in
                    Text(title)
                        .font(.caption)
                        .lineLimit(1)
                }
            }
            .padding()
            .containerBackground(.fill.tertiary, for: .widget)
            .accessibilityLabel("AuPiDoX Quick Notes Widget")
        }
        .configurationDisplayName("AuPiDoX Notes & Tasks")
        .description("Recent unlocked notes and pending tasks.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main
public struct AuPiDoXWidgetBundle: WidgetBundle {
    public init() {}

    public var body: some Widget {
        AuPiDoXQuickNotesWidget()
    }
}
#endif
