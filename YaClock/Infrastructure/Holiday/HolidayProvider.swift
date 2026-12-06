// @Author subuhui
// @Date 2026/7/12 10:20
// @Description 提供中国法定节假日与调休补班数据的查询、校验与按年导入服务

import Foundation

public enum HolidayType: Equatable, Hashable, Sendable {
    case holiday(name: String)
    case workday(reason: String)
}

/// 按年导入完整数据；未覆盖的年份明确提示，规则仍按普通星期计算。
public struct HolidayDataset: Codable, Equatable, Sendable {
    public struct Day: Codable, Equatable, Sendable {
        let date: String
        let name: String
        let isWorkday: Bool
    }
    let year: Int
    let source: String
    let updatedAt: Date
    let days: [Day]
}

/// 兼容 NateScarlet/holiday-cn 公开 JSON 结构的解码模型
struct HolidayCNPayload: Decodable {
    struct Day: Decodable {
        let date: String
        let name: String
        let isOffDay: Bool
    }
    let year: Int
    let papers: [String]?
    let days: [Day]
}

enum HolidayImportError: LocalizedError {
    case invalidData
    var errorDescription: String? { "节假日文件无效：请检查年份、来源、更新时间及日期（yyyy-MM-dd），日期不可重复。" }
}

public struct HolidayProvider: Sendable {
    static let storageKey = "holiday.datasets.v1"
    static let officialSource = "https://www.beijing.gov.cn/zhengce/zhengcefagui/202511/t20251104_4258873.html"

    /// 与导入校验保持一致，统一采用公历做年份和 yyyy-MM-dd 匹配。
    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    private struct CacheState {
        let rawData: Data?
        let datasets: [HolidayDataset]
        let lookup: [Int: [String: HolidayType]]
    }

    private static var cache: CacheState?

    public init() {}

    static var datasets: [HolidayDataset] {
        loadState().datasets
    }

    /// 读取并缓存已存储的节假日数据集；若持久化数据损坏则安全回退到内置 2026 年数据，避免启动崩溃。
    private static func loadState() -> CacheState {
        let data = UserDefaults.standard.data(forKey: storageKey)
        if let cache, cache.rawData == data {
            return cache
        }
        var resolved: [HolidayDataset] = [builtIn]
        if let data, let imported = try? JSONDecoder().decode([HolidayDataset].self, from: data) {
            resolved = imported.contains(where: { $0.year == 2026 }) ? imported : [builtIn] + imported
        }
        let lookup = buildLookup(from: resolved)
        let state = CacheState(rawData: data, datasets: resolved, lookup: lookup)
        cache = state
        return state
    }

    private static func buildLookup(from datasets: [HolidayDataset]) -> [Int: [String: HolidayType]] {
        var result = [Int: [String: HolidayType]]()
        for dataset in datasets {
            var yearMap = [String: HolidayType](minimumCapacity: dataset.days.count)
            for day in dataset.days {
                yearMap[day.date] = day.isWorkday ? .workday(reason: day.name) : .holiday(name: day.name)
            }
            result[dataset.year] = yearMap
        }
        return result
    }

    /// 从本地 JSON 导入节假日数据（兼容本应用格式与 holiday-cn 格式），校验通过后按年替换持久化。
    static func importData(_ data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dataset: HolidayDataset
        if let native = try? decoder.decode(HolidayDataset.self, from: data) {
            dataset = native
        } else {
            dataset = try decodeRemoteDataset(from: data, fallbackSource: "手动导入（holiday-cn）")
        }
        try saveDataset(dataset)
    }

    /// 将 NateScarlet/holiday-cn 公开格式转换为内部 HolidayDataset 模型。
    static func decodeRemoteDataset(
        from data: Data,
        fallbackSource: String,
        updatedAt: Date = Date()
    ) throws -> HolidayDataset {
        let payload = try JSONDecoder().decode(HolidayCNPayload.self, from: data)
        let source = payload.papers?
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            ?? fallbackSource
        let days = payload.days.map { day in
            let isWorkday = !day.isOffDay
            let displayName: String
            if isWorkday && !day.name.hasSuffix("补班") {
                displayName = day.name + "补班"
            } else {
                displayName = day.name
            }
            return HolidayDataset.Day(date: day.date, name: displayName, isWorkday: isWorkday)
        }
        return HolidayDataset(year: payload.year, source: source, updatedAt: updatedAt, days: days)
    }

    /// 校验单年节假日数据集并原子更新持久化存储与内存缓存。
    /// - Returns: 是否相对当前存储发生了实际内容变化（天数或日期明细变更）。
    @discardableResult
    static func saveDataset(_ dataset: HolidayDataset) throws -> Bool {
        try validate(dataset)
        let current = datasets
        let previous = current.first(where: { $0.year == dataset.year })
        let contentChanged = previous?.days != dataset.days || previous?.source != dataset.source

        var updated = current.filter { $0.year != dataset.year }
        updated.append(dataset)
        let encoded = try JSONEncoder().encode(updated)
        UserDefaults.standard.set(encoded, forKey: storageKey)
        cache = CacheState(rawData: encoded, datasets: updated, lookup: buildLookup(from: updated))
        return contentChanged
    }

    static func validate(_ dataset: HolidayDataset) throws {
        guard (1900...2200).contains(dataset.year),
              !dataset.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !dataset.days.isEmpty,
              Set(dataset.days.map(\.date)).count == dataset.days.count else { throw HolidayImportError.invalidData }
        let formatter = DateFormatter()
        formatter.calendar = gregorianCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        for day in dataset.days {
            guard let date = formatter.date(from: day.date),
                  formatter.string(from: date) == day.date,
                  day.date.hasPrefix("\(dataset.year)-"), !day.name.isEmpty else { throw HolidayImportError.invalidData }
        }
    }

    static func missingYears(in range: ClosedRange<Date>) -> [Int] {
        let years = gregorianCalendar.component(.year, from: range.lowerBound)...gregorianCalendar.component(.year, from: range.upperBound)
        let available = Set(datasets.map(\.year))
        return years.filter { !available.contains($0) }
    }

    public func checkHoliday(on date: Date) -> HolidayType? {
        let c = Self.gregorianCalendar.dateComponents([.year, .month, .day], from: date)
        guard let year = c.year, let month = c.month, let day = c.day else { return nil }
        let key = String(format: "%04d-%02d-%02d", year, month, day)
        return Self.loadState().lookup[year]?[key]
    }

    static let builtIn: HolidayDataset = {
        var days: [HolidayDataset.Day] = []
        func holiday(_ month: Int, _ range: ClosedRange<Int>, _ name: String) {
            days += range.map { .init(date: String(format: "2026-%02d-%02d", month, $0), name: name, isWorkday: false) }
        }
        func work(_ month: Int, _ day: Int, _ name: String) {
            days.append(.init(date: String(format: "2026-%02d-%02d", month, day), name: name, isWorkday: true))
        }
        holiday(1, 1...3, "元旦"); work(1, 4, "元旦补班")
        holiday(2, 15...23, "春节"); work(2, 14, "春节补班"); work(2, 28, "春节补班")
        holiday(4, 4...6, "清明节")
        holiday(5, 1...5, "劳动节"); work(5, 9, "劳动节补班")
        holiday(6, 19...21, "端午节")
        holiday(9, 25...27, "中秋节")
        holiday(10, 1...7, "国庆节"); work(9, 20, "国庆节补班"); work(10, 10, "国庆节补班")
        return HolidayDataset(year: 2026, source: officialSource,
            updatedAt: ISO8601DateFormatter().date(from: "2025-11-04T00:00:00Z")!, days: days)
    }()
}
