import AppKit

// MARK: - Реестр настроек
//
// Каждая var из Settings.swift обязана быть описана здесь: показана
// строкой во вкладке настроек, показана в другом месте окна, служебное
// состояние или пользовательские данные — с обязательным «почему».
//
// Зачем реестр существует: в этом проекте класс дефекта «настройка есть,
// работает и недостижима» дважды доходил до релиза (тумблер обновлений,
// девять настроек в англоязычном меню), а alternateCompletionEnabled
// вообще нельзя было выключить иначе как через defaults write. Сверку
// реестра со списком var в Settings.swift в обе стороны держит check.sh:
// новая настройка без записи здесь роняет сборку. Достижимость каждой
// строки `settingsRow` проверяет самотест settings-reachable.

/// Вкладки настроек — один список на таб-бар, реестр и самотесты.
/// Правило деления — как часто трогают. «Основное» — шесть строк, без которых
/// диктовку не настроить. «Тонкая настройка» — всё остальное, по свёрнутым
/// разделам (SETTINGS_FOLDS). Прежние «Диктовка», «Текст» и «Общее» делили по
/// смыслу, и у каждой был свой хвост «Дополнительно»: редкое лежало в трёх
/// местах, а на виду оставалось семнадцать строк.
struct SettingsTab {
    let id: String
    let ru: String
    let en: String
    /// Вкладка без единой настройки. Пустая вкладка — обычно дефект (так
    /// жила «Модель»), поэтому исключение объявляется явно и с причиной:
    /// самотест иначе требует от каждой вкладки хотя бы одну строку реестра.
    let holdsNoSettings: String?
    /// Вкладка, из которой страница открывается строкой; в полосе вкладок
    /// такой страницы нет, а вместо полосы у неё «назад» к этой вкладке.
    /// В SETTINGS_TABS страница остаётся, чтобы экспорт, самотесты и
    /// память прокрутки покрывали её наравне с вкладками.
    let parentTab: String?

    init(id: String, ru: String, en: String, holdsNoSettings: String? = nil,
         parentTab: String? = nil) {
        self.id = id
        self.ru = ru
        self.en = en
        self.holdsNoSettings = holdsNoSettings
        self.parentTab = parentTab
    }

    var inStrip: Bool { parentTab == nil }

    func title(_ language: InterfaceLanguage) -> String {
        localizedText(ru, en, language: language)
    }
}

let SETTINGS_TABS: [SettingsTab] = [
    // Идентификаторы прежние: на них держатся внешние
    // ссылки и память прокрутки.
    .init(id: "dictation", ru: "Основное", en: "Main"),
    .init(id: "app", ru: "Тонкая настройка", en: "Fine-tuning"),
    // Страница, а не вкладка: кнопка «Состояние» в «Основном»
    // ведёт сюда, подвал сайдбара — тоже. Четвёртая вкладка рядом с тремя
    // вкладками настроек обещала настройку, которой там нет.
    .init(id: "service", ru: "Состояние и диагностика", en: "Status and diagnostics",
          holdsNoSettings: "Состояние, а не предпочтения: разрешения, модель, "
                         + "измерения и обслуживание. Переключать нечего, и "
                         + "подпись сверху снимает обещание строки вкладок. "
                         + "Отозванное разрешение зовёт сюда подвалом сайдбара "
                         + "и баннером «текст не вставился», а не точкой на "
                         + "ярлыке: точка приберегается для новости — "
                         + "доступного обновления.",
          parentTab: "dictation"),
]

/// Свёрнутый раздел «Тонкой настройки».
struct SettingsFold {
    let id: String
    let ru: String
    let en: String
    /// Что внутри: по этой подписи человек находит настройку, не раскрывая.
    let summaryRu: String
    let summaryEn: String
    /// Первая группа — про саму диктовку, вторая — про данные и программу.
    let group: Group

    enum Group: CaseIterable { case dictation, data }
}

let SETTINGS_FOLDS: [SettingsFold] = [
    .init(id: "look", ru: "Капсула и свет", en: "Capsule and glow",
          summaryRu: "Размер, место, цвета, живой текст", summaryEn: "Size, place, colors, live text", group: .dictation),
    .init(id: "text", ru: "Текст", en: "Text",
          summaryRu: "Пробел в конце, названия, слова-паразиты",
          summaryEn: "Trailing space, names, filler words", group: .dictation),
    .init(id: "sound", ru: "Звук", en: "Sound",
          summaryRu: "Сигналы и музыка во время записи", summaryEn: "Cues, and music while recording", group: .dictation),
    .init(id: "keys", ru: "Второе сочетание", en: "Second shortcut",
          summaryRu: "Завершить диктовку иначе", summaryEn: "Finish a dictation differently", group: .dictation),
    .init(id: "dictionary", ru: "Файл словаря", en: "Dictionary file",
          summaryRu: "Синхронизация, импорт и экспорт", summaryEn: "Sync, import and export", group: .data),
    .init(id: "history", ru: "История и приватность", en: "History and privacy",
          summaryRu: "Что хранится и что уходит с Mac", summaryEn: "What is kept and what leaves the Mac", group: .data),
    .init(id: "app", ru: "Приложение", en: "App",
          summaryRu: "Язык интерфейса, запуск, обновления", summaryEn: "Interface language, startup, updates", group: .data),
]

enum SettingsExposure {
    /// Строка во вкладке настроек окна. `tab` — идентификатор вкладки
    /// (settingsTab), `title` — точный русский заголовок строки; самотест
    /// строит вкладку и находит строку по нему. `toggleTest: true` — контрол
    /// является тумблером без побочных эффектов, и тест кликает по нему,
    /// сверяя, что значение в Settings действительно перещёлкнулось.
    ///
    /// `fold` — раздел из SETTINGS_FOLDS, под которым строка свёрнута.
    /// Самотест требует, чтобы закрытый раздел её прятал, а открытый —
    /// показывал и давал до неё дотянуться.
    case settingsRow(tab: String, title: String, toggleTest: Bool, fold: String? = nil)
    /// Показана в другом месте окна — вне вкладок настроек. Самотест вкладок
    /// её не строит; место названо, чтобы читатель знал, куда смотреть.
    case elsewhere(place: String)
    /// Служебное состояние приложения: интерфейса не имеет по назначению.
    case internalState
    /// Пользовательские данные, а не настройка: правятся своим разделом
    /// окна, а не строкой во вкладке.
    case userData
}

struct SettingsCatalogEntry {
    /// Имя var в Settings.swift — check.sh сверяет список в обе стороны.
    let property: String
    let exposure: SettingsExposure
    /// Почему настройка живёт именно там. Обязательное поле: запись без
    /// причины — это будущий спор с самим собой.
    let why: String
}

let SETTINGS_CATALOG: [SettingsCatalogEntry] = [
    // MARK: Клавиша, языки, микрофон, звук
    .init(property: "hotkeyKeycode",
          exposure: .settingsRow(tab: "dictation", title: "Начать и остановить диктовку",
                                 toggleTest: false),
          why: "Главный хоткей — первая строка группы «Как начать»."),
    .init(property: "hotkeyModifiers",
          exposure: .settingsRow(tab: "dictation", title: "Начать и остановить диктовку",
                                 toggleTest: false),
          why: "Вторая половина того же сочетания — одна строка на пару ключей."),
    .init(property: "configuredHotkey",
          exposure: .internalState,
          why: "Производное от hotkeyKeycode + hotkeyModifiers, своей строки не имеет."),
    .init(property: "triggerMode",
          exposure: .settingsRow(tab: "dictation", title: "Режим клавиши", toggleTest: false),
          why: "Режим — свойство той же клавиши, что настраивается строкой выше."),
    .init(property: "alternateCompletionEnabled",
          exposure: .settingsRow(tab: "app", title: "Отдельное сочетание для завершения",
                                 toggleTest: false, fold: "keys"),
          why: "Тумблер второго сочетания; идёт через черновик с валидацией "
               + "конфликтов, поэтому кликом в тесте не переключается. Второе "
               + "сочетание нужно немногим, а на виду оно путало с главным."),
    .init(property: "enterHotkeyKeycode",
          exposure: .settingsRow(tab: "app", title: "Сочетание завершения",
                                 toggleTest: false, fold: "keys"),
          why: "Вложенная строка под своим тумблером: выключенное сочетание мертво, "
               + "и показывать его в общем потоке не за чем."),
    .init(property: "enterHotkeyModifiers",
          exposure: .settingsRow(tab: "app", title: "Сочетание завершения",
                                 toggleTest: false, fold: "keys"),
          why: "Вторая половина сочетания завершения — одна строка на пару ключей."),
    .init(property: "configuredEnterHotkey",
          exposure: .internalState,
          why: "Производное от enterHotkeyKeycode + enterHotkeyModifiers."),
    .init(property: "inputDevice",
          exposure: .settingsRow(tab: "dictation", title: "Микрофон", toggleTest: false),
          why: "Чем слушаем: микрофон вспоминают, когда собираются говорить, а не "
               + "когда читают вкладку про приложение. Дубль в панели меню-бара "
               + "оставлен намеренно — там его меняют в момент диктовки."),
    .init(property: "dictationLanguage",
          exposure: .settingsRow(tab: "dictation", title: "Языки диктовки", toggleTest: false),
          why: "Свойство речи, а не приложения; стоит рядом с микрофоном. "
               + "Панель меню-бара показывает выбор и ведёт сюда."),
    .init(property: "muteWhileRecording",
          exposure: .settingsRow(tab: "app", title: "Глушить звук во время записи",
                                 toggleTest: true, fold: "sound"),
          why: "Тишина вокруг записи — часть того, чем слушаем."),
    .init(property: "playFeedbackSounds",
          exposure: .settingsRow(tab: "app", title: "Звуки диктовки", toggleTest: true, fold: "sound"),
          why: "Сигналы начала и конца диктовки — про саму диктовку, не про вид."),

    // MARK: Текст — в каком виде придёт сказанное
    .init(property: "primaryCompletionBehavior",
          exposure: .settingsRow(tab: "dictation", title: "После вставки текста",
                                 toggleTest: false),
          why: "Что происходит с текстом после вставки — вопрос про результат, "
               + "а не про начало диктовки."),
    .init(property: "enterDelayMilliseconds",
          exposure: .settingsRow(tab: "app", title: "Задержка перед Enter",
                                 toggleTest: false, fold: "text"),
          why: "Пара к «После вставки»: приглушена и не принимает нажатий, пока "
               + "Enter не выбран, и подписью объясняет своё условие."),
    .init(property: "pasteSuffix",
          exposure: .settingsRow(tab: "app", title: "После текста добавлять",
                                 toggleTest: false, fold: "text"),
          why: "Хвост вставки — последний штрих того же результата."),
    .init(property: "smartInsertionEnabled",
          exposure: .settingsRow(tab: "app", title: "Умная вставка", toggleTest: true, fold: "text"),
          why: "Подгонка текста под место вставки стоит рядом с хвостом: пробел "
               + "перед текстом — зеркало пробела после него."),
    .init(property: "earlyTranscriptionEnabled",
          exposure: .settingsRow(tab: "app", title: "Распознавать на паузах", toggleTest: true, fold: "text"),
          why: "Ускоряет вставку, включено у всех. Выключатель — тем, кому "
               + "лишняя работа Neural Engine на паузах дороже четверти секунды."),
    .init(property: "removeFillerWords",
          exposure: .settingsRow(tab: "app", title: "Убирать слова-паразиты",
                                 toggleTest: true, fold: "text"),
          why: "Правка речи после распознавания — тоже вид текста."),
    .init(property: "builtInSpellingsEnabled",
          exposure: .settingsRow(tab: "app", title: "Написание названий", toggleTest: true, fold: "text"),
          why: "Встроенный набор правок. Карточка-дубль в разделе «Словарь» снята: "
               + "два места для одной настройки расходятся сначала подписью, "
               + "потом поведением."),
    .init(property: "latinTermRestorationsEnabled",
          exposure: .settingsRow(tab: "app", title: "Названия латиницей", toggleTest: true, fold: "text"),
          why: "Второй встроенный набор — рядом с первым, тоже без дубля."),
    .init(property: "phoneticTermMatchingEnabled",
          exposure: .internalState,
          why: "Правило ещё доводится и людям не показано: тумблер появится "
               + "вместе с ним, а до тех пор оно включается только ключом."),
    .init(property: "transcriptCorrectionsSyncFile",
          exposure: .settingsRow(tab: "app", title: "Синхронизация файлом",
                                 toggleTest: false, fold: "dictionary"),
          why: "Файл синхронизации — свойство своего словаря, стоит рядом с ним."),
    .init(property: "correctionSyncBaseline",
          exposure: .internalState,
          why: "Не настройка: что лежало в файле синхронизации в прошлый раз. "
               + "По ней слияние отличает удалённое слово от добавленного."),

    // MARK: Как видна запись: выбор — в «Основном», подробности — в разделе «Капсула и свет»
    .init(property: "showRecordingWaveform",
          exposure: .settingsRow(tab: "app", title: "Показывать капсулу", toggleTest: true, fold: "look"),
          why: "Первая строка группы «Капсула записи»: остальные настраивают то, "
               + "что она показывает."),
    .init(property: "recordingHUDSize",
          exposure: .settingsRow(tab: "app", title: "Размер", toggleTest: false, fold: "look"),
          why: "Размер капсулы стоит под её же превью — главный шов старой "
               + "раскладки (тумблер во «Внешнем виде», размер в «Продвинутых») закрыт."),
    .init(property: "recordingHUDPlacement",
          exposure: .settingsRow(tab: "app", title: "Положение", toggleTest: false, fold: "look"),
          why: "Положение капсулы — соседняя строка к размеру, в той же группе."),
    .init(property: "recordingHUDBackgroundStyle",
          exposure: .settingsRow(tab: "app", title: "Фон", toggleTest: false, fold: "look"),
          why: "Вид капсулы записи, в одной группе с её размером и положением."),
    .init(property: "recordingHUDRecordingColor",
          exposure: .settingsRow(tab: "app", title: "Цвет волны", toggleTest: false, fold: "look"),
          why: "Один цвет для записи и бренда — рядом с фоном."),
    .init(property: "liveTextEnabled",
          exposure: .settingsRow(tab: "app", title: "Живой текст", toggleTest: true, fold: "look"),
          why: "Живой текст показывает капсула записи — строка в её группе. Владелец "
               + "просил выбор и из меню: там же пункт с галочкой по правому клику."),
    .init(property: "edgeGlowEnabled",
          exposure: .settingsRow(tab: "app", title: "Свет по краям экрана", toggleTest: true, fold: "look"),
          why: "Второй индикатор записи, независимый от капсулы: своя группа сразу "
               + "под капсулой, чтобы были видны все сочетания — капсула, свет, оба."),
    .init(property: "edgeGlowPalette",
          exposure: .settingsRow(tab: "app", title: "Цвет света", toggleTest: false, fold: "look"),
          why: "Цвет света — соседняя строка к его тумблеру, в той же группе."),
    .init(property: "recordingIndicatorMode",
          exposure: .settingsRow(tab: "dictation", title: "Как показывать запись", toggleTest: false),
          why: "Готовые сочетания капсулы, света и текста у курсора в один клик — первая "
               + "строка вкладки: тумблеры ниже остаются для тонкой настройки."),
    .init(property: "ghostTextEnabled",
          exposure: .settingsRow(tab: "app", title: "Текст у курсора", toggleTest: true, fold: "look"),
          why: "Черновик у курсора — пара к свету вместо капсулы: строка в группе света."),
    .init(property: "cornerCounterStyle",
          exposure: .settingsRow(tab: "app", title: "Счётчик в углу", toggleTest: false, fold: "look"),
          why: "Счётчик живёт только вместе со светом — строка в группе света."),
    .init(property: "floatingCapsuleEnabled",
          exposure: .settingsRow(tab: "app", title: "Постоянная капсула", toggleTest: true, fold: "look"),
          why: "Своя группа, а не соседняя строка: из настроек капсулы записи на "
               + "постоянную действует только размер, и соседство в карточке обещало "
               + "бы все."),
    .init(property: "showInDock",
          exposure: .settingsRow(tab: "app", title: "Значок в Dock", toggleTest: true, fold: "app"),
          why: "Значок принадлежит самому приложению, а не записи: место рядом "
               + "с запуском при входе."),
    .init(property: "recordingHUDTranscribingColor",
          exposure: .internalState,
          why: "Цвет фазы распознавания; контрола нет — фаза длится доли "
               + "секунды, и отдельный свотч для неё дороже пользы. Ключ "
               + "читается капсулой записи, строка «Цвет волны» об этом говорит."),

    // MARK: История и приватность
    .init(property: "recentTranscriptLimit",
          exposure: .settingsRow(tab: "app", title: "Хранить историю диктовок",
                                 toggleTest: true, fold: "history"),
          why: "Хранение текстов — решение о приватности; вторая строка "
               + "(«Недавнее в панели меню-бара») управляет той же настройкой."),
    .init(property: "preferredRecentTranscriptLimit",
          exposure: .internalState,
          why: "Память последнего ненулевого лимита: выключение и включение "
               + "истории возвращает прежнюю длину списка."),

    // MARK: Приложение
    .init(property: "interfaceLanguage",
          exposure: .settingsRow(tab: "app", title: "Язык интерфейса", toggleTest: false, fold: "app"),
          why: "Свойство продукта, а не диктовки: ищут рядом с версией и обновлениями."),
    .init(property: "agentEnabled",
          exposure: .settingsRow(tab: "app", title: "Запускать диктовку в фоне",
                                 toggleTest: false, fold: "app"),
          why: "Только автозапуск. Раньше тот же ключ значил ещё и «включена "
               + "сейчас» — состояние уехало в панель меню-бара (пауза) и в "
               + "подвал сайдбара. Кликом в тесте не дёргаем: тумблер "
               + "устанавливает и снимает службу."),
    .init(property: "checkForUpdates",
          exposure: .settingsRow(tab: "app", title: "Проверять обновления",
                                 toggleTest: true, fold: "app"),
          why: "Единственный сетевой запрос, который можно выключить: модель речи "
               + "качается независимо от него. Факт «Сетевые запросы» в «Истории "
               + "и приватности» ссылается сюда."),

    // MARK: Пользовательские данные
    .init(property: "transcriptCorrections",
          exposure: .userData,
          why: "Сам словарь: правится в разделе «Словарь», а не строкой настроек."),
    .init(property: "dictationTranscriptCorrections",
          exposure: .internalState,
          why: "Производное: словарь человека плюс включённые встроенные наборы."),
    .init(property: "dictationTermLexicon",
          exposure: .internalState,
          why: "Производное: системный словарь русского языка, если включены "
               + "«Созвучные варианты», иначе ничего."),
    .init(property: "historyCache",
          exposure: .internalState,
          why: "Не настройка: разобранный архив истории, чтобы не разбирать "
               + "тысячу записей при каждом обращении."),
    .init(property: "recentTranscriptEntries",
          exposure: .userData,
          why: "Архив истории: живёт в разделе «История», стирается кнопкой "
               + "в «Истории и приватности»."),
    .init(property: "recentTranscriptHistory",
          exposure: .userData,
          why: "Строковый архив старых версий: читается, если нового нет, "
               + "и убирается при первой записи."),
    .init(property: "recentTranscriptEntriesStoredData",
          exposure: .internalState,
          why: "Сырые байты архива для дешёвого сравнения «изменилось ли снаружи»."),
    .init(property: "pinnedTranscripts",
          exposure: .userData,
          why: "Закрепления правятся в самой «Истории», где их видно."),
    .init(property: "dailyDictationUsage",
          exposure: .userData,
          why: "Счётчики статистики: смотрятся в разделе «Статистика»."),
    .init(property: "dismissedHints",
          exposure: .userData,
          why: "Закрытые подсказки «Сегодня». Кнопка «Вернуть» в «Продвинутых» "
               + "сбрасывает список — раньше «навсегда» было буквальным."),
    .init(property: "floatingCapsulePositions",
          exposure: .userData,
          why: "Память места капсулы по мониторам — ставится перетаскиванием."),

    // MARK: Служебное состояние
    .init(property: "onboardingCompleted",
          exposure: .internalState,
          why: "Флаг «онбординг показан» — человеку переключать нечего."),
    .init(property: "didImportDictationUsageLog",
          exposure: .internalState,
          why: "Одноразовый флаг миграции старого журнала статистики."),
    .init(property: "speechModelProfile",
          exposure: .internalState,
          why: "Производственный профиль один; выбора не существует, карточка "
               + "второго профиля убрана как обещание без поведения."),
    .init(property: "lastUpdateCheckAt",
          exposure: .internalState,
          why: "Отметка времени автопроверки; показывается текстом, не настройка."),
    .init(property: "lastUpdateCheckSource",
          exposure: .internalState,
          why: "Кто запускал последнюю проверку — для честной строки «Версия»."),
    .init(property: "lastUpdateCheckResult",
          exposure: .internalState,
          why: "Исход последней проверки — для той же строки."),
    .init(property: "lastUpdateCheckVersion",
          exposure: .internalState,
          why: "Номер версии из последней проверки."),
    .init(property: "updateReminderPausedVersion",
          exposure: .internalState,
          why: "Половина «Напомнить через 24 часа» — ставится пунктом меню обновления."),
    .init(property: "updateReminderPausedUntil",
          exposure: .internalState,
          why: "Вторая половина того же напоминания."),
    .init(property: "lastSeenVersion",
          exposure: .internalState,
          why: "Какую версию человек уже видел — для «Что нового»."),
    .init(property: "skippedVersions",
          exposure: .internalState,
          why: "Пропущенные версии — ставится пунктом «Пропустить» в меню обновления."),
    .init(property: "hasActiveRunMarker",
          exposure: .internalState,
          why: "Маркер живого запуска для восстановления после сбоя."),
]
