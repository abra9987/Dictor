import Foundation

#if DEBUG
extension DictorSelfTest {
    /// Квартал в «Статистике»: с чем он сравнивается и что в его столбиках.
    static func testQuarterStatistics() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // Неделя с понедельника: четвёртый квартал 2026 года начинается в
        // четверг, и первая неделя — общая с третьим.
        calendar.firstWeekday = 2
        func date(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
        }
        func usage(_ month: Int, _ day: Int, words: Int) -> DailyDictationUsage {
            DailyDictationUsage(day: dictationUsageDayKey(for: date(month, day), calendar: calendar),
                                dictationCount: 1, characterCount: words * 58 / 10)
        }
        func quarter(_ usage: [DailyDictationUsage], now: Date) -> StatsSummary {
            StatsCalculator.summary(period: .quarter, usage: usage, entries: [],
                                    language: .english, calendar: calendar, now: now)
        }

        // Прошлый квартал — июль–сентябрь по то же число, а не сам текущий.
        let compared = quarter([usage(7, 1, words: 100), usage(9, 22, words: 100),
                                usage(9, 25, words: 5_000),
                                usage(10, 1, words: 300), usage(12, 22, words: 100)],
                               now: date(12, 22))
        try expect(compared.words, equals: 400, "the quarter counts its own days")
        try expect(compared.previousWords, equals: 200,
                   "the quarter is compared with the previous one up to the same date")
        try expect(compared.deltaPercent, equals: Optional(100),
                   "twice as many words must not read as +0%")
    }
}
#endif
