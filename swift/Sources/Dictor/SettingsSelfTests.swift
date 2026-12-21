import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Достижимость настроек — по реестру SETTINGS_CATALOG. Класс дефекта
    /// «настройка есть, работает и недостижима» дважды доходил до релиза;
    /// сверку реестра со списком var в Settings.swift держит check.sh, а
    /// здесь каждая строка `settingsRow` проверяется на живой вкладке:
    /// строка нашлась, hitTest в центре контрола попадает в контрол, строка
    /// не отрезана раскладкой, безопасные тумблеры кликом меняют Settings.
    static func testSettingsReachability() throws {
        try MainActor.assumeIsolated {
            let settings = Settings.shared
            let savedLanguage = settings.interfaceLanguage
            settings.interfaceLanguage = .russian
            defer { settings.interfaceLanguage = savedLanguage }

            // Две строки показываются по условию: «Сочетание завершения»
            // живёт при включённом альтернативном завершении, «Задержка перед
            // Enter» оживает при выбранном Enter. Достижимость проверяется в
            // том состоянии, где строка вправду работает, — иначе тест ловил
            // бы приглушённый контрол и требовал от него отклика.
            let savedAlternate = settings.alternateCompletionEnabled
            let savedCompletion = settings.primaryCompletionBehavior
            settings.alternateCompletionEnabled = true
            settings.primaryCompletionBehavior = .insertAndEnter
            defer {
                settings.alternateCompletionEnabled = savedAlternate
                settings.primaryCompletionBehavior = savedCompletion
            }

            let panel = DictorControlPanelApp()
            // Та же ширина, что даёт вкладкам настоящее окно: раздел
            // «Настройки» = окно минус сайдбар минус линия-разделитель.
            let width = MAIN_WINDOW_SIZE.width - MAIN_WINDOW_SIDEBAR_WIDTH - 1

            @MainActor
            func rows(in view: NSView) -> [NSView & SettingsRowProviding] {
                var found: [NSView & SettingsRowProviding] = []
                if let row = view as? NSView & SettingsRowProviding { found.append(row) }
                for subview in view.subviews { found.append(contentsOf: rows(in: subview)) }
                return found
            }

            var byTab: [String: [(title: String, toggleTest: Bool, property: String)]] = [:]
            var foldOf: [String: String] = [:]
            for entry in SETTINGS_CATALOG {
                if case .settingsRow(let tab, let title, let toggleTest, let fold) = entry.exposure {
                    byTab[tab, default: []].append((title, toggleTest, entry.property))
                    foldOf[title] = fold
                }
            }
            let savedOpenFolds = DictorControlPanelApp.openFolds
            defer { DictorControlPanelApp.openFolds = savedOpenFolds }

            // Разделы свёрнуты: основные строки на виду, редкие спрятаны, а
            // строка каждого раздела есть и принимает клик. Иначе настройка
            // из реестра оказалась бы за дверью без ручки.
            DictorControlPanelApp.openFolds = []
            let savedLanguageEditor = DictorControlPanelApp.languageEditor
            DictorControlPanelApp.languageEditor = nil
            defer { DictorControlPanelApp.languageEditor = savedLanguageEditor }
            // Обещание «Основного»: шесть строк. Седьмая — повод спросить,
            // какая из них лишняя.
            try expect(Set(byTab["dictation", default: []].map(\.title)).count, equals: 6,
                       "the main tab promises six settings")
            for (tab, expectations) in byTab.sorted(by: { $0.key < $1.key }) {
                panel.settingsTab = tab
                let view = panel.makeSettingsContentView()
                view.frame = NSRect(x: 0, y: 0, width: width,
                                    height: DictorControlPanelApp.settingsContentHeight(
                                        for: view, width: width))
                view.layoutSubtreeIfNeeded()
                try expect(view.frame.height <= MAIN_WINDOW_SIZE.height * 2, equals: true,
                           "the folded \(tab) tab exploded to \(view.frame.height) pt")
                let shown = Set(rows(in: view).map(\.rowTitle))
                for expectation in expectations {
                    try expect(shown.contains(expectation.title),
                               equals: foldOf[expectation.title] == nil,
                               "\(expectation.property): row «\(expectation.title)» in the \(tab) "
                               + "tab must be visible exactly when it belongs to no fold")
                }
                @MainActor
                func disclosures(in v: NSView) -> [SDDisclosureRow] {
                    ((v as? SDDisclosureRow).map { [$0] } ?? []) + v.subviews.flatMap { disclosures(in: $0) }
                }
                let foldRows = disclosures(in: view)
                try expect(foldRows.compactMap { $0.button.identifier?.rawValue },
                           equals: tab == "app" ? SETTINGS_FOLDS.map(\.id) : [],
                           "the \(tab) tab shows the wrong folds")
                for button in foldRows.map(\.button) {
                    let centre = button.convert(NSPoint(x: button.bounds.midX,
                                                        y: button.bounds.midY), to: view)
                    let hit = view.hitTest(centre)
                    try expect(hit === button || (hit?.isDescendant(of: button) ?? false),
                               equals: true,
                               "a click on the fold in the \(tab) tab lands on "
                               + (hit.map { "\(type(of: $0))" } ?? "nothing"))
                    let receiver = button.target as? NSObject
                    try expect(button.action.map { receiver?.responds(to: $0) == true } ?? false,
                               equals: true, "a fold in the \(tab) tab has no receiver")
                }
            }

            // Дальше — достижимость каждой строки. Разделы раскрываются по
            // одному: так их и открывает человек.
            let usedFolds = Set(foldOf.values)
            try expect(usedFolds, equals: Set(SETTINGS_FOLDS.map(\.id)),
                       "every fold must hold a setting, and every setting a real fold")

            // Вкладка из реестра обязана существовать. Без этой проверки
            // запись с чужим идентификатором молча получала бы вкладку по
            // умолчанию (`default:` в makeSettingsContentView) — и, если бы
            // заголовок там случайно нашёлся, тест прошёл бы на настройке,
            // до которой человеку не добраться.
            let known = Set(SETTINGS_TABS.map(\.id))
            for tab in byTab.keys.sorted() {
                try expect(known.contains(tab), equals: true,
                           "the catalog points at tab «\(tab)», which is not in SETTINGS_TABS")
            }
            // И наоборот: вкладка без единой строки — пустой экран, который
            // человек откроет и закроет. Вкладка «Модель» такой и была.
            // Исключение объявляется в самом списке вкладок и с причиной:
            // «Служба» показывает состояние, и настройкам там взяться неоткуда.
            for tab in SETTINGS_TABS {
                let hasRows = byTab[tab.id]?.isEmpty == false
                if let why = tab.holdsNoSettings {
                    try expect(hasRows, equals: false,
                               "tab «\(tab.id)» is declared settings-free (\(why)) "
                               + "but the catalog puts rows in it")
                } else {
                    try expect(hasRows, equals: true,
                               "tab «\(tab.id)» has no settings rows in the catalog")
                }
            }
            // Вкладка без настроек обязана объяснить себя человеку, а не
            // только реестру: строка вкладок обещает предпочтения, и без
            // подписи сверху обещание остаётся невыполненным.
            for tab in SETTINGS_TABS where tab.holdsNoSettings != nil {
                panel.settingsTab = tab.id
                let view = panel.makeSettingsContentView()
                view.frame = NSRect(x: 0, y: 0, width: width,
                                    height: DictorControlPanelApp.settingsContentHeight(
                                        for: view, width: width))
                view.layoutSubtreeIfNeeded()
                // @MainActor на вложенной функции обязателен: сама по себе
                // она nonisolated даже внутри assumeIsolated, и обращение к
                // NSTextField роняло сборку на CI при живой локальной.
                @MainActor
                func collect(_ v: NSView, into captions: inout [String]) {
                    if let label = v as? NSTextField, !label.stringValue.isEmpty {
                        captions.append(label.stringValue)
                    }
                    for sub in v.subviews { collect(sub, into: &captions) }
                }
                var captions: [String] = []
                collect(view, into: &captions)
                try expect(captions.contains { $0.contains("нечего настраивать") },
                           equals: true,
                           "tab «\(tab.id)» holds no settings and must say so on screen")
            }

            let screens: [(tab: String, fold: String?)] =
                [("dictation", nil)] + SETTINGS_FOLDS.map { ("app", $0.id) }
            for (tab, fold) in screens {
                let expectations = byTab[tab, default: []].filter { foldOf[$0.title] == fold }
                panel.settingsTab = tab
                DictorControlPanelApp.openFolds = fold.map { [$0] } ?? []
                let view = panel.makeSettingsContentView()
                let height = DictorControlPanelApp.settingsContentHeight(for: view,
                                                                         width: width)
                view.frame = NSRect(x: 0, y: 0, width: width, height: height)
                view.layoutSubtreeIfNeeded()

                // Вкладки живут в скролле, поэтому «не выше панели» здесь —
                // потолок на взрыв раскладки, а не пиксельная граница.
                try expect(height <= MAIN_WINDOW_SIZE.height * 3, equals: true,
                           "the \(tab) tab exploded to \(height) pt — nobody scrolls that")

                let tabRows = rows(in: view)
                // Тест находит строку по заголовку, первой попавшейся. Две
                // строки с одним заголовком (а при слиянии вкладок это
                // легко) — и проверялась бы не та, а вторая молча уходила
                // из-под надзора.
                let titles = tabRows.map(\.rowTitle)
                let duplicates = Set(titles.filter { title in titles.filter { $0 == title }.count > 1 })
                try expect(duplicates.isEmpty, equals: true,
                           "the \(tab) tab has rows with the same title: \(duplicates.sorted())")
                for expectation in expectations {
                    guard let row = tabRows.first(where: { $0.rowTitle == expectation.title })
                    else {
                        throw SelfTestFailure.failed(
                            "\(expectation.property): row «\(expectation.title)» "
                            + "not found in the \(tab) tab")
                    }
                    // Строка не отрезана раскладкой.
                    let frameInView = row.convert(row.bounds, to: view)
                    try expect(view.bounds.contains(frameInView), equals: true,
                               "\(expectation.property): row «\(expectation.title)» "
                               + "sticks out of the \(tab) tab layout")

                    // Клик в центр контрола попадает в контрол, а не в
                    // соседний вью: так умерла кнопка очистки поиска.
                    let control = row.control
                    let centre = control.convert(NSPoint(x: control.bounds.midX,
                                                         y: control.bounds.midY),
                                                 to: view)
                    let hit = view.hitTest(centre)
                    let reachable = hit === control
                        || (hit?.isDescendant(of: control) ?? false)
                    try expect(reachable, equals: true,
                               "\(expectation.property): a click in the middle of "
                               + "«\(expectation.title)» lands on "
                               + (hit.map { "\(type(of: $0))" } ?? "nothing"))

                    // Безопасные тумблеры: клик обязан дойти до Settings.
                    if expectation.toggleTest {
                        guard let toggle = control as? SDToggle else {
                            throw SelfTestFailure.failed(
                                "\(expectation.property): toggleTest expects an SDToggle")
                        }
                        let before = toggle.isOn
                        let click = NSEvent.mouseEvent(
                            with: .leftMouseDown, location: centre, modifierFlags: [],
                            timestamp: 0, windowNumber: 0, context: nil,
                            eventNumber: 0, clickCount: 1, pressure: 1)!
                        toggle.mouseDown(with: click)
                        try expect(toggle.isOn, equals: !before,
                                   "\(expectation.property): the toggle did not flip")
                        toggle.mouseDown(with: click)
                        try expect(toggle.isOn, equals: before,
                                   "\(expectation.property): the toggle did not flip back")
                    }
                }
            }

            // «Поделиться словарём» — действие, а не настройка, и в реестр не
            // входит. Но кнопка, до которой не дотянуться, — тот же дефект,
            // поэтому проверяется здесь же и в обоих состояниях: с пустым
            // словарём она приглушена, с непустым обязана принимать нажатие.
            let savedCorrections = settings.transcriptCorrections
            defer { settings.transcriptCorrections = savedCorrections }
            let shareStates: [(corrections: [TranscriptCorrection], enabled: Bool)] = [
                ([], false),
                ([TranscriptCorrection(source: "проба", replacement: "Probe")], true),
            ]
            for state in shareStates {
                settings.transcriptCorrections = state.corrections
                panel.settingsTab = "app"
                DictorControlPanelApp.openFolds = ["dictionary"]
                let view = panel.makeSettingsContentView()
                view.frame = NSRect(x: 0, y: 0, width: width,
                                    height: DictorControlPanelApp.settingsContentHeight(
                                        for: view, width: width))
                view.layoutSubtreeIfNeeded()
                guard let row = rows(in: view).first(where: {
                    $0.rowTitle == "Поделиться словарём"
                }), let button = row.control as? NSButton else {
                    throw SelfTestFailure.failed(
                        "the «Поделиться словарём» row with its button is missing from the dictionary fold")
                }
                let centre = button.convert(NSPoint(x: button.bounds.midX,
                                                    y: button.bounds.midY),
                                            to: view)
                let hit = view.hitTest(centre)
                try expect(hit === button || (hit?.isDescendant(of: button) ?? false),
                           equals: true,
                           "a click in the middle of «Поделиться словарём» lands on "
                           + (hit.map { "\(type(of: $0))" } ?? "nothing"))
                try expect(button.isEnabled, equals: state.enabled,
                           "the share button should be enabled only for a non-empty dictionary")
                let receiver = button.target as? NSObject
                try expect(button.action.map { receiver?.responds(to: $0) == true } ?? false,
                           equals: true,
                           "the share button has no receiver for its action")
            }

            // Каждый язык модели стоит в редакторе ровно один раз.
            let state = LanguageEditorState(selection: .russianEnglish,
                                            preferred: DictationLanguage([.russian, .german]))
            let offered = state.pinned + state.others(.russian)
            try expect(offered.count == SpeechLanguage.supported.count
                        && Set(offered) == Set(SpeechLanguage.supported),
                       equals: true, "every model language must be reachable exactly once")
            try expect(Set(state.pinned), equals: [.russian, .german, .english],
                       "the languages of this Mac and the chosen ones are visible at once")
            let editor = LanguageEditorView(selection: .russianEnglish, state: state, interfaceLanguage: .russian)
            var reported: DictationLanguage?
            editor.onChange = { reported = $0 }
            editor.toggle(.polish)
            try expect(reported?.rawValue, equals: "ru+en+pl", "a new language must reach the settings")
            editor.select(.russian)
            editor.toggle(.russian)
            try expect(editor.selection, equals: .russian,
                       "unticking the last language must not silently turn on auto")
            @MainActor
            func editorButtons(_ v: NSView) -> [NSButton] {
                ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap { editorButtons($0) }
            }
            // Из «Авто» — туда, где большинство и стоит до первого выбора.
            @MainActor
            func fromAuto() -> LanguageEditorView {
                LanguageEditorView(selection: .auto,
                                   state: LanguageEditorState(selection: .auto, preferred: .russianEnglish),
                                   interfaceLanguage: .russian)
            }
            let manual = fromAuto()
            editorButtons(manual).first { $0.title == "Выбрать языки" }?.performClick(nil)
            try expect(manual.selection, equals: .russianEnglish,
                       "leaving auto must tick the languages of this Mac")
            let single = fromAuto()
            editorButtons(single).first { $0.identifier?.rawValue == "ru" }?.performClick(nil)
            try expect(single.selection, equals: .russian, "one tick from auto means exactly that language")
            editorButtons(single).first { $0.identifier?.rawValue == "en" }?.performClick(nil)
            try expect(single.selection, equals: .russianEnglish, "the second tick adds to the first")
            // Галочки настоящие: клик по языку доходит до выбора, а «Другие
            // языки» открывают остальные.
            editorButtons(editor).first { $0.identifier?.rawValue == "de" }?.performClick(nil)
            try expect(editor.selection.contains(.german), equals: true, "a click on a language must tick it")
            @MainActor
            func secondLanguageX() -> CGFloat {
                editor.frame = NSRect(origin: .zero, size: editor.fittingSize)
                editor.layoutSubtreeIfNeeded()
                let box = editorButtons(editor).filter { $0.identifier != nil }[1]
                return box.convert(NSPoint.zero, to: editor).x
            }
            let before = secondLanguageX()
            editorButtons(editor).first { $0.title == "Другие языки" }?.performClick(nil)
            try expect(abs(secondLanguageX() - before) < 1, equals: true,
                       "opening the list must not move the languages already on screen")
            try expect(editorButtons(editor).compactMap { $0.identifier }.count, equals: SpeechLanguage.supported.count,
                       "the opened list must show every language")

            // Шаг языков не проскакивает, даже когда разрешения уже выданы и
            // модель на месте: автопереходы его не трогают.
            if let flow = OnboardingFlow.makeIfNeeded(force: true) {
                flow.start()
                flow.advance(with: flow.currentSnapshot())
                try expect(flow.step, equals: .languages, "languages come right after the welcome step")
            }

            // Тумблер ездит плавно, но только от руки: клик доводит ручку до
            // места за ~0,18 с, а программная установка (перестройка вкладки)
            // ставит её сразу — иначе каждое открытие окна «шевелило» бы все
            // тумблеры.
            let toggleWindow = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 80, height: 40),
                                        styleMask: [.borderless], backing: .buffered, defer: false)
            let toggle = SDToggle(frame: NSRect(x: 10, y: 10, width: 36, height: 22))
            toggleWindow.contentView?.addSubview(toggle)
            let press = NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 28, y: 21), modifierFlags: [],
                timestamp: 0, windowNumber: toggleWindow.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)!
            toggle.mouseDown(with: press)
            try expect(toggle.isOn, equals: true, "the toggle did not flip on click")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try expect(toggle.knobProgress < 1, equals: true,
                           "the knob jumped instead of sliding after a click")
            }
            RunLoop.main.run(until: Date().addingTimeInterval(SDToggle.knobDuration + 0.25))
            try expect(toggle.knobProgress, equals: 1,
                       "the knob did not settle in the on position")
            try expect(SDToggle.movingKnobs, equals: 0,
                       "a settled knob is still counted as moving")
            toggle.isOn = false
            try expect(toggle.knobProgress, equals: 0,
                       "a programmatic change must move the knob at once")
            // Пересборка окна уносит тумблер посреди хода: счётчик ручек в
            // пути обязан вернуться к нулю, иначе окно больше не обновится.
            toggle.mouseDown(with: press)
            toggle.removeFromSuperview()
            try expect(SDToggle.movingKnobs, equals: 0,
                       "a toggle removed mid-slide left the moving-knob counter raised")
            try expect(toggle.knobProgress, equals: 1,
                       "a toggle removed mid-slide must land in its new position")

            // Пересборка окна (тумблер света, второе сочетание, история)
            // держит прокрутку вкладки: раньше она отбрасывала человека к
            // первой строке. Другая вкладка открывается с начала.
            let scrollWindow = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000),
                                                            size: MAIN_WINDOW_SIZE),
                                        styleMask: [.titled, .fullSizeContentView],
                                        backing: .buffered, defer: false)
            let scrollPanel = DictorControlPanelApp()
            scrollPanel.window = scrollWindow
            scrollPanel.mainSection = .settings
            DictorControlPanelApp.openFolds = ["look"]
            scrollPanel.settingsTab = "app"
            scrollPanel.refresh(force: true)
            scrollWindow.contentView?.layoutSubtreeIfNeeded()
            guard let scroll = scrollPanel.settingsScrollView(in: scrollWindow) else {
                throw SelfTestFailure.failed("the settings scroll view is not tagged")
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 120))
            scrollPanel.refresh(force: true)
            let kept = scrollPanel.settingsScrollView(in: scrollWindow)?
                .contentView.bounds.origin.y ?? -1
            try expect(kept, equals: 120, "a rebuild threw the settings scroll back to the top")
            scrollPanel.settingsTab = "dictation"
            scrollPanel.refresh(force: true)
            scrollWindow.contentView?.layoutSubtreeIfNeeded()
            let reset = scrollPanel.settingsScrollView(in: scrollWindow)?
                .contentView.bounds.origin.y ?? -1
            try expect(reset, equals: 0, "another tab must open from its first row")

            // Раскрытие раздела внизу вкладки доезжает до открытых
            // строк: иначе они ложились под край окна, и менялся один шеврон.
            DictorControlPanelApp.openFolds = []
            scrollPanel.settingsTab = "app"
            // Сообщение о втором сочетании стоит под его группой и после
            // раскрытия видно вместе с ней, а не над раскрывашкой за краем.
            let savedNoticeKind = DictorControlPanelApp.hotkeyNoticeKind
            defer { DictorControlPanelApp.hotkeyNoticeKind = savedNoticeKind }
            scrollPanel.hotkeyNotice = "проба сообщения"
            DictorControlPanelApp.hotkeyNoticeKind = .alternateCompletion
            scrollPanel.refresh(force: true)
            scrollWindow.contentView?.layoutSubtreeIfNeeded()
            @MainActor
            func firstView<T: NSView>(_ type: T.Type, in v: NSView,
                                      where match: (T) -> Bool = { _ in true }) -> T? {
                if let hit = v as? T, match(hit) { return hit }
                for sub in v.subviews {
                    if let found = firstView(type, in: sub, where: match) { return found }
                }
                return nil
            }
            guard let root = scrollWindow.contentView,
                  let opener = firstView(SDDisclosureRow.self, in: root, where: {
                      $0.button.identifier?.rawValue == "keys"
                  }) else {
                throw SelfTestFailure.failed("the second-shortcut fold is missing")
            }
            // Свёрнуто: второго сочетания нет на экране, сообщение — наверху,
            // одно. Раскрыто: под своей группой, и снова одно.
            @MainActor
            func noticeCount(in v: NSView) -> Int {
                ((v as? NSTextField)?.identifier?.rawValue == "dictor.settings.hotkey-notice" ? 1 : 0)
                    + v.subviews.reduce(0) { $0 + noticeCount(in: $1) }
            }
            try expect(noticeCount(in: root), equals: 1,
                       "with the fold collapsed the finish-shortcut notice must show once, at the top")
            scrollPanel.foldClicked(opener.button)
            // Пересборка заменила contentView окна: искать — в новом.
            guard let openedRoot = scrollWindow.contentView,
                  let openedScroll = scrollPanel.settingsScrollView(in: scrollWindow),
                  let openedRow = firstView(SDRowView.self, in: openedRoot, where: {
                      $0.rowTitle == "Отдельное сочетание для завершения"
                  }) else {
                throw SelfTestFailure.failed("opening the fold showed no rows")
            }
            let rowFrame = openedRow.convert(openedRow.bounds, to: openedScroll.contentView)
            try expect(openedScroll.contentView.bounds.contains(rowFrame), equals: true,
                       "opening the fold left its rows below the window edge")
            guard let notice = firstView(NSTextField.self, in: openedRoot, where: {
                $0.identifier?.rawValue == "dictor.settings.hotkey-notice"
            }) else {
                throw SelfTestFailure.failed("the finish-shortcut notice is missing after opening")
            }
            try expect(noticeCount(in: openedRoot), equals: 1,
                       "after opening the fold the finish-shortcut notice must show once")
            let noticeFrame = notice.convert(notice.bounds, to: openedScroll.contentView)
            try expect(openedScroll.contentView.bounds.contains(noticeFrame), equals: true,
                       "the finish-shortcut notice is off screen after opening the fold")

            // «Состояние и диагностика» — страница вне полосы вкладок. Путь
            // туда — кнопка «Основного», обратно — «назад» в шапке; кнопки
            // «Разрешить» на странице обязаны куда-то вести.
            @MainActor
            func allViews<T: NSView>(_ type: T.Type, in v: NSView) -> [T] {
                ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { allViews(type, in: $0) }
            }
            scrollPanel.hotkeyNotice = nil
            scrollPanel.settingsTab = "dictation"
            scrollPanel.refresh(force: true)
            guard let appRoot = scrollWindow.contentView else {
                throw SelfTestFailure.failed("the Main tab did not build")
            }
            let stripIDs = Set(allViews(SDTabButton.self, in: appRoot)
                .compactMap { $0.identifier?.rawValue })
            try expect(stripIDs, equals: Set(SETTINGS_TABS.filter(\.inStrip).map(\.id)),
                       "the tab strip must hold exactly the in-strip tabs")
            guard let statusDoor = allViews(NSButton.self, in: appRoot).first(where: {
                $0.action == #selector(DictorControlPanelApp.openServiceSectionFromPanel(_:))
                    && $0.target != nil
            }) else {
                throw SelfTestFailure.failed("Main has no door to «Состояние и диагностика»")
            }
            statusDoor.performClick(nil)
            try expect(scrollPanel.settingsTab, equals: "service",
                       "the Main row did not open the status page")
            guard let statusRoot = scrollWindow.contentView else {
                throw SelfTestFailure.failed("the status page did not build")
            }
            try expect(allViews(SDTabButton.self, in: statusRoot).isEmpty, equals: true,
                       "the status page must replace the tab strip with a way back")
            for grant in allViews(NSButton.self, in: statusRoot) where grant.title == "Разрешить" {
                try expect(grant.target != nil && grant.action != nil, equals: true,
                           "a «Разрешить» button on the status page leads nowhere")
            }
            guard let back = allViews(NSButton.self, in: statusRoot).first(where: {
                $0.identifier?.rawValue == "dictation" && $0.target != nil
            }) else {
                throw SelfTestFailure.failed("the status page has no way back to Main")
            }
            back.performClick(nil)
            try expect(scrollPanel.settingsTab, equals: "dictation",
                       "«назад» on the status page did not return to Main")
            scrollPanel.window = nil
        }
    }
}
#endif
