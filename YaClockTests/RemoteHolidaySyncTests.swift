// @Author subuhui
// @Date 2026/12/6 15:48
// @Description 验证 holiday-cn 格式转换、远端按需同步、404 容错与闹钟重算联动

import Foundation
import SwiftData
import Testing
@testable import YaClock

@MainActor
@Suite(.serialized)
struct RemoteHolidaySyncTests {

    private func makeDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func makeContainer(client: HolidayRemoteFetching) throws -> (AppContainer, ModelContainer, MockAlarmScheduler) {
        let schema = Schema([LocalSchedule.self, LocalScheduleOverride.self, LocalScheduledOccurrence.self])
        let store = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let scheduler = MockAlarmScheduler()
        let app = AppContainer(context: store.mainContext, scheduler: scheduler, holidayClient: client)
        return (app, store, scheduler)
    }

    @Test func holidayCNPayloadConvertsAndImportsCorrectly() throws {
        let original = UserDefaults.standard.data(forKey: HolidayProvider.storageKey)
        defer { UserDefaults.standard.set(original, forKey: HolidayProvider.storageKey) }

        let json = """
        {
          "year": 2098,
          "papers": ["https://www.gov.cn/zhengce/2098.htm"],
          "days": [
            { "name": "元旦", "date": "2098-01-01", "isOffDay": true },
            { "name": "元旦", "date": "2098-01-04", "isOffDay": false }
          ]
        }
        """.data(using: .utf8)!

        try HolidayProvider.importData(json)
        let provider = HolidayProvider()
        #expect(provider.checkHoliday(on: makeDate(2098, 1, 1)) == .holiday(name: "元旦"))
        #expect(provider.checkHoliday(on: makeDate(2098, 1, 4)) == .workday(reason: "元旦补班"))
        #expect(HolidayProvider.datasets.first { $0.year == 2098 }?.source == "https://www.gov.cn/zhengce/2098.htm")
    }

    @Test func syncIfNeededFetchesRemoteDataAndReschedulesAlarms() async throws {
        let originalData = UserDefaults.standard.data(forKey: HolidayProvider.storageKey)
        let originalSync = UserDefaults.standard.object(forKey: SyncHolidaysUseCase.lastSyncKey)
        defer {
            UserDefaults.standard.set(originalData, forKey: HolidayProvider.storageKey)
            UserDefaults.standard.set(originalSync, forKey: SyncHolidaysUseCase.lastSyncKey)
        }
        UserDefaults.standard.removeObject(forKey: HolidayProvider.storageKey)
        UserDefaults.standard.removeObject(forKey: SyncHolidaysUseCase.lastSyncKey)

        let gregorian = Calendar(identifier: .gregorian)
        let today = gregorian.startOfDay(for: Date())
        let targetDay = gregorian.date(byAdding: .day, value: 10, to: today)!
        let targetYear = gregorian.component(.year, from: targetDay)
        let formatter = DateFormatter()
        formatter.calendar = gregorian
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let targetDateString = formatter.string(from: targetDay)

        let holidayDataset = HolidayDataset(
            year: targetYear,
            source: "https://www.gov.cn/\(targetYear)",
            updatedAt: Date(),
            days: [.init(date: targetDateString, name: "测试远端假期", isWorkday: false)]
        )
        let client = MockRemoteHolidayClient(responses: [targetYear: .success(holidayDataset)])
        let (app, store, _) = try makeContainer(client: client)
        _ = store

        let schedule = Schedule(
            name: "工作日闹钟",
            time: LocalTime(hour: 8, minute: 0),
            rule: .chineseWorkday(.init(policy: .followHoliday, repeatDays: [1, 2, 3, 4, 5, 6, 7])),
            startDate: today
        )
        try await app.saveScheduleUseCase.execute(schedule)
        #expect(app.refreshUseCase.expected.contains { gregorian.isDate($0.fireDate, inSameDayAs: targetDay) })

        await app.syncHolidaysUseCase.syncIfNeeded(now: today)

        #expect(client.requestedYears.contains(targetYear))
        #expect(HolidayProvider().checkHoliday(on: targetDay) == .holiday(name: "测试远端假期"))
        #expect(!app.refreshUseCase.expected.contains { gregorian.isDate($0.fireDate, inSameDayAs: targetDay) })

        // 刚同步过且年份齐全，短期内再次调用不应重复发起网络请求
        client.requestedYears.removeAll()
        await app.syncHolidaysUseCase.syncIfNeeded(now: today.addingTimeInterval(3600))
        #expect(client.requestedYears.isEmpty)

        // 跨年窗口应包含次年年份
        let crossYear = app.syncHolidaysUseCase.targetYears(now: makeDate(2097, 12, 20))
        #expect(crossYear.contains(2097))
        #expect(crossYear.contains(2098))
    }

    @Test func unpublishedYearIsHandledGracefullyAndOfflineFailureDoesNotThrowInBackground() async throws {
        let originalData = UserDefaults.standard.data(forKey: HolidayProvider.storageKey)
        let originalSync = UserDefaults.standard.object(forKey: SyncHolidaysUseCase.lastSyncKey)
        defer {
            UserDefaults.standard.set(originalData, forKey: HolidayProvider.storageKey)
            UserDefaults.standard.set(originalSync, forKey: SyncHolidaysUseCase.lastSyncKey)
        }
        UserDefaults.standard.removeObject(forKey: HolidayProvider.storageKey)
        UserDefaults.standard.removeObject(forKey: SyncHolidaysUseCase.lastSyncKey)

        // 1. 当年成功，次年尚未公布（404）不应抛错
        let client = MockRemoteHolidayClient(responses: [
            2026: .success(HolidayProvider.builtIn),
            2027: .failure(RemoteHolidayError.yearNotPublished(2027))
        ])
        let (app, store, _) = try makeContainer(client: client)
        _ = store

        let result = try await app.syncHolidaysUseCase.checkForUpdates(now: makeDate(2026, 12, 6))
        #expect(result.unpublishedYears == [2027])
        #expect(result.failedYears.isEmpty)
        #expect(app.syncHolidaysUseCase.errorMessage == nil)

        // 2. 离线网络失败时，后台 syncIfNeeded 静默记录错误而不中断执行
        let failingClient = MockRemoteHolidayClient(responses: [
            2026: .failure(RemoteHolidayError.networkFailed("offline")),
            2027: .failure(RemoteHolidayError.networkFailed("offline"))
        ])
        let (offlineApp, offlineStore, _) = try makeContainer(client: failingClient)
        _ = offlineStore
        UserDefaults.standard.removeObject(forKey: SyncHolidaysUseCase.lastSyncKey)

        await offlineApp.syncHolidaysUseCase.syncIfNeeded(now: makeDate(2026, 12, 6))
        #expect(offlineApp.syncHolidaysUseCase.errorMessage != nil)

        // 3. 部分年份成功、部分年份网络失败时，checkForUpdates 必须抛出异常且不推进 lastSyncAt
        let partialClient = MockRemoteHolidayClient(responses: [
            2026: .success(HolidayProvider.builtIn),
            2027: .failure(RemoteHolidayError.networkFailed("timeout"))
        ])
        let (partialApp, partialStore, _) = try makeContainer(client: partialClient)
        _ = partialStore
        UserDefaults.standard.removeObject(forKey: SyncHolidaysUseCase.lastSyncKey)

        await #expect(throws: RemoteHolidayError.self) {
            try await partialApp.syncHolidaysUseCase.checkForUpdates(now: makeDate(2026, 12, 6))
        }
        #expect(partialApp.syncHolidaysUseCase.lastSyncAt == nil)
        #expect(partialApp.syncHolidaysUseCase.errorMessage != nil)
    }
}

@MainActor
private final class MockRemoteHolidayClient: HolidayRemoteFetching {
    var responses: [Int: Result<HolidayDataset, Error>]
    var requestedYears: [Int] = []

    init(responses: [Int: Result<HolidayDataset, Error>]) {
        self.responses = responses
    }

    func fetchYear(_ year: Int) async throws -> HolidayDataset {
        requestedYears.append(year)
        guard let result = responses[year] else {
            throw RemoteHolidayError.yearNotPublished(year)
        }
        return try result.get()
    }
}

@MainActor
private final class MockAlarmScheduler: AlarmScheduler {
    var alarms: [UUID: AlarmOccurrence] = [:]
    func schedule(_ occurrence: AlarmOccurrence) async throws { alarms[occurrence.id] = occurrence }
    func cancel(id: UUID) async throws { alarms.removeValue(forKey: id) }
    func scheduledIDs() async throws -> Set<UUID> { Set(alarms.keys) }
}
