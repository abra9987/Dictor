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
/// Правило деления: вкладка отвечает на один вопрос человека, а не на один
/// кусок кода. «Диктовка» — что происходит до текста и как видна запись,
/// «Текст» — что после,
/// «Общее» — про сам продукт и то, что он хранит, «Служба» — работает ли
/// всё это сейчас.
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
    .init(id: "dictation", ru: "Диктовка", en: "Dictation"),
    .init(id: "text", ru: "Текст", en: "Text"),
    // id остался «app»: на нём держатся точка обновления и ссылки в коде.
    // Вкладка вобрала «Приватность» и стала про всё приложение целиком.
    .init(id: "app", ru: "Общее", en: "General"),
    // Страница, а не вкладка: строка «Состояние и диагностика» в «Общем»
    // ведёт сюда, подвал сайдбара — тоже. Четвёртая вкладка рядом с тремя
    // вкладками настроек обещала настройку, которой там нет.
    .init(id: "service", ru: "Состояние и диагностика", en: "Status and diagnostics",
          holdsNoSettings: "Состояние, а не предпочтения: разрешения, модель, "
                         + "измерения и обслуживание. Переключать нечего, и "
                         + "подпись сверху снимает обещание строки вкладок. "
                         + "Отозванное разрешение зовёт сюда подвалом сайдбара "
                         + "и баннером «текст не вставился», а не точкой на "
                         + "ярлыке: точка приберегается для новости — "
                         + "доступного обновления во вкладке «Общее».",
          parentTab: "app"),
]

enum SettingsExposure {
    /// Строка во вкладке настроек окна. `tab` — идентификатор вкладки
    /// (settingsTab), `title` — точный русский заголовок строки; самотест
    /// строит вкладку и находит строку по нему. `toggleTest: true` — контрол
    /// является тумблером без побочных эффектов, и тест кликает по нему,
    /// сверяя, что значение в Settings действительно перещёлкнулось.
    ///
    /// `advanced: true` — строка живёт под «Дополнительно» в конце вкладки:
    /// нужна редко, но удалять её значит делать приложение «деревянным».
    /// Самотест требует, чтобы свёрнутая вкладка её прятала, а раскрытая —
    /// показывала.
    case settingsRow(tab: String, title: String, toggleTest: Bool, advanced: Bool = false)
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
    // MARK: Вкладка «Диктовка» — всё, что происходит до текста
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
          exposure: .settingsRow(tab: "dictation", title: "Отдельное сочетание для завершения",
                                 toggleTest: false, advanced: true),
          why: "Тумблер второго сочетания; идёт через черновик с валидацией "
               + "конфликтов, поэтому кликом в тесте не переключается. Под "
               + "«Дополнительно»: второе сочетание нужно немногим, а на виду "
               + "оно путало с главным."),
    .init(property: "enterHotkeyKeycode",
          exposure: .settingsRow(tab: "dictation", title: "Сочетание завершения",
                                 toggleTest: false, advanced: true),
          why: "Вложенная строка под своим тумблером: выключенное сочетание мертво, "
               + "и показывать его в общем потоке не за чем."),
    .init(property: "enterHotkeyModifiers",
          exposure: .settingsRow(tab: "dictation", title: "Сочетание завершения",
                                 toggleTest: false, advanced: true),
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
          exposure: .settingsRow(tab: "dictation", title: "Алфавит вывода", toggleTest: false, advanced: true),
          why: "Свойство речи, а не приложения; стоит рядом с микрофоном. "
               + "Дублируется пилюлями в панели меню-бара."),
    .init(property: "muteWhileRecording",
          exposure: .settingsRow(tab: "dictation", title: "Глушить звук во время записи",
                                 toggleTest: true),
          why: "Тишина вокруг записи — часть того, чем слушаем."),
    .init(property: "playFeedbackSounds",
          exposure: .settingsRow(tab: "dictation", title: "Звуки диктовки", toggleTest: true),
          why: "Сигналы начала и конца диктовки — про саму диктовку, не про вид."),

    // MARK: Вкладка «Текст» — в каком виде придёт сказанное
    .init(property: "primaryCompletionBehavior",
          exposure: .settingsRow(tab: "text", title: "После вставки текста",
                                 toggleTest: false),
          why: "Что происходит с текстом после вставки — вопрос про результат, "
               + "а не про начало диктовки."),
    .init(property: "enterDelayMilliseconds",
          exposure: .settingsRow(tab: "text", title: "Задержка перед Enter",
                                 toggleTest: false, advanced: true),
          why: "Пара к «После вставки»: приглушена и не принимает нажатий, пока "
               + "Enter не выбран, и подписью объясняет своё условие."),
    .init(property: "pasteSuffix",
          exposure: .settingsRow(tab: "text", title: "После текста добавлять",
                                 toggleTest: false, advanced: true),
          why: "Хвост вставки — последний штрих того же результата."),
    .init(property: "smartInsertionEnabled",
          exposure: .settingsRow(tab: "text", title: "Умная вставка", toggleTest: true, advanced: true),
          why: "Подгонка текста под место вставки стоит рядом с хвостом: пробел "
               + "перед текстом — зеркало пробела после него."),
    .init(property: "removeFillerWords",
          exposure: .settingsRow(tab: "text", title: "Убирать слова-паразиты",
                                 toggleTest: true),
          why: "Правка речи после распознавания — тоже вид текста."),
    .init(property: "builtInSpellingsEnabled",
          exposure: .settingsRow(tab: "text", title: "Написание названий", toggleTest: true),
          why: "Встроенный набор правок. Карточка-дубль в разделе «Словарь» снята: "
               + "два места для одной настройки расходятся сначала подписью, "
               + "потом поведением."),
    .init(property: "latinTermRestorationsEnabled",
          exposure: .settingsRow(tab: "text", title: "Названия латиницей", toggleTest: true, advanced: true),
          why: "Второй встроенный набор — рядом с первым, тоже без дубля."),
    .init(property: "phoneticTermMatchingEnabled",
          exposure: .internalState,
          why: "Правило ещё доводится и людям не показано: тумблер появится "
               + "вместе с ним, а до тех пор оно включается только ключом."),
    .init(property: "transcriptCorrectionsSyncFile",
          exposure: .settingsRow(tab: "text", title: "Синхронизация файлом",
                                 toggleTest: false, advanced: true),
          why: "Файл синхронизации — свойство своего словаря, стоит рядом с ним."),

    // MARK: Бывшая вкладка «Вид» — теперь «Диктовка»: выбор индикатора и цвет на виду,
    // подробности капсулы и света — под «Дополнительно»
    .init(property: "showRecordingWaveform",
          exposure: .settingsRow(tab: "dictation", title: "Показывать капсулу", toggleTest: true, advanced: true),
          why: "Первая строка группы «Капсула записи»: остальные настраивают то, "
               + "что она показывает."),
    .init(property: "recordingHUDSize",
          exposure: .settingsRow(tab: "dictation", title: "Размер", toggleTest: false, advanced: true),
          why: "Размер капсулы стоит под её же превью — главный шов старой "
               + "раскладки (тумблер во «Внешнем виде», размер в «Продвинутых») закрыт."),
    .init(property: "recordingHUDPlacement",
          exposure: .settingsRow(tab: "dictation", title: "Положение", toggleTest: false, advanced: true),
          why: "Положение капсулы — соседняя строка к размеру, в той же группе."),
    .init(property: "recordingHUDBackgroundStyle",
          exposure: .settingsRow(tab: "dictation", title: "Фон", toggleTest: false, advanced: true),
          why: "Вид капсулы записи, в одной группе с её размером и положением."),
    .init(property: "recordingHUDRecordingColor",
          exposure: .settingsRow(tab: "dictation", title: "Цвет волны", toggleTest: false, advanced: true),
          why: "Один цвет для записи и бренда — рядом с фоном."),
    .init(property: "liveTextEnabled",
          exposure: .settingsRow(tab: "dictation", title: "Живой текст", toggleTest: true, advanced: true),
          why: "Живой текст показывает капсула записи — строка в её группе. Владелец "
               + "просил выбор и из меню: там же пункт с галочкой по правому клику."),
    .init(property: "edgeGlowEnabled",
          exposure: .settingsRow(tab: "dictation", title: "Свет по краям экрана", toggleTest: true, advanced: true),
          why: "Второй индикатор записи, независимый от капсулы: своя группа сразу "
               + "под капсулой, чтобы были видны все сочетания — капсула, свет, оба."),
    .init(property: "edgeGlowPalette",
          exposure: .settingsRow(tab: "dictation", title: "Цвет света", toggleTest: false),
          why: "Цвет света — соседняя строка к его тумблеру, в той же группе."),
    .init(property: "recordingIndicatorMode",
          exposure: .settingsRow(tab: "dictation", title: "Как показывать запись", toggleTest: false),
          why: "Готовые сочетания капсулы, света и текста у курсора в один клик — первая "
               + "строка вкладки: тумблеры ниже остаются для тонкой настройки."),
    .init(property: "ghostTextEnabled",
          exposure: .settingsRow(tab: "dictation", title: "Текст у курсора", toggleTest: true, advanced: true),
          why: "Черновик у курсора — пара к свету вместо капсулы: строка в группе света."),
    .init(property: "cornerCounterStyle",
          exposure: .settingsRow(tab: "dictation", title: "Счётчик в углу", toggleTest: false, advanced: true),
          why: "Счётчик живёт только вместе со светом — строка в группе света."),
    .init(property: "floatingCapsuleEnabled",
          exposure: .settingsRow(tab: "dictation", title: "Постоянная капсула", toggleTest: true, advanced: true),
          why: "Своя группа, а не соседняя строка: из настроек капсулы записи на "
               + "постоянную действует только размер, и соседство в карточке обещало "
               + "бы все."),
    .init(property: "showInDock",
          exposure: .settingsRow(tab: "app", title: "Значок в Dock", toggleTest: true, advanced: true),
          why: "Значок принадлежит самому приложению, а не записи: место во «Общем», "
               + "рядом с запуском при входе."),
    .init(property: "recordingHUDTranscribingColor",
          exposure: .internalState,
          why: "Цвет фазы распознавания; контрола нет — фаза длится доли "
               + "секунды, и отдельный свотч для неё дороже пользы. Ключ "
               + "читается капсулой записи, строка «Цвет волны» об этом говорит."),

    // MARK: Бывшая вкладка «Приватность» — теперь «Общее» (подробности под «Дополнительно»)
    .init(property: "recentTranscriptLimit",
          exposure: .settingsRow(tab: "app", title: "Хранить историю диктовок",
                                 toggleTest: true),
          why: "Хранение текстов — решение о приватности; вторая строка "
               + "(«Недавнее в панели меню-бара») управляет той же настройкой."),
    .init(property: "preferredRecentTranscriptLimit",
          exposure: .internalState,
          why: "Память последнего ненулевого лимита: выключение и включение "
               + "истории возвращает прежнюю длину списка."),

    // MARK: Вкладка «Общее» (id "app") — про сам продукт
    .init(property: "interfaceLanguage",
          exposure: .settingsRow(tab: "app", title: "Язык интерфейса", toggleTest: false),
          why: "Свойство продукта, а не диктовки: ищут рядом с версией и обновлениями."),
    .init(property: "agentEnabled",
          exposure: .settingsRow(tab: "app", title: "Запускать диктовку в фоне",
                                 toggleTest: false),
          why: "Только автозапуск. Раньше тот же ключ значил ещё и «включена "
               + "сейчас» — состояние уехало в панель меню-бара (пауза) и в "
               + "подвал сайдбара. Кликом в тесте не дёргаем: тумблер "
               + "устанавливает и снимает службу."),
    .init(property: "checkForUpdates",
          exposure: .settingsRow(tab: "app", title: "Проверять обновления",
                                 toggleTest: true),
          why: "Единственный сетевой запрос живёт одной строкой; факт «Сетевые "
               + "запросы» под «Дополнительно» той же вкладки ссылается сюда."),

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
               + "под «Дополнительно» во «Общем»."),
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
    .init(property: "earlyTranscriptionEnabled",
          exposure: .internalState,
          why: "Проба распознавания на паузе: включается через defaults, пока "
               + "журнал не покажет, что тексты не хуже обычных. Строка в "
               + "настройках появится вместе с решением её оставить."),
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
