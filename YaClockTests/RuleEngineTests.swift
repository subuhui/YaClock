// @Author subuhui
// @Date 2026/7/12 10:21
// @Description [Test] 验证 YaClock 规则引擎在周重复、节假日调休、大小周、轮班周期以及临时覆盖下的计算正确性

import Testing
import Foundation
@testable import YaClock

struct RuleEngineTests {
    // 助手函数，方便构造 Date
    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return Calendar.current.date(from: comps)!
    }
    
    @Test func testWeeklyRule() async throws {
        // 设为忽略节假日，以确保基础每周重复规则不受全局设置干扰

        
        let engine = RuleEngine()
        let holidays = HolidayProvider()
        
        // 查询 2026年1月1日(周四) 到 2026年1月7日(周三)
        let start = makeDate(year: 2026, month: 1, day: 1)
        let end = makeDate(year: 2026, month: 1, day: 7)
        
        let schedule = Schedule(
            name: "每周二四响铃",
            time: LocalTime(hour: 7, minute: 30),
            rule: .weekly(WeeklyRule(repeatDays: [3, 5])), // 3 = 周二, 5 = 周四
            startDate: start
        )
        
        let occurrences = engine.generateOccurrences(
            for: schedule,
            overrides: [],
            holidays: holidays,
            in: start...end,
            holidayPolicy: .ignoreHoliday
        )
        
        // 2026年1月1日(周四) -> 应响
        // 2026年1月6日(周二) -> 应响
        #expect(occurrences.count == 2)
        #expect(Calendar.current.component(.weekday, from: occurrences[0].fireDate) == 5)
        #expect(Calendar.current.component(.weekday, from: occurrences[1].fireDate) == 3)
    }
    
    @Test func testWeeklyRuleWithGlobalHolidayPolicy() async throws {
        // [Test] 验证在全局设定“跳过节假日”时，普通的每周重复闹钟在法定假期中能被自动过滤（不响）

        
        let engine = RuleEngine()
        let holidays = HolidayProvider()
        
        // 2026年元旦：1月1日(周四，放假)
        let start = makeDate(year: 2026, month: 1, day: 1)
        let end = makeDate(year: 2026, month: 1, day: 1)
        
        let schedule = Schedule(
            name: "每周工作日闹钟",
            time: LocalTime(hour: 7, minute: 0),
            rule: .weekly(WeeklyRule(repeatDays: [2, 3, 4, 5, 6])), // 周一至五
            startDate: start
        )
        
        let occurrences = engine.generateOccurrences(
            for: schedule,
            overrides: [],
            holidays: holidays,
            in: start...end,
            holidayPolicy: .skipHoliday
        )
        
        // 元旦这天应被过滤跳过
        #expect(occurrences.isEmpty)
    }
    
    @Test func testChineseWorkdayRule() async throws {
        let engine = RuleEngine()
        let holidays = HolidayProvider()
        
        // 2026年国庆节/中秋节附近：9月20日(周日，国庆补班)，9月25日(周五，中秋放假)，10月1日(周四，国庆节放假)，10月10日(周六，国庆补班)
        // 我们查 2026-09-18 到 2026-10-12 期间
        let start = makeDate(year: 2026, month: 9, day: 18)
        let end = makeDate(year: 2026, month: 10, day: 12)
        
        let schedule = Schedule(
            name: "节假日调休闹钟",
            time: LocalTime(hour: 8, minute: 0),
            rule: .chineseWorkday(ChineseWorkdayRule(policy: .followHoliday, repeatDays: [2, 3, 4, 5, 6])), // 周一至周五响
            startDate: start
        )
        
        let occurrences = engine.generateOccurrences(
            for: schedule,
            overrides: [],
            holidays: holidays,
            in: start...end,
            holidayPolicy: .ignoreHoliday
        )
        
        let ringDates = occurrences.map { calendarDateTuple(from: $0.fireDate) }
        
        // 9-20(周日国庆补班, 强行响)
        #expect(ringDates.contains(where: { $0 == (2026, 9, 20) }))
        // 9-21 至 9-24(周一至周四, 基础工作日, 响)
        #expect(ringDates.contains(where: { $0 == (2026, 9, 21) }))
        #expect(ringDates.contains(where: { $0 == (2026, 9, 24) }))
        // 9-25(周五本应响，但中秋放假，被过滤不响)
        #expect(!ringDates.contains(where: { $0 == (2026, 9, 25) }))
        // 9-28 至 9-30(周一至周三, 响)
        #expect(ringDates.contains(where: { $0 == (2026, 9, 28) }))
        #expect(ringDates.contains(where: { $0 == (2026, 9, 29) }))
        #expect(ringDates.contains(where: { $0 == (2026, 9, 30) }))
        
        // 10-1 至 10-7 国庆放假期间不响
        #expect(!ringDates.contains(where: { $0 == (2026, 10, 1) }))
        #expect(!ringDates.contains(where: { $0 == (2026, 10, 2) }))
        #expect(!ringDates.contains(where: { $0 == (2026, 10, 5) }))
        #expect(!ringDates.contains(where: { $0 == (2026, 10, 7) }))
        
        // 10-10(周六国庆补班, 强行响)
        #expect(ringDates.contains(where: { $0 == (2026, 10, 10) }))
    }
    
    @Test func testHolidayProvider2026Data() async throws {
        let holidays = HolidayProvider()
        
        // 验证元旦放假与补班 (1.1 - 1.3 假, 1.4 补班)
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 1, day: 1)) == .holiday(name: "元旦"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 1, day: 3)) == .holiday(name: "元旦"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 1, day: 4)) == .workday(reason: "元旦补班"))
        
        // 验证春节放假与补班 (2.14 补班, 2.15-2.23 假, 2.28 补班)
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 2, day: 14)) == .workday(reason: "春节补班"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 2, day: 15)) == .holiday(name: "春节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 2, day: 17)) == .holiday(name: "春节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 2, day: 23)) == .holiday(name: "春节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 2, day: 28)) == .workday(reason: "春节补班"))
        
        // 验证清明节 (4.4 - 4.6 假)
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 4, day: 4)) == .holiday(name: "清明节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 4, day: 6)) == .holiday(name: "清明节"))
        
        // 验证劳动节 (5.1 - 5.5 假, 5.9 补班)
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 5, day: 1)) == .holiday(name: "劳动节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 5, day: 5)) == .holiday(name: "劳动节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 5, day: 9)) == .workday(reason: "劳动节补班"))
        
        // 验证端午节 (6.19 - 6.21 假)
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 6, day: 19)) == .holiday(name: "端午节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 6, day: 21)) == .holiday(name: "端午节"))
        
        // 验证中秋节 (9.25 - 9.27 假)
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 9, day: 25)) == .holiday(name: "中秋节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 9, day: 27)) == .holiday(name: "中秋节"))
        
        // 验证国庆节 (9.20 补班, 10.1 - 10.7 假, 10.10 补班)
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 9, day: 20)) == .workday(reason: "国庆节补班"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 10, day: 1)) == .holiday(name: "国庆节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 10, day: 7)) == .holiday(name: "国庆节"))
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 10, day: 10)) == .workday(reason: "国庆节补班"))
        
        // 验证普通非节假日
        #expect(holidays.checkHoliday(on: makeDate(year: 2026, month: 3, day: 15)) == nil)
    }
    
    @Test func testAlternatingWeeksRule() async throws {
        let engine = RuleEngine()
        let holidays = HolidayProvider()
        
        // 锚点定在 2026-01-05（周一），设定其为 A周。
        // A周：周一响，周六响
        // B周：周一响，周六不响
        let anchorDate = makeDate(year: 2026, month: 1, day: 5)
        let rule = AlternatingWeeksRule(
            anchorDate: anchorDate,
            anchorWeekType: .weekA,
            weekAWorkdays: [2, 7], // 2 = 周一, 7 = 周六
            weekBWorkdays: [2]
        )
        // 查询 2026年1月5日(周一，A周) 到 2026年1月18日(周日，B周结束)
        let start = makeDate(year: 2026, month: 1, day: 5)
        let end = makeDate(year: 2026, month: 1, day: 18)
        
        let schedule = Schedule(
            name: "大小周闹钟",
            time: LocalTime(hour: 9, minute: 0),
            rule: .alternatingWeeks(rule),
            startDate: start
        )
        
        let occurrences = engine.generateOccurrences(
            for: schedule,
            overrides: [],
            holidays: holidays,
            in: start...end,
            holidayPolicy: .ignoreHoliday
        )
        
        let ringDates = occurrences.map { calendarDateTuple(from: $0.fireDate) }
        
        // A周周一 (1月5日) 响，A周周六 (1月10日) 响
        #expect(ringDates.contains(where: { $0 == (2026, 1, 5) }))
        #expect(ringDates.contains(where: { $0 == (2026, 1, 10) }))
        
        // B周周一 (1月12日) 响，B周周六 (1月17日) 不响
        #expect(ringDates.contains(where: { $0 == (2026, 1, 12) }))
        #expect(!ringDates.contains(where: { $0 == (2026, 1, 17) }))
    }
    
    @Test func testCycleRule() async throws {
        let engine = RuleEngine()
        let holidays = HolidayProvider()
        
        // 轮班周期：白班(响)，夜班(响)，休息(不响)
        let cycleDays = [
            CycleDay(name: "白班", isWorking: true, isRinging: true),
            CycleDay(name: "夜班", isWorking: true, isRinging: true),
            CycleDay(name: "休息", isWorking: false, isRinging: false)
        ]
        // 锚点定在 2026-01-01 (周四)
        let anchor = makeDate(year: 2026, month: 1, day: 1)
        
        // 查询 1月1日(周四) 到 1月6日(周二)
        let start = makeDate(year: 2026, month: 1, day: 1)
        let end = makeDate(year: 2026, month: 1, day: 6)
        
        let schedule = Schedule(
            name: "轮班闹钟",
            time: LocalTime(hour: 8, minute: 30),
            rule: .cycle(CycleRule(anchorDate: anchor, cycleDays: cycleDays)),
            startDate: start
        )
        
        let occurrences = engine.generateOccurrences(
            for: schedule,
            overrides: [],
            holidays: holidays,
            in: start...end,
            holidayPolicy: .ignoreHoliday
        )
        
        let ringDates = occurrences.map { calendarDateTuple(from: $0.fireDate) }
        
        // 1-1：白班 -> 响
        // 1-2：夜班 -> 响
        // 1-3：休息 -> 不响
        // 1-4：白班 -> 响
        // 1-5：夜班 -> 响
        // 1-6：休息 -> 不响
        #expect(ringDates.contains(where: { $0 == (2026, 1, 1) }))
        #expect(ringDates.contains(where: { $0 == (2026, 1, 2) }))
        #expect(!ringDates.contains(where: { $0 == (2026, 1, 3) }))
        #expect(ringDates.contains(where: { $0 == (2026, 1, 4) }))
        #expect(ringDates.contains(where: { $0 == (2026, 1, 5) }))
        #expect(!ringDates.contains(where: { $0 == (2026, 1, 6) }))
    }
    
    @Test func testScheduleOverride() async throws {
        let engine = RuleEngine()
        let holidays = HolidayProvider()
        
        let scheduleID = UUID()
        
        // 2026-01-05 (周一) 设定为 skip
        // 2026-01-06 (周二) 设定为 changeTime 为 09:00
        // 2026-01-10 (周六) 设定为 forceWorking (强制响)
        let skipOverride = ScheduleOverride(scheduleID: scheduleID, targetDate: makeDate(year: 2026, month: 1, day: 5), action: .skip)
        let changeTimeOverride = ScheduleOverride(scheduleID: scheduleID, targetDate: makeDate(year: 2026, month: 1, day: 6), action: .changeTime(LocalTime(hour: 9, minute: 0)))
        let forceOverride = ScheduleOverride(scheduleID: scheduleID, targetDate: makeDate(year: 2026, month: 1, day: 10), action: .forceWorking)
        
        let start = makeDate(year: 2026, month: 1, day: 5)
        let end = makeDate(year: 2026, month: 1, day: 11)
        
        let schedule = Schedule(
            id: scheduleID,
            name: "普通作息",
            time: LocalTime(hour: 7, minute: 0),
            rule: .weekly(WeeklyRule(repeatDays: [2, 3, 4, 5, 6])), // 周一至五
            startDate: start
        )
        
        let occurrences = engine.generateOccurrences(
            for: schedule,
            overrides: [skipOverride, changeTimeOverride, forceOverride],
            holidays: holidays,
            in: start...end,
            holidayPolicy: .ignoreHoliday
        )
        
        // 1-5 (周一, 本来响, 被 skip) -> 不响
        #expect(!occurrences.contains(where: { calendarDateTuple(from: $0.fireDate) == (2026, 1, 5) }))
        
        // 1-06 (周二, 修改时间为 9:00) -> 响且时间是 9:00
        let tuesdayOccurrence = occurrences.first { calendarDateTuple(from: $0.fireDate) == (2026, 1, 6) }
        #expect(tuesdayOccurrence != nil)
        #expect(Calendar.current.component(.hour, from: tuesdayOccurrence!.fireDate) == 9)
        #expect(Calendar.current.component(.minute, from: tuesdayOccurrence!.fireDate) == 0)
        
        // 1-10 (周六, 本来不响, 强制响) -> 响且时间是 7:00
        let saturdayOccurrence = occurrences.first { calendarDateTuple(from: $0.fireDate) == (2026, 1, 10) }
        #expect(saturdayOccurrence != nil)
        #expect(Calendar.current.component(.hour, from: saturdayOccurrence!.fireDate) == 7)
        #expect(Calendar.current.component(.minute, from: saturdayOccurrence!.fireDate) == 0)
    }
    
    // 提取年月日的助手函数
    private func calendarDateTuple(from date: Date) -> (Int, Int, Int) {
        let comp = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return (comp.year!, comp.month!, comp.day!)
    }
}
