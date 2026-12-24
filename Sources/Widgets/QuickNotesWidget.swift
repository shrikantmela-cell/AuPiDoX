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

    public static func load(groupID: String = "group.com.mivaultnotes.shared") -> WidgetSnapshotPayload {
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
