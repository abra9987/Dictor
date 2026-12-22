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

        // Прошлый квартал — столько же дней июля–сентября, а не сам текущий:
        // 22 декабря — 83-й день квартала, 83-й день прошлого — 21 сентября.
        let compared = quarter([usage(7, 1, words: 100), usage(9, 21, words: 100),
                                usage(9, 22, words: 5_000),
                                usage(10, 1, words: 300), usage(12, 22, words: 100)],
                               now: date(12, 22))
        try expect(compared.words, equals: 400, "the quarter counts its own days")
        try expect(compared.previousWords, equals: 200,
                   "the quarter is compared with as many days of the previous one")
        try expect(compared.deltaPercent, equals: Optional(100),
                   "twice as many words must not read as +0%")

        // Общая неделя на стыке кварталов: 28–30 сентября — не этот квартал.
        let everyDay = (0..<200).map { back -> DailyDictationUsage in
            let day = calendar.date(byAdding: .day, value: -back, to: date(12, 30))!
            return DailyDictationUsage(day: dictationUsageDayKey(for: day, calendar: calendar),
                                       dictationCount: 1, characterCount: 700 + back * 13)
        }
        let fourth = quarter(everyDay, now: date(12, 30))
        try expect(fourth.buckets.reduce(0) { $0 + $1.words }, equals: fourth.words,
                   "the weekly bars must add up to the headline total")
        try expect(fourth.buckets.first?.axisLabel, equals: Optional("Oct"),
                   "the first bar of the fourth quarter belongs to October")
        try expect(fourth.buckets.map(\.calloutLabel).prefix(2), equals: ["1–4 October", "5–11 October"],
                   "the hover label names the days the bar counts")
        try expect(fourth.buckets.last?.calloutLabel, equals: Optional("28–30 December"),
                   "the last bar ends today")
        let neighbour = quarter([usage(9, 30, words: 9_000), usage(10, 2, words: 10)],
                                now: date(12, 30))
        try expect(neighbour.buckets.map(\.words).max(), equals: Optional(10),
                   "30 September must not appear as «current»")

        // Второй квартал на день длиннее первого, и пары по неделям уводили
        // его последние столбики в сам второй квартал.
        let second = quarter([usage(3, 31, words: 50), usage(4, 1, words: 7_000)],
                             now: date(6, 30))
        try expect(second.buckets.contains { $0.previousWords > 50 }, equals: false,
                   "1 April is the current quarter, never «the previous period»")
        try expect(second.buckets.reduce(0) { $0 + $1.previousWords }, equals: 50,
                   "31 March is counted under exactly one grey bar")
        for summary in [compared, fourth, second] {
            try expect(summary.buckets.reduce(0) { $0 + $1.previousWords }, equals: summary.previousWords,
                       "«was N» and the grey bars must cover the same days")
        }
    }
}
#endif
