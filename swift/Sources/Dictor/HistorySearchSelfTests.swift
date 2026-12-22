import Foundation

#if DEBUG
extension DictorSelfTest {
    /// Поиск в «Истории» — через тот же список, который показывает окно.
    static func testHistorySearch() throws {
        try MainActor.assumeIsolated {
            let short = "\u{0439}", composed = "\u{0451}"          // й, ё одним знаком
            let shortPair = "\u{0438}\u{0306}", dottedPair = "\u{0435}\u{0308}" // …и двумя
            let entries = ["Новый СЕРВЕР поднят", "Новы\(shortPair) сервер", "сини мех",
                           "\(composed)лка", "\(dottedPair)лка", "Call at five", "два  пробела"]
                .map { TranscriptHistoryEntry(text: $0) }
            let panel = DictorControlPanelApp()
            @MainActor func found(_ query: String) -> [Int] {
                panel.mainHistorySearch = query
                return panel.filteredMainHistory(from: entries).map(\.0)
            }
            try expect(found("  сервер "), equals: [0, 1], "case and outer spaces do not matter")
            try expect(found("новы\(short)"), equals: [0, 1], "«й» is found in either spelling")
            try expect(found("новы\(shortPair)"), equals: [0, 1],
                       "«й» typed as two characters is found in either spelling")
            try expect(found("\(composed)ЛКА"), equals: [3, 4], "«ё» is found in either spelling")
            try expect(found("син\(short)"), equals: [], "«и» is not «й»")
            try expect(found("CALL"), equals: [5], "Latin text is found in any case")
            try expect(found("два пробела"), equals: [], "a space in the query is one space")
            try expect(found("   ").count, equals: entries.count, "an empty query hides nothing")

            // Системный поиск без .literal находил «ё» в «СЕРВЕР».
            try expect(found(composed), equals: [3, 4], "«ё» is not a capital «Е»")
            let mixed = "СЕРВЕР и ёлка"
            try expect((mixed as NSString).range(of: composed,
                                                 options: historyMatchOptions(mixed, query: composed)).location,
                       equals: 9, "the highlight marks the letter the search found")

            // Прежнее правило — образец: новое обязано находить то же самое.
            for query in ["сер", "е", short, composed, "и", "л", " п", "нет такого"] {
                let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let old = entries.indices.filter { entries[$0].text.lowercased().contains(needle) }
                try expect(found(query), equals: old, "«\(query)» finds the same entries as before")
            }
        }
    }
}
#endif
