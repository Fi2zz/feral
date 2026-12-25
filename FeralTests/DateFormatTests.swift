@testable import FeralSharedCore
import Foundation
import Testing

@testable import Feral

@Suite("日期文案")
struct DateFormatTests {
    @Test("用量重置时间显示为 M/d HH:mm")
    func shortDateTime() throws {
        let date = try #require(
            Calendar.current.date(
                from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 29)
            )
        )

        #expect(DateFormat.shortDateTimeText(date) == "9/30 23:29")
    }

    @Test("按日范围显示为 yyyy年M月d日")
    func yearMonthDay() throws {
        let date = try #require(
            Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 4))
        )

        #expect(DateFormat.yearMonthDayText(date) == "2026年12月4日")
    }
}
