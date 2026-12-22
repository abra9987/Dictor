import AppKit
import AVFoundation
import AudioToolbox
import Foundation
import CoreGraphics
import CryptoKit
import Darwin
import ApplicationServices
import FluidAudio
import IOKit
import QuartzCore
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Transcript corrections
//
// Deterministic local rewrite pass for words or phrases the model
// consistently mishears. Corrections are applied to the transcript
// text before paste/history, never to audio, and replacement text is
// used exactly as the user typed it.

enum SpeechModelTextRepair {
    /// Parakeet TDT v3 и Ultra (словарь у них общий) пишут `<unk>` там, где
    /// не нашлось токена. В русском это обычно «ё» внутри слова («мо<unk>»),
    /// но бывает и знак — кавычки, на месте которых выходило «ёподелиться».
    ///
    /// Для русского и автоопределения: `<unk>`, прижатый к букве, становится
    /// «е». Не «ё»: модель и так пишет «е» во всех остальных словах, и одна
    /// «ё» среди них выглядела ошибкой, а владелец «ё» не пользуется.
    /// Отдельно стоящий `<unk>` — не буква, он убирается. Для остальных
    /// языков токен убирается всегда: кириллице в английском тексте неоткуда
    /// взяться.
    ///
    /// Кавычки вокруг слова модель тоже пишет `<unk>`, вплотную к буквам:
    /// «нажми <unk>Сохранить<unk>». Правило «прижат к букве — значит „е“»
    /// делало из этого «еСохранитье», и с 1.11.1 таких диктовок набралось
    /// девять за две недели. Поэтому сначала ищутся пары: `<unk>` в начале
    /// слова и парный ему в конце слова становятся «», остальное — как раньше.
    static func apply(to text: String,
                      language: DictationLanguage = .auto) -> String {
        guard text.localizedCaseInsensitiveContains("<unk>") else { return text }

        let repairsLetter = language.isAuto || language.contains(.russian)

        // Метка вместо `<unk>`: дальше удобнее работать с массивом символов,
        // где каждая метка — один элемент.
        let marker: Character = "\u{E000}"
        let chars = Array(text.replacingOccurrences(of: "<unk>", with: String(marker),
                                                    options: .caseInsensitive))
        let roles = repairsLetter ? quoteRoles(in: chars, marker: marker) : [:]

        var result = ""
        result.reserveCapacity(chars.count)
        var removedAny = false

        for (position, character) in chars.enumerated() {
            guard character == marker else {
                result.append(character)
                continue
            }
            switch roles[position] {
            case .opening:
                result.append("«")
            case .closing:
                result.append("»")
            case .dropped:
                removedAny = true
            case nil:
                let next = position + 1 < chars.count ? chars[position + 1] : nil
                let touchesLetter = (result.last?.isLetter ?? false)
                    || next.map { $0.isLetter || $0 == marker } == true
                if repairsLetter, touchesLetter {
                    result.append(shouldCapitalize(before: result) ? "Е" : "е")
                } else {
                    removedAny = true
                }
            }
        }

        if removedAny {
            result = result
                .replacingOccurrences(of: #"\s+([.,!?;:])"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    private enum QuoteRole {
        case opening
        case closing
        /// Открывающая кавычка без пары перед заглавной или латиницей: буквой
        /// она быть не может («еAnyone»), кавычкой без пары — тоже.
        case dropped
    }

    /// Какие метки — кавычки. Открывающая стоит в начале слова (перед ней не
    /// буква, после — буква), закрывающая — в конце (перед ней не пробел,
    /// после — не буква).
    ///
    /// Перед заглавной или латинской буквой «ё» не бывает, так что такая
    /// открывающая — точно кавычка; пару ей ищем до точки, не дальше
    /// двенадцати слов («Забыли пароль?», «О, это AI, бла-бла»). Перед
    /// строчной это может быть «ёжик», поэтому кавычками считается только
    /// одно слово целиком: «<unk>хочу<unk>». «<unk>лка, мо<unk>» — это
    /// «елка» и «мое», а не цитата.
    private static func quoteRoles(in chars: [Character],
                                   marker: Character) -> [Int: QuoteRole] {
        func isOpening(_ i: Int) -> Bool {
            let before = i > 0 ? chars[i - 1] : nil
            guard before.map({ !$0.isLetter && $0 != marker }) ?? true else { return false }
            return i + 1 < chars.count && chars[i + 1].isLetter
        }
        func isClosing(_ i: Int) -> Bool {
            guard i > 0, !chars[i - 1].isWhitespace, chars[i - 1] != marker else { return false }
            return i + 1 >= chars.count || !(chars[i + 1].isLetter || chars[i + 1] == marker)
        }

        var roles: [Int: QuoteRole] = [:]
        var i = 0
        while i < chars.count {
            defer { i += 1 }
            guard chars[i] == marker, roles[i] == nil, isOpening(i) else { continue }
            let first = chars[i + 1]
            let certain = first.isUppercase || (first.isASCII && first.isLetter)
            var words = 1
            var closing: Int?
            var j = i + 1
            while j < chars.count {
                let c = chars[j]
                if c == marker {
                    if isClosing(j) { closing = j }
                    break
                }
                if c == "." || c.isNewline { break }
                if c.isWhitespace {
                    words += 1
                    if !certain || words > 12 { break }
                }
                if !certain, !c.isLetter, c != "-" { break }
                j += 1
            }
            if let closing {
                roles[i] = .opening
                roles[closing] = .closing
                i = closing
            } else if certain {
                roles[i] = .dropped
            }
        }
        return roles
    }

    /// Заглавная — только в начале слова, которое начинает предложение.
    private static func shouldCapitalize(before prefix: String) -> Bool {
        if prefix.last?.isLetter == true { return false }
        guard let last = prefix.last(where: { !$0.isWhitespace }) else { return true }
        return ".!?".contains(last)
    }
}

enum TranscriptCorrector {
    private struct Match {
        let range: NSRange
        let replacement: String
    }

    /// `lexicon` включает сопоставление по звучанию (см.
    /// `PhoneticTermMatcher`): без словаря, отличающего русское слово от
    /// названия, оно не работает вовсе, поэтому `nil` — это «только точные
    /// совпадения».
    static func apply(to text: String,
                      corrections: [TranscriptCorrection],
                      lexicon: WordLexicon? = nil) -> (text: String, appliedCount: Int) {
        let compiled = CompiledRules.shared.rules(for: corrections)
        let ordered = compiled.ordered

        guard !text.isEmpty, !compiled.rules.isEmpty else { return (text, 0) }

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var matches: [Match] = []
        let hasCyrillic = ForeignLanguageGuard.containsCyrillic(text)
        let addresses = BuiltInSpellings.addressRanges(in: text)

        for rule in compiled.rules {
            let correction = rule.correction
            if correction.cyrillicTextOnly, !hasCyrillic { continue }
            rule.regex.enumerateMatches(in: text, range: fullRange) { match, _, _ in
                guard let range = match?.range, range.location != NSNotFound else { return }
                guard !matches.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return }
                guard let found = Range(range, in: text) else { return }
                if rule.isBuiltInSpelling,
                   addresses.contains(where: { NSIntersectionRange($0, range).length > 0 }) { return }
                // Уже написанное правильно пропускаем: замена «SQL» на «SQL»
                // ничего не меняет, но попадает в счётчик правок.
                if text[found] == correction.replacement {
                    return
                }
                // Фильтр разрыва — только для правил, которым разрыв разрешён.
                // Раньше он стоял на всех: запись из двух слов или с дефисом
                // («по русски → по-русски», «что то → что-то», «e-mail →
                // email») сама содержит пробел, поэтому её точное совпадение
                // принималось за разорванное название и молча отбрасывалось
                // из-за служебного слова внутри.
                if rule.splitTolerant, !splitMatchAllowed(text[found]) { return }
                matches.append(Match(range: range, replacement: correction.replacement))
            }
        }

        // Созвучные варианты — после точных и только на свободных местах:
        // точное совпадение всегда сильнее догадки по звучанию. Записи идут в
        // исходном порядке, чтобы при равной близости побеждало слово человека.
        if let lexicon {
            for found in PhoneticTermMatcher.matches(in: text,
                                                     corrections: ordered,
                                                     occupied: matches.map(\.range),
                                                     lexicon: lexicon) {
                matches.append(Match(range: found.range, replacement: found.replacement))
            }
        }

        guard !matches.isEmpty else { return (text, 0) }

        let rewritten = NSMutableString(string: text)
        for match in matches.sorted(by: { $0.range.location > $1.range.location }) {
            rewritten.replaceCharacters(in: match.range, with: match.replacement)
        }
        return (rewritten as String, matches.count)
    }

    /// Одна очередь на все прогревы: параллельные задачи закончились бы в
    /// любом порядке, и в кэше мог остаться прошлый словарь. Приоритет высокий,
    /// потому что диктовка, попавшая на прогрев, ждёт его конца на том же замке.
    private static let warmUpQueue = DispatchQueue(label: "DictorCorrectionRules",
                                                   qos: .userInitiated)

    /// Собрать правила заранее, вне главного потока. Иначе это делала первая
    /// диктовка после запуска или правки словаря: 0,3 с сверх обычного между
    /// распознаванием и вставкой. Список — ровно тот, что получит `apply`.
    static func warmUp(_ corrections: [TranscriptCorrection]) {
        warmUpQueue.async { _ = CompiledRules.shared.rules(for: corrections) }
    }

    #if DEBUG
    static func waitForWarmUp() { warmUpQueue.sync {} }
    static func isWarm(for corrections: [TranscriptCorrection]) -> Bool {
        CompiledRules.shared.isCached(corrections)
    }
    #endif

    /// Скомпилированные правила для последнего набора записей.
    ///
    /// Раньше каждая диктовка заново нормализовала словарь, сортировала его и
    /// компилировала по регулярному выражению на запись — 315 штук, около
    /// 150 мс в отладочной сборке, — хотя словарь между диктовками почти
    /// никогда не меняется. Это время человек ждал после каждого отпускания
    /// клавиши. Набор хранится один: сравнить три сотни записей — микросекунды,
    /// а второго набора в работающем приложении нет.
    private final class CompiledRules: @unchecked Sendable {
        struct Rule {
            let regex: NSRegularExpression
            let correction: TranscriptCorrection
            /// Шаблон допускает разрыв внутри слова (см. `pattern(for:)`).
            let splitTolerant: Bool
            /// Запись встроенного набора: адресов она не касается.
            let isBuiltInSpelling: Bool
        }

        static let shared = CompiledRules()

        private let lock = NSLock()
        private var source: [TranscriptCorrection]?
        private var ordered: [TranscriptCorrection] = []
        private var rules: [Rule] = []

        #if DEBUG
        func isCached(_ corrections: [TranscriptCorrection]) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return source == corrections
        }
        #endif

        func rules(for corrections: [TranscriptCorrection]) -> (ordered: [TranscriptCorrection], rules: [Rule]) {
            lock.lock()
            defer { lock.unlock() }
            if source == corrections { return (ordered, rules) }

            // Предел шире пользовательского: сюда приходит и встроенный
            // набор написаний, который в настройках не хранится.
            let normalized = normalizedTranscriptCorrections(
                corrections,
                limit: MAX_TRANSCRIPT_CORRECTIONS + BuiltInSpellings.count
                    + LatinTermRestorations.count)
            let active = normalized.sorted { lhs, rhs in
                if lhs.source.count != rhs.source.count { return lhs.source.count > rhs.source.count }
                return lhs.source.localizedCaseInsensitiveCompare(rhs.source) == .orderedAscending
            }
            source = corrections
            ordered = normalized
            rules = active.compactMap { correction in
                guard let pattern = TranscriptCorrector.pattern(for: correction),
                      let regex = try? NSRegularExpression(pattern: pattern,
                                                           options: [.caseInsensitive])
                else { return nil }
                return Rule(regex: regex,
                            correction: correction,
                            splitTolerant: TranscriptCorrector.isSplitTolerant(correction),
                            isBuiltInSpelling: BuiltInSpellings.contains(correction))
            }
            return (ordered, rules)
        }
    }

    fileprivate static func pattern(for correction: TranscriptCorrection) -> String? {
        var parts = correction.source
            .split(whereSeparator: { $0.isWhitespace })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !parts.isEmpty else { return nil }
        if russianInflectionAllowed(for: correction), let last = parts.last {
            parts[parts.count - 1] = inflectedWordPattern(for: last,
                                                          splitTolerant: isSplitTolerant(correction))
        }
        let body = parts.joined(separator: #"\s+"#)
        if BuiltInSpellings.contains(correction) {
            // Точка или @ вплотную — это имя файла, домен или почта: «JSON» в
            // package.json — уже другой файл. Справа только латиница и цифры:
            // «в json.Потом» — пропущенный пробел, а не имя.
            return #"(?<![\p{L}\p{N}_.@])"# + body + #"(?![\p{L}\p{N}_])(?![.@][A-Za-z0-9])"#
        }
        return #"(?<![\p{L}\p{N}_])"# + body + #"(?![\p{L}\p{N}_])"#
    }

    /// Разрыв внутри названия разрешён только записи из одного слова с правом
    /// на падежи: в записи из нескольких слов пробел уже несёт смысл.
    fileprivate static func isSplitTolerant(_ correction: TranscriptCorrection) -> Bool {
        russianInflectionAllowed(for: correction)
            && correction.source.split(whereSeparator: { $0.isWhitespace }).count == 1
    }

    /// Разрыв, который модель ставит внутри названия: пробел или дефис.
    static let SPLIT_SEPARATORS: Set<Character> = [" ", "-"]

    /// Короткие служебные слова. Кусок разорванного названия, совпавший с
    /// одним из них, означает, что перед нами скорее обычная фраза, чем
    /// название: «графа на» складывается в «графана», «нам пай» — в «нампай»,
    /// «но ушен» — в «ноушен».
    ///
    /// Список закрыт по той же причине, что и окончания: всё, что он
    /// пропускает и что запрещает, можно перечислить и проверить самотестом
    /// `latin-terms`. Содержательных слов здесь нет нарочно — «пик», «код»,
    /// «бук» и есть половинки названий, ради которых правило существует.
    ///
    /// Два исключения — «кот» и «граф»: рядом с именем они складывались в
    /// название («кот Лины» — Kotlin, «граф Аня» — Grafana). Цена — «кот лин»,
    /// разорванный моделью, остаётся как есть.
    static let RUSSIAN_SPLIT_BLOCKERS: Set<String> = [
        "на", "не", "ни", "но", "да", "до", "по", "за", "из", "от", "об", "во",
        "со", "ко", "же", "бы", "ли", "то", "ты", "вы", "мы", "он", "их", "им",
        "её", "ее", "его", "ему", "нам", "вам", "нас", "вас", "мне", "мой",
        "моя", "моё", "мои", "наш", "ваш", "так", "там", "тут", "как", "что",
        "кто", "где", "для", "при", "под", "над", "без", "про", "или", "уже",
        "ещё", "еще", "все", "всё", "вся", "это", "эта", "эти", "тот", "той",
        "том", "тем", "она", "оно", "они", "был", "нет", "вот", "ну", "чем",
        "сам", "ним", "ней", "нём", "нем", "них", "раз", "два", "три",
        "нами", "вами", "ними", "меня", "тебя", "себя", "тебе", "себе",
        "мной", "мною", "него", "нему", "неё", "нее", "этой", "этом", "этот",
        "этих", "того", "тому", "чего", "кого", "кому", "свой", "своя", "свои",
        "было", "была", "были", "есть", "если", "тоже", "даже",
        "уж", "аж", "ах", "ох", "ух", "эх",
        "кот", "граф",
    ]

    /// Можно ли считать найденное названием, если внутри него разрыв.
    ///
    /// Модель слышит «Anthropic» верно, а записывает то «антро пик», то «ан
    /// тропик»: границу слова в незнакомом названии она ставит где придётся.
    /// Заводить в словаре по записи на каждый вариант разрыва бессмысленно —
    /// их столько же, сколько букв. Поэтому разрыв разрешён где угодно, а
    /// ложные срабатывания отсекают два правила: кусок не короче двух букв
    /// («у бунту» — не Ubuntu) и ни один кусок не служебное слово.
    ///
    /// Совпадение без разрыва проходит всегда: для него правила те же, что и
    /// раньше.
    static func splitMatchAllowed(_ matched: Substring) -> Bool {
        guard matched.contains(where: { SPLIT_SEPARATORS.contains($0) }) else { return true }
        let pieces = matched.split(whereSeparator: { SPLIT_SEPARATORS.contains($0) })
        return pieces.allSatisfy { piece in
            piece.count >= 2 && !RUSSIAN_SPLIT_BLOCKERS.contains(piece.lowercased())
        }
    }

    /// Русские окончания, которые разрешено проглотить вместе с названием.
    ///
    /// Список закрыт нарочно. Регулярка вида «гитхаб\w*» подобрала бы и
    /// «гитхабный», и «гитхабище», то есть выдумывала бы за человека; здесь же
    /// множество форм конечно и его можно распечатать целиком — на этом
    /// держится самотест `latin-terms`, который проверяет каждую порождённую
    /// форму против списка русских слов.
    static let RUSSIAN_CASE_ENDINGS: [String] = [
        "а", "е", "у", "ом", "ы", "ов", "ам", "ами", "ах", "ой", "ою", "и", "я", "ю", "ем",
    ]

    /// Падеж проглатывается, но не сохраняется: «запушил в гитхабе» → «запушил
    /// в GitHub», а не «в GitHubе». Латинское название с русским хвостом
    /// читается хуже, и живые люди пишут именно так.
    ///
    /// Право на окончание даёт форма самой записи, а не её происхождение:
    /// источник целиком кириллический и не короче пяти букв, замена — без
    /// единой кириллической буквы. Поэтому ручная запись «кубернетис →
    /// Kubernetes» получает падежи наравне со встроенным набором, а написания
    /// латиницей («postgres → PostgreSQL») под правило не попадают вовсе:
    /// английское слово русских окончаний не носит.
    static func russianInflectionAllowed(for correction: TranscriptCorrection) -> Bool {
        func isCyrillic(_ scalar: Unicode.Scalar) -> Bool {
            (0x0400...0x04FF).contains(Int(scalar.value))
        }
        let letters = correction.source.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) }
        guard letters.count >= 5, letters.allSatisfy(isCyrillic) else { return false }
        return !correction.replacement.unicodeScalars.contains(where: isCyrillic)
    }

    /// Хвост слова, к которому можно приписать окончание. Слово на -а/-я само
    /// стоит в именительном падеже («джира», «фигма»), поэтому основа — без
    /// последней буквы, и «в джире» находится наравне с «джира».
    ///
    /// `splitTolerant` разрешает разрыв между любыми двумя буквами основы —
    /// только для записи из одного слова: в записи из нескольких слов пробел
    /// уже несёт смысл. Окончание от основы не отрывается никогда. Слово здесь
    /// целиком кириллическое (иначе правило окончаний к нему не применяется),
    /// поэтому экранирование его не меняет и резать можно по буквам.
    private static func inflectedWordPattern(for escapedWord: String,
                                             splitTolerant: Bool) -> String {
        let endings = RUSSIAN_CASE_ENDINGS.joined(separator: "|")
        func stemPattern(_ stem: String) -> String {
            guard splitTolerant else { return stem }
            return stem.map(String.init).joined(separator: "[ -]?")
        }
        guard let last = escapedWord.last, last == "а" || last == "я" else {
            return stemPattern(escapedWord) + "(?:" + endings + ")?"
        }
        return stemPattern(String(escapedWord.dropLast())) + "(?:" + endings + ")"
    }
}

#if DEBUG
extension DictorSelfTest {
    /// Ремонт `<unk>` из ответа модели: буква «е» внутри слова, удаление
    /// отдельно стоящего токена, поведение для других языков.
    static func testSpeechModelTextRepair() throws {
        let repairedYo = processedDictationText(
            rawTranscript: "  <unk>лка, мо<UNK> и е<unk>. Потом <unk>жик.  ",
            corrections: [],
            removeFillerWords: false
        )
        try expect(
            repairedYo.text,
            equals: "Елка, мое и ее. Потом ежик.",
            "dictation text processing should repair Parakeet unknown tokens inside words to е"
        )

        let repairedYoRussian = processedDictationText(
            rawTranscript: "  <unk>лка.  ",
            corrections: [],
            removeFillerWords: false,
            language: .russian
        )
        try expect(
            repairedYoRussian.text,
            equals: "Елка.",
            "explicit Russian language should repair <unk> inside a word to е"
        )

        let removedUnkEnglish = processedDictationText(
            rawTranscript: "  Hello <unk> world.  ",
            corrections: [],
            removeFillerWords: false,
            language: .english
        )
        try expect(
            removedUnkEnglish.text,
            equals: "Hello world.",
            "non-Russian language should remove <unk> tokens, not replace with Cyrillic ё"
        )

        let removedUnkPunctuation = SpeechModelTextRepair.apply(
            to: "Hello <unk>, world.",
            language: .english
        )
        try expect(
            removedUnkPunctuation,
            equals: "Hello, world.",
            "removing <unk> should not leave a space before punctuation"
        )

        let removedUnkMultiSpace = SpeechModelTextRepair.apply(
            to: "Hello <unk>   world",
            language: .english
        )
        try expect(
            removedUnkMultiSpace,
            equals: "Hello world",
            "removing <unk> should collapse multi-space runs left behind"
        )

        let removedUnkFrench = SpeechModelTextRepair.apply(
            to: "Bonjour <unk> le monde.",
            language: DictationLanguage([.french])
        )
        try expect(
            removedUnkFrench,
            equals: "Bonjour le monde.",
            "SpeechModelTextRepair should strip <unk> for French"
        )

        let autoYo = SpeechModelTextRepair.apply(
            to: "<unk>лка",
            language: .auto
        )
        try expect(
            autoYo,
            equals: "Елка",
            "auto-detect language should repair <unk> inside a word for the default audience"
        )

        // Отдельно стоящий <unk> — знак (кавычки, тире), а не буква: «ё» на
        // его месте давала «ёподелиться» и «словаре ё».
        try expect(
            SpeechModelTextRepair.apply(to: "Нажми <unk> Поделиться <unk> и всё.", language: .russian),
            equals: "Нажми Поделиться и всё.",
            "standalone <unk> in Russian should be removed, not turned into a letter"
        )
        try expect(
            SpeechModelTextRepair.apply(to: "Я ей сказал: <unk>, ладно.", language: .auto),
            equals: "Я ей сказал:, ладно.",
            "removing a standalone <unk> should not leave a space before punctuation"
        )
        try expect(
            SpeechModelTextRepair.apply(to: "Это мо<unk>.", language: .auto),
            equals: "Это мое.",
            "<unk> at the end of a word should become a lowercase е"
        )
        try expect(
            SpeechModelTextRepair.apply(to: "Привет. <unk>жик пришёл.", language: .russian),
            equals: "Привет. Ежик пришёл.",
            "<unk> starting a sentence-initial word should become a capital Е"
        )

        // Кавычки вокруг слова: примеры из настоящих диктовок, где выходило
        // «еСохранитье» и «еЗабыли паролье».
        let quoteCases: [(String, String)] = [
            ("Я нажал <unk>Сохранить<unk> для клауд.", "Я нажал «Сохранить» для клауд."),
            ("Нажимаю <unk>Забыли пароль<unk>, ввожу новый.", "Нажимаю «Забыли пароль», ввожу новый."),
            ("Нажми <unk>Открыть черновик<unk> и всё.", "Нажми «Открыть черновик» и всё."),
            ("когда я нажму на определенное <unk>хочу<unk> это видео",
             "когда я нажму на определенное «хочу» это видео"),
            ("нажимаешь <unk>присоединиться<unk>, он пишет", "нажимаешь «присоединиться», он пишет"),
            ("там написано <unk>квартира<unk>, но это дом", "там написано «квартира», но это дом"),
            ("Кнопка <unk>Забыли пароль?<unk> не работает.", "Кнопка «Забыли пароль?» не работает."),
            ("Он не должен трубить <unk>О, это AI, бла-бла-бла<unk> и так далее.",
             "Он не должен трубить «О, это AI, бла-бла-бла» и так далее."),
            ("Называется он <unk>Anyone who has stood in front of a plot",
             "Называется он Anyone who has stood in front of a plot"),
            ("Вкладка <unk>Тесты<unk>.", "Вкладка «Тесты»."),
        ]
        for (raw, expected) in quoteCases {
            try expect(SpeechModelTextRepair.apply(to: raw, language: .auto), equals: expected,
                       "<unk> pairs around words should become «» quotes: \(raw)")
        }
        // А «ё» в начале и в конце слова остаётся буквой.
        try expect(
            SpeechModelTextRepair.apply(to: "<unk>жик и вс<unk> тут.", language: .auto),
            equals: "Ежик и все тут.",
            "a lowercase ё-word followed by a word ending in ё must not be read as a quote"
        )
        try expect(
            processedDictationText(rawTranscript: "Я нажал <unk>Сохранить<unk>.",
                                   corrections: [], removeFillerWords: false).text,
            equals: "Я нажал «Сохранить».",
            "the dictation pipeline should turn <unk> quote pairs into «»"
        )
    }
}
#endif
