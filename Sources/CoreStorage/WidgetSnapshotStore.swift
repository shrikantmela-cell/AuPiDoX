import Foundation

/// Safe snapshot serializer written to App Group `widget_snapshot.json`.
/// Guarantees ZERO `.vault` notes ever leave the main app boundary.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public let recentTitles: [String]
    public let openTaskCount: Int
    public let generatedAt: Date

    public init(recentTitles: [String], openTaskCount: Int, generatedAt: Date) {
        self.recentTitles = recentTitles
        self.openTaskCount = openTaskCount
        self.generatedAt = generatedAt
    }
}

public actor WidgetSnapshotStore {
    public static let defaultAppGroupID = "group.com.aupidox.shared"
    public static let snapshotFileName = "widget_snapshot.json"

    public init() {}

    public func buildSnapshot(from notes: [Note], tasks: [QuickTask], now: Date = Date()) -> WidgetSnapshot {
        let unlockedTitles = notes
            .filter { $0.boundary == .main && $0.deletedAt == nil }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(5)
            .map(\.title)
        let openTasks = tasks.filter { !$0.isCompleted }.count
        return WidgetSnapshot(recentTitles: Array(unlockedTitles), openTaskCount: openTasks, generatedAt: now)
    }

    public func writeSnapshot(from notes: [Note], tasks: [QuickTask], to fileURL: URL, now: Date = Date()) throws {
        let snapshot = buildSnapshot(from: notes, tasks: tasks, now: now)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        #if os(iOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: [.atomic])
        #endif
    }

    public func writeToAppGroup(
        from notes: [Note],
        tasks: [QuickTask],
        groupID: String = WidgetSnapshotStore.defaultAppGroupID,
        now: Date = Date()
    ) throws {
        #if os(iOS) || os(macOS)
        guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            return
        }
        let target = containerURL.appendingPathComponent(Self.snapshotFileName)
        try writeSnapshot(from: notes, tasks: tasks, to: target, now: now)
        #else
        _ = (notes, tasks, groupID, now)
        #endif
    }
}
