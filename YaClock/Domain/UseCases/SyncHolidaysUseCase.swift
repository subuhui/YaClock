// @Author subuhui
// @Date 2026/12/6 15:45
// @Description 远端节假日同步 UseCase：按需自动拉取与手动检查更新，同步后触发闹钟重算

import Foundation
import Observation

/// 远端节假日数据拉取异常
enum RemoteHolidayError: LocalizedError, Equatable {
    case yearNotPublished(Int)
    case invalidResponse
    case networkFailed(String)

    var errorDescription: String? {
        switch self {
        case .yearNotPublished(let year):
            return "\(year) 年官方节假日安排尚未公布"
        case .invalidResponse:
            return "远端节假日数据格式无效"
        case .networkFailed(let message):
            return "网络请求失败：\(message)"
        }
    }
}

/// 远端节假日数据拉取协议，便于测试注入模拟实现
protocol HolidayRemoteFetching: Sendable {
    func fetchYear(_ year: Int) async throws -> HolidayDataset
}

/// 节假日远端同步结果摘要
struct HolidaySyncResult: Equatable {
    let updatedYears: [Int]
    let unchangedYears: [Int]
    let unpublishedYears: [Int]
    let failedYears: [Int]

    var didUpdateData: Bool { !updatedYears.isEmpty }
}

/// 协调远端节假日拉取、本地持久化与闹钟队列重算
@Observable
final class SyncHolidaysUseCase {
    static let lastSyncKey = "holiday.remote.lastSyncAt"

    private(set) var isSyncing = false
    private(set) var lastSyncAt: Date?
    private(set) var errorMessage: String?
    private(set) var lastSummary: String?

    private let client: HolidayRemoteFetching
    private let refreshUseCase: RefreshScheduledAlarmsUseCase
    private let autoSyncInterval: TimeInterval
    private let userDefaults: UserDefaults
    private var inFlightTask: Task<HolidaySyncResult, Error>?

    init(
        client: HolidayRemoteFetching,
        refreshUseCase: RefreshScheduledAlarmsUseCase,
        autoSyncInterval: TimeInterval = 7 * 24 * 3600,
        userDefaults: UserDefaults = .standard
    ) {
        self.client = client
        self.refreshUseCase = refreshUseCase
        self.autoSyncInterval = autoSyncInterval
        self.userDefaults = userDefaults
        self.lastSyncAt = userDefaults.object(forKey: Self.lastSyncKey) as? Date
    }

    /// 根据当前日期与未来 60 天规划窗口计算需要覆盖的年份
    func targetYears(now: Date = Date(), lookaheadDays: Int = 60) -> [Int] {
        let gregorian = Calendar(identifier: .gregorian)
        let horizon = gregorian.date(byAdding: .day, value: lookaheadDays, to: now) ?? now
        var years = Set<Int>()
        years.insert(gregorian.component(.year, from: now))
        years.insert(gregorian.component(.year, from: horizon))
        years.formUnion(refreshUseCase.missingHolidayYears)
        return years.sorted()
    }

    /// 存在缺失年份或超过自动更新周期时静默检查远端更新，失败时不阻塞本地闹钟调度。
    func syncIfNeeded(now: Date = Date()) async {
        let gregorian = Calendar(identifier: .gregorian)
        let horizon = gregorian.date(byAdding: .day, value: 60, to: now) ?? now
        let missing = HolidayProvider.missingYears(in: now...horizon)
        let isStale = lastSyncAt.map { now.timeIntervalSince($0) >= autoSyncInterval } ?? true
        guard !missing.isEmpty || !refreshUseCase.missingHolidayYears.isEmpty || isStale else { return }

        do {
            _ = try await checkForUpdates(now: now)
        } catch {
            // 错误信息已写入 errorMessage 供「节假日数据」页展示，不影响离线闹钟。
        }
    }

    /// 手动或自动拉取目标年份的远端节假日数据，有变化时立即重算并下发闹钟。
    @discardableResult
    func checkForUpdates(now: Date = Date()) async throws -> HolidaySyncResult {
        if let existing = inFlightTask {
            return try await existing.value
        }

        let task = Task {
            isSyncing = true
            errorMessage = nil
            defer {
                isSyncing = false
                inFlightTask = nil
            }

            let years = targetYears(now: now)
            var updatedYears: [Int] = []
            var unchangedYears: [Int] = []
            var unpublishedYears: [Int] = []
            var failedYears: [Int] = []
            var firstError: Error?

            for year in years {
                do {
                    let dataset = try await client.fetchYear(year)
                    let changed = try HolidayProvider.saveDataset(dataset)
                    if changed {
                        updatedYears.append(year)
                    } else {
                        unchangedYears.append(year)
                    }
                } catch RemoteHolidayError.yearNotPublished {
                    unpublishedYears.append(year)
                } catch {
                    failedYears.append(year)
                    if firstError == nil { firstError = error }
                }
            }

            let result = HolidaySyncResult(
                updatedYears: updatedYears,
                unchangedYears: unchangedYears,
                unpublishedYears: unpublishedYears,
                failedYears: failedYears
            )

            if !updatedYears.isEmpty {
                do {
                    try await refreshUseCase.execute()
                } catch {
                    errorMessage = error.localizedDescription
                    throw error
                }
            }

            if failedYears.isEmpty {
                lastSyncAt = now
                userDefaults.set(now, forKey: Self.lastSyncKey)
                lastSummary = makeSummary(from: result)
            } else {
                lastSummary = (!updatedYears.isEmpty || !unchangedYears.isEmpty) ? makeSummary(from: result) : nil
                if let firstError {
                    errorMessage = firstError.localizedDescription
                    throw firstError
                }
            }

            return result
        }

        inFlightTask = task
        return try await task.value
    }

    private func makeSummary(from result: HolidaySyncResult) -> String {
        var parts: [String] = []
        if !result.updatedYears.isEmpty {
            let text = result.updatedYears.map(String.init).joined(separator: "、")
            parts.append("已更新 \(text) 年数据")
        } else if !result.unchangedYears.isEmpty {
            let text = result.unchangedYears.map(String.init).joined(separator: "、")
            parts.append("\(text) 年数据已是最新")
        }
        if !result.unpublishedYears.isEmpty {
            let text = result.unpublishedYears.map(String.init).joined(separator: "、")
            parts.append("\(text) 年官方数据尚未公布")
        }
        return parts.isEmpty ? "检查完成" : parts.joined(separator: "；")
    }
}
