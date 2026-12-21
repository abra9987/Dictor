import FluidAudio
import Foundation

// На каких языках человек диктует: один, несколько или «Авто».
//
// Модель сама выбирает язык и отдельный язык запретить не умеет: подсказка
// FluidAudio фильтрует только алфавит. Поэтому из набора языков выводятся
// ровно две вещи: подсказка алфавита (`fluidLanguage`), если он у всех
// общий, и повтор кириллицей (ForeignLanguageGuard), если рядом с кириллицей
// выбран только английский. Подписи в окне обещают не больше этого.

/// Один язык. Коды совпадают с `Language` из FluidAudio.
enum SpeechLanguage: String, CaseIterable, Sendable {
    // Порядок задаёт и порядок кодов в сохранённой настройке: «ru+en».
    case russian = "ru"
    case english = "en"
    case ukrainian = "uk"
    case bulgarian = "bg"
    case greek = "el"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case italian = "it"
    case portuguese = "pt"
    case dutch = "nl"
    case polish = "pl"
    case czech = "cs"
    case slovak = "sk"
    case slovenian = "sl"
    case croatian = "hr"
    case romanian = "ro"
    case hungarian = "hu"
    case danish = "da"
    case swedish = "sv"
    case finnish = "fi"
    case estonian = "et"
    case latvian = "lv"
    case lithuanian = "lt"
    case maltese = "mt"
    // Модель этих трёх официально не знает (25 языков Parakeet v3), но
    // раньше Dictor их предлагал: сохранённый выбор должен читаться.
    case belarusian = "be"
    case serbian = "sr"
    case bosnian = "bs"

    var isSupportedByModel: Bool {
        ![.belarusian, .serbian, .bosnian].contains(self)
    }

    static let supported = allCases.filter(\.isSupportedByModel)

    /// nil — язык, которого нет в FluidAudio; самотест требует, чтобы таких
    /// не было.
    var fluidLanguage: Language? { Language(rawValue: rawValue) }

    var isCyrillic: Bool { fluidLanguage?.script == .cyrillic }

    /// «Русский» — названия берём у системы, а не держим свой список.
    func name(_ interfaceLanguage: InterfaceLanguage) -> String {
        let locale = Locale(identifier: interfaceLanguage == .russian ? "ru" : "en")
        let name = locale.localizedString(forLanguageCode: rawValue) ?? rawValue
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }
}

/// Выбор человека. Пустой набор — «Авто».
struct DictationLanguage: RawRepresentable, Hashable, Sendable {
    let languages: [SpeechLanguage]

    init(_ languages: Set<SpeechLanguage>) {
        self.languages = SpeechLanguage.allCases.filter(languages.contains)
    }

    /// «auto», «ru», «ru+en». Прежние одиночные значения читаются как есть.
    init?(rawValue: String) {
        if rawValue == "auto" {
            self.init([])
            return
        }
        let known = rawValue.split(separator: "+").compactMap { SpeechLanguage(rawValue: String($0)) }
        guard !known.isEmpty else { return nil }
        self.init(Set(known))
    }

    var rawValue: String {
        isAuto ? "auto" : languages.map(\.rawValue).joined(separator: "+")
    }

    static let auto = DictationLanguage([])
    static let russian = DictationLanguage([.russian])
    static let english = DictationLanguage([.english])
    static let russianEnglish = DictationLanguage([.russian, .english])

    var isAuto: Bool { languages.isEmpty }

    func contains(_ language: SpeechLanguage) -> Bool { languages.contains(language) }

    func adding(_ language: SpeechLanguage) -> DictationLanguage {
        DictationLanguage(Set(languages).union([language]))
    }

    /// Без последнего языка выбор снова «Авто»: пустого состояния нет.
    func removing(_ language: SpeechLanguage) -> DictationLanguage {
        DictationLanguage(Set(languages).subtracting([language]))
    }

    /// Подсказка алфавита для декодера. Разные алфавиты в наборе — подсказки
    /// нет, иначе один из языков стал бы невозможен. В наборе из нескольких
    /// латинских французский первым не берём: для него FluidAudio ещё и
    /// вычищает английские слова.
    var fluidLanguage: Language? {
        let hints = languages.compactMap(\.fluidLanguage)
        guard let first = hints.first, hints.count == languages.count,
              hints.allSatisfy({ $0.script == first.script }) else { return nil }
        return hints.first { $0 != .french } ?? first
    }

    /// Кириллица и английский, больше ничего: любой другой ответ латиницей —
    /// ослышка, и запись можно распознать ещё раз кириллицей. С польским или
    /// немецким в наборе так нельзя: повтор испортил бы нужный текст.
    var retriesThirdLanguage: Bool {
        languages.contains(where: \.isCyrillic)
            && languages.filter { !$0.isCyrillic } == [.english]
    }

    /// Что предложить при первом запуске: языки этого Mac. К кириллице
    /// добавляется английский: без него термины и названия вышли бы русскими
    /// буквами.
    static func suggested(preferredLanguages: [String] = Locale.preferredLanguages) -> DictationLanguage {
        var found = Set(preferredLanguages.compactMap { identifier -> SpeechLanguage? in
            let code = identifier.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
            return code.flatMap { SpeechLanguage(rawValue: String($0)) }
        }.filter(\.isSupportedByModel))
        if !found.isEmpty, found.allSatisfy(\.isCyrillic) { found.insert(.english) }
        return DictationLanguage(found)
    }

    /// «Русский, английский» — для панели меню-бара и строк статуса.
    func summary(_ interfaceLanguage: InterfaceLanguage) -> String {
        guard !isAuto else {
            return localizedText("Определяются сами", "Detected automatically", language: interfaceLanguage)
        }
        // Длинный набор не влезает в строку настроек и в панель меню-бара.
        let shown = languages.count > 3 ? Array(languages.prefix(2)) : languages
        let names = shown.enumerated().map { index, language in
            let name = language.name(interfaceLanguage)
            // В русском названия языков внутри фразы — со строчной.
            return index > 0 && interfaceLanguage == .russian ? name.lowercased() : name
        }.joined(separator: ", ")
        let hidden = languages.count - shown.count
        return hidden == 0 ? names : names + localizedText(" и ещё \(hidden)", " and \(hidden) more",
                                                           language: interfaceLanguage)
    }

    /// Что этот выбор на самом деле меняет.
    func effectNote(_ interfaceLanguage: InterfaceLanguage) -> String {
        func t(_ russian: String, _ english: String) -> String {
            localizedText(russian, english, language: interfaceLanguage)
        }
        if isAuto {
            return t("Язык каждой фразы выбирает модель. На коротких фразах она может ошибиться",
                     "The model picks the language of each phrase. On short phrases it can guess wrong")
        }
        if retriesThirdLanguage {
            return t("Фразу, похожую на другой язык, Dictor распознаёт ещё раз",
                     "A phrase that looks like another language is transcribed again")
        }
        guard let hint = fluidLanguage else {
            return t("Можно говорить на любом из них. Случайный другой язык Dictor не отсеет",
                     "Speak any of them. A stray other language will not be filtered out")
        }
        switch hint.script {
        case .cyrillic:
            return t("Весь текст будет кириллицей, английские слова тоже",
                     "All text comes out in Cyrillic, English words included")
        case .latin:
            return t("Весь текст будет латиницей. Похожие языки модель может перепутать",
                     "All text comes out in Latin letters. Similar languages can still be mixed up")
        case .greek:
            return t("Весь текст будет греческими буквами", "All text comes out in Greek letters")
        }
    }
}

#if DEBUG
extension DictorSelfTest {
    static func testDictationLanguage() throws {
        // Старые сохранённые значения: выбор и поведение прежние.
        for raw in ["auto", "ru+en", "ru", "en", "de", "sr", "be", "bs"] {
            let parsed = DictationLanguage(rawValue: raw)
            try expect(parsed?.rawValue, equals: raw, "a stored language choice must survive an update")
        }
        try expect(DictationLanguage(rawValue: "en+ru"), equals: .russianEnglish,
                   "the order of codes must not matter")
        try expect(DictationLanguage(rawValue: "klingon") == nil, equals: true, "unknown codes are refused")
        for language in SpeechLanguage.allCases {
            try expect(language.fluidLanguage != nil, equals: true,
                       "FluidAudio must know \(language.rawValue)")
            try expect(DictationLanguage([language]).fluidLanguage, equals: language.fluidLanguage,
                       "a single language is its own hint")
        }
        try expect(SpeechLanguage.supported.count, equals: 25, "Parakeet v3 supports 25 languages")

        func choice(_ languages: SpeechLanguage...) -> DictationLanguage { DictationLanguage(Set(languages)) }
        try expect(DictationLanguage.auto.fluidLanguage == nil, equals: true, "auto forbids nothing")
        try expect(choice(.russian, .english).fluidLanguage == nil, equals: true,
                   "mixed scripts must both stay possible")
        try expect(choice(.russian, .ukrainian).fluidLanguage?.script, equals: .cyrillic,
                   "a Cyrillic-only choice asks for Cyrillic")
        try expect(choice(.french, .german).fluidLanguage, equals: .german,
                   "French next to another language must not strip English words")
        try expect(choice(.russian, .english).retriesThirdLanguage, equals: true, "Russian + English retries")
        try expect(choice(.ukrainian, .english).retriesThirdLanguage, equals: true, "Ukrainian + English retries")
        for safe in [choice(.russian, .polish), choice(.russian, .english, .polish), choice(.english),
                     choice(.russian), choice(.russian, .english, .greek), .auto] {
            try expect(safe.retriesThirdLanguage, equals: false,
                       "\(safe.rawValue) must never rewrite a chosen language")
        }

        try expect(DictationLanguage.suggested(preferredLanguages: ["ru-RU"]), equals: .russianEnglish,
                   "Russian alone would spell English terms in Cyrillic")
        try expect(DictationLanguage.suggested(preferredLanguages: ["de-DE", "en-US"]),
                   equals: choice(.german, .english), "the languages of the Mac are the suggestion")
        try expect(DictationLanguage.suggested(preferredLanguages: ["ja-JP"]), equals: .auto,
                   "an unsupported system language suggests nothing")
        try expect(DictationLanguage.russian.removing(.russian), equals: .auto,
                   "removing the last language returns to auto")
        try expect(DictationLanguage.russianEnglish.summary(.russian), equals: "Русский, английский",
                   "the summary reads as a phrase")
        try expect(choice(.russian, .english, .german, .polish).summary(.russian).hasSuffix(" и ещё 2"), equals: true,
                   "a long set must fit into one row")
        for interfaceLanguage in [InterfaceLanguage.russian, .english] {
            for language in SpeechLanguage.allCases {
                try expect(language.name(interfaceLanguage).lowercased() == language.rawValue, equals: false,
                           "the system must have a name for \(language.rawValue)")
            }
        }
    }
}
#endif
