import Foundation

/// 主应用与 Widget 扩展通过 App Group 共享只读快照。
struct AlarmWidgetSnapshot: Codable {
    struct Alarm: Codable {
        let date: Date
        let label: String
        let confirmed: Bool
    }
    struct DaySummary: Codable {
        let date: Date
        let text: String
    }
    let daySummaries: [DaySummary]
    static let groupID = "group.com.subuhui.YaClock"
    static let key = "alarm.widget.snapshot.v1"
    let generatedAt: Date
    let validUntil: Date
    let alarms: [Alarm]
    let status: String

    /// 写入共享快照时发生的配置错误
    enum SnapshotError: LocalizedError {
        case unavailableAppGroup

        var errorDescription: String? {
            "无法访问 App Group 共享存储（\(AlarmWidgetSnapshot.groupID)），请检查签名与权限配置。"
        }
    }

    static func read() -> Self? {
        guard let data = UserDefaults(suiteName: groupID)?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    /// 将最新快照写入 App Group 容器
    func write() throws {
        guard let defaults = UserDefaults(suiteName: Self.groupID) else {
            throw SnapshotError.unavailableAppGroup
        }
        let data = try JSONEncoder().encode(self)
        defaults.set(data, forKey: Self.key)
    }
}
