import Foundation
import NaturalLanguage

// Чужой язык в русской диктовке.
//
// Parakeet в режиме «Авто» сам выбирает язык из 25, и на короткой русской
// фразе иногда выбирает соседний: «ano» вместо «ага», «Хетцнері» с
// украинской «і». FluidAudio умеет только запретить алфавит целиком
// («Кириллица»), а это убивает английские термины, без которых диктовка
// разработчика не обходится. Поэтому алфавит не запрещается, а проверяется
// результат.
//
// Решение принимается по языкам этого Mac, а не по догадке: если среди них
// есть русский и нет латинских славянских, чешский ответ — заведомо
// ослышка, и та же запись распознаётся ещё раз с кириллицей. Чех, у которого
// в системе чешский, ничего этого не заметит.
//
// Кириллица и английский, выбранные вместе, — тот же приём, но по прямому
// выбору человека (DictationLanguage.retriesThirdLanguage):
// языки Mac не важны, и повторяется ответ на любом третьем языке, а не
// только на славянском («Papa was trī.» вместо русской фразы).

enum ForeignLanguageGuard {
    struct Policy: Equatable, Sendable {
        /// Ответ целиком латиницей на латинском славянском языке —
        /// распознать ещё раз с кириллицей.
        var retriesLatinSlavic: Bool
        /// Украинские и белорусские буквы в русском тексте — заменить
        /// русскими.
        var foldsNonRussianCyrillic: Bool
        /// Человек сам сказал, что других языков, кроме кириллических и
        /// английского, не будет.
        var retriesThirdLanguage = false

        static let off = Policy(retriesLatinSlavic: false, foldsNonRussianCyrillic: false)
    }

    private static let latinSlavicCodes: Set<String> = ["cs", "sk", "pl", "sl", "hr", "bs", "sr"]
    private static let otherCyrillicCodes: Set<String> = ["uk", "be", "bg", "sr", "mk"]

    static func policy(for language: DictationLanguage,
                       preferredLanguages: [String] = Locale.preferredLanguages) -> Policy {
        // В наборе с украинским его буквы — не ослышка.
        let onlyRussianCyrillic = language.languages.filter(\.isCyrillic) == [.russian]
        if language.languages.count > 1 {
            return Policy(retriesLatinSlavic: language.retriesThirdLanguage,
                          foldsNonRussianCyrillic: onlyRussianCyrillic,
                          retriesThirdLanguage: language.retriesThirdLanguage)
        }
        let codes = Set(preferredLanguages.map {
            String($0.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
        })
        guard codes.contains("ru") else { return .off }
        let folds = codes.isDisjoint(with: otherCyrillicCodes)
        switch language {
        case .auto:
            return Policy(retriesLatinSlavic: codes.isDisjoint(with: latinSlavicCodes),
                          foldsNonRussianCyrillic: folds)
        case .russian:
            // Кириллица и так обязательна: повторять нечего.
            return Policy(retriesLatinSlavic: false, foldsNonRussianCyrillic: folds)
        default:
            return .off
        }
    }

    /// Буквы, которых нет ни в английском, ни в русском, а в чешском,
    /// словацком, польском и хорватском есть.
    private static let latinSlavicLetters = Set("čďěňřšťůžąćęłńśźżĺľŕôđ")

    /// Порог уверенности, выше которого не поднялся ни один термин из
    /// проверочного набора (Telegram — 0,45, Ninja — 0,51), а «ano», «Tak jo»
    /// и «Nie wiem» — от 0,78 до 1,0.
    static let slavicConfidenceThreshold = 0.75

    /// Короткие служебные слова чешского, словацкого и польского. Определитель
    /// языка на коротких фразах ведёт себя по-разному на разных macOS: на 26
    /// «No a co» он считает английским. Фраза, целиком собранная из таких
    /// слов и с хотя бы одним, которого нет в английском, — славянская на
    /// любой системе. «Acme Co» сюда не попадает: «acme» не служебное слово.
    private static let slavicOnlyFunctionWords: Set<String> = [
        "co", "jo", "ano", "nie", "wiem", "jsem", "jest", "tak", "jak", "že", "się", "taky", "teda",
    ]
    private static let sharedFunctionWords: Set<String> = ["no", "a", "i", "to", "ale", "na"]

    static func isSlavicFunctionPhrase(_ text: String) -> Bool {
        let words = text.lowercased()
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
        guard !words.isEmpty else { return false }
        let all = words.allSatisfy { slavicOnlyFunctionWords.contains($0) || sharedFunctionWords.contains($0) }
        return all && words.contains(where: slavicOnlyFunctionWords.contains)
    }

    static func containsCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    static func needsCyrillicRetry(_ text: String) -> Bool {
        guard !containsCyrillic(text), text.contains(where: \.isLetter) else { return false }
        if isSlavicFunctionPhrase(text) { return true }
        if text.lowercased().contains(where: { latinSlavicLetters.contains($0) }) {
            return !isConfidentEnglish(text)
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.english, .czech, .slovak, .polish, .croatian]
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first else {
            return false
        }
        return language != .english && confidence >= slavicConfidenceThreshold
    }

    static func needsCyrillicRetry(_ text: String, policy: Policy) -> Bool {
        if policy.retriesThirdLanguage, isThirdLanguage(text) { return true }
        return policy.retriesLatinSlavic && needsCyrillicRetry(text)
    }

    /// Английская фраза, в которой чужая буква — только имя: «My flight to
    /// Zürich leaves at seven». Нужны четыре слова и высокая уверенность: на
    /// коротком «Papa was trī.» определитель тоже склоняется к английскому.
    /// Зовётся лишь там, где повтор назначила одна буква.
    private static func isConfidentEnglish(_ text: String) -> Bool {
        guard text.split(whereSeparator: \.isWhitespace).count >= 4 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return (recognizer.languageHypotheses(withMaximum: 1)[.english] ?? 0) >= 0.9
    }

    /// Буквы, с которыми пишут и по-английски: café, naïve.
    private static let englishLoanLetters = Set("éèêïçñ")

    /// Текст не русский и не английский. Повтор с кириллицей переписывает
    /// по-русски и английские слова, поэтому нужны твёрдые признаки: одно
    /// «Škoda» в русской фразе — ещё не чужой язык.
    static func isThirdLanguage(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter })
        let foreign = words.filter { word in
            word.unicodeScalars.contains { (0x00C0...0x024F).contains($0.value) }
                && word.contains { !$0.isASCII && !englishLoanLetters.contains($0)
                    && !containsCyrillic(String($0)) }
        }.count
        guard !containsCyrillic(text) else { return foreign >= 2 }
        if foreign > 0 { return !isConfidentEnglish(text) }
        // На одном слове определитель гадает: Merge — «румынский» с 0,84.
        guard words.count >= 3 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first else {
            return false
        }
        return language != .english && confidence >= 0.9
    }

    private static let cyrillicFolding: [Character: Character] = [
        "і": "и", "І": "И", "ї": "и", "Ї": "И", "є": "е", "Є": "Е",
        "ґ": "г", "Ґ": "Г", "ў": "у", "Ў": "У",
    ]

    static func foldNonRussianCyrillic(_ text: String) -> String {
        guard text.contains(where: { cyrillicFolding[$0] != nil }) else { return text }
        return String(text.map { cyrillicFolding[$0] ?? $0 })
    }
}

#if DEBUG
extension DictorSelfTest {
    static func testForeignLanguageGuard() throws {
        let russianMac = ForeignLanguageGuard.policy(for: .auto, preferredLanguages: ["ru-RU"])
        try expect(russianMac, equals: .init(retriesLatinSlavic: true, foldsNonRussianCyrillic: true),
                   "a Russian-only Mac in auto mode should guard against Czech and Ukrainian output")
        try expect(ForeignLanguageGuard.policy(for: .auto, preferredLanguages: ["ru-RU", "en-CA"]),
                   equals: russianMac, "English next to Russian keeps the guard on")
        try expect(ForeignLanguageGuard.policy(for: .auto, preferredLanguages: ["cs-CZ", "ru-RU"]),
                   equals: .init(retriesLatinSlavic: false, foldsNonRussianCyrillic: true),
                   "a Mac with Czech must keep Czech output")
        try expect(ForeignLanguageGuard.policy(for: .auto, preferredLanguages: ["uk-UA", "ru-RU"]),
                   equals: .init(retriesLatinSlavic: true, foldsNonRussianCyrillic: false),
                   "a Mac with Ukrainian must keep Ukrainian letters")
        try expect(ForeignLanguageGuard.policy(for: .auto, preferredLanguages: ["en-US"]),
                   equals: .off, "a Mac without Russian is left alone")
        try expect(ForeignLanguageGuard.policy(for: .english, preferredLanguages: ["ru-RU"]),
                   equals: .off, "an explicit Latin choice is left alone")

        let chosen = ForeignLanguageGuard.policy(for: .russianEnglish, preferredLanguages: ["pl-PL"])
        try expect(chosen, equals: .init(retriesLatinSlavic: true, foldsNonRussianCyrillic: true,
                                         retriesThirdLanguage: true),
                   "an explicit Russian + English choice outranks the languages of the Mac")
        try expect(DictationLanguage.russianEnglish.fluidLanguage == nil, equals: true,
                   "Russian + English must not forbid either script")
        // Выбранный язык нельзя ни повторять кириллицей, ни править по буквам.
        func policy(_ raw: String) -> ForeignLanguageGuard.Policy {
            ForeignLanguageGuard.policy(for: DictationLanguage(rawValue: raw)!, preferredLanguages: ["ru-RU"])
        }
        for text in ["ano", "Nie wiem", "Dobrze, zrobię to jutro.", "Ja, das ist gut"] {
            for raw in ["ru+pl", "ru+en+pl", "ru+de", "pl", "en+de"] {
                try expect(ForeignLanguageGuard.needsCyrillicRetry(text, policy: policy(raw)), equals: false,
                           "\(raw) must keep Latin text: \(text)")
            }
        }
        try expect(policy("ru+uk+en").foldsNonRussianCyrillic, equals: false,
                   "chosen Ukrainian keeps its letters")
        try expect(policy("ru+pl").foldsNonRussianCyrillic, equals: true,
                   "Russian is the only Cyrillic language here")
        // Первые пять придуманы по образцу настоящих ослышек.
        for text in ["Papa was trī.", "Eto wsegda možno.", "Počkej.", "dobre, tak ideme domov",
                     "Ну вот опять. Eto tože nuжno. Так što сделаем šest štuk?",
                     "Ja, das ist gut", "Bueno, vamos a ver", "ano"] {
            try expect(ForeignLanguageGuard.needsCyrillicRetry(text, policy: chosen), equals: true,
                       "a third language should be retried: \(text)")
        }
        for text in ["Claude Code MCP server", "npm run build", "Push to main", "Merge", "Kokoro",
                     "Cloudflare Tunnel DNS", "If anything is left.", "Hello, hello, how are you?",
                     "Café", "Купил Škoda вчера", "Смотри Claude Code и MCP server", ""] {
            try expect(ForeignLanguageGuard.needsCyrillicRetry(text, policy: chosen), equals: false,
                       "Russian, English and terms must not be retried: \(text)")
        }
        // Имя с чужой буквой не делает английскую фразу чужой: раньше она
        // целиком распознавалась заново русскими буквами.
        for text in ["My flight to Zürich leaves at seven in the morning",
                     "I talked to Mr. Müller about the contract yesterday",
                     "We are going to buy a new Škoda next week",
                     "The president Erdoğan will speak at the conference tomorrow"] {
            for guarding in [chosen, russianMac] {
                try expect(ForeignLanguageGuard.needsCyrillicRetry(text, policy: guarding), equals: false,
                           "an accented name must not cost an English sentence: \(text)")
            }
        }
        for text in ["Počkej.", "Dobře, udělám to zítra ráno.", "Dobrze, zrobię to jutro rano."] {
            for guarding in [chosen, russianMac] {
                try expect(ForeignLanguageGuard.needsCyrillicRetry(text, policy: guarding), equals: true,
                           "a real Slavic answer is still retried: \(text)")
            }
        }
        try expect(ForeignLanguageGuard.needsCyrillicRetry("Papa was trī.", policy: russianMac),
                   equals: false, "auto mode only looks for Slavic output")

        for text in ["ano", "Ano.", "Tak jo.", "Nie wiem", "No a co", "Dobře, udělám to.", "Jasně"] {
            try expect(ForeignLanguageGuard.needsCyrillicRetry(text), equals: true,
                       "Latin-script Slavic output should be retried with Cyrillic: \(text)")
        }
        // Термины и английские фразы, которые человек и правда диктует.
        for text in ["Claude Code", "Telegram", "Ninja", "UI", "Hetzner", "Pixel Rig", "MCP server",
                     "Merge", "Cloudflare", "Supabase", "Vercel", "Kokoro", "Facebook Marketplace",
                     "I was literally dead in sight.", "Better tell your sub agent to do that.",
                     "Нажми ano", "Ок", "", "Acme Co", "No", "To a na"] {
            try expect(ForeignLanguageGuard.needsCyrillicRetry(text), equals: false,
                       "terms, English and Cyrillic text must not be retried: \(text)")
        }

        try expect(ForeignLanguageGuard.foldNonRussianCyrillic("Либо на Хетцнері. Її Ґанок"),
                   equals: "Либо на Хетцнери. Ии Ганок",
                   "Ukrainian letters in Russian text should fold to Russian ones")
        try expect(ForeignLanguageGuard.foldNonRussianCyrillic("Обычный текст, Claude Code."),
                   equals: "Обычный текст, Claude Code.", "ordinary text must stay untouched")
    }
}
#endif
