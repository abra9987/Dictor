import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Пересборка окна — после тумблера, вкладки, новой диктовки — не должна
    /// отбирать клавиатуру: фокус остаётся на том же контроле, Tab идёт дальше.
    static func testFocusSurvivesRebuild() throws {
        try withKeyboardTestPanel { panel, window in
            let settings = Settings.shared
            @MainActor func rebuild() { panel.refresh(force: true); window.layoutIfNeeded() }
            @MainActor func name(_ responder: NSResponder?) -> String {
                guard let view = responder as? NSView else { return "nothing" }
                return "\(type(of: view)) \(view.accessibilityLabel() ?? "") \(view.accessibilityHelp() ?? "")"
            }
            /// Обойти страницу по Tab; каждый контрол пережил пересборку.
            @MainActor func walk(_ page: String, atLeast count: Int) throws {
                window.makeFirstResponder(nil)
                rebuild()
                try expect(window.firstResponder === window, equals: true,
                           "\(page): a rebuild must not take a focus nobody asked for")
                var visited: [String] = []
                for _ in 0..<400 {
                    window.sendEvent(try key(48, in: window))
                    guard let focused = window.firstResponder as? NSView else {
                        throw SelfTestFailure.failed("\(page): Tab leads nowhere after \(visited.last ?? "a rebuild")")
                    }
                    // Поле поиска держит свой редактор; о нём — прежняя проверка.
                    if focused is NSText { continue }
                    let before = name(focused)
                    if focused is SDSidebarItemView, !visited.isEmpty { break }
                    visited.append(before)
                    let seen = focused.visibleRect.height
                    try expect(seen >= min(focused.bounds.height, 40), equals: true,
                               "\(page): Tab went out of sight to \(before), \(seen) pt of it are visible")
                    let offset = panel.settingsScrollView(in: window)?.contentView.bounds.origin.y ?? 0
                    rebuild()
                    try expect(window.firstResponder === focused, equals: false, "\(page): the window was not rebuilt")
                    try expect(name(window.firstResponder), equals: before,
                               "\(page): a rebuild must return the focus")
                    try expect(panel.settingsScrollView(in: window)?.contentView.bounds.origin.y ?? 0, equals: offset,
                               "\(page): returning the focus to \(before) must not move the page")
                }
                try expect(visited.count >= count, equals: true, "\(page): Tab reached only \(visited)")
            }

            panel.mainSection = .today
            try walk("today", atLeast: 5)
            panel.mainSection = .history
            try walk("history", atLeast: 5)
            panel.mainSection = .stats
            // «Экспорт CSV» — системная кнопка: обходить ли её, решает macOS.
            try walk("stats", atLeast: 2)
            panel.statsPeriod = .year
            try walk("stats year", atLeast: 3)
            panel.statsPeriod = .month
            panel.mainSection = .dictionary
            try walk("dictionary", atLeast: settings.transcriptCorrections.count)
            panel.mainSection = .settings
            panel.settingsTab = "dictation"
            DictorControlPanelApp.languageEditor = LanguageEditorState(selection: .russianEnglish)
            try walk("settings dictation", atLeast: 8)
            DictorControlPanelApp.languageEditor = nil
            panel.settingsTab = "app"
            for fold in SETTINGS_FOLDS.map(\.id) {
                DictorControlPanelApp.openFolds = [fold]
                try walk("settings app \(fold)", atLeast: 8)
            }
            panel.settingsTab = "service"
            try walk("settings service", atLeast: 1)

            // Прокрутил колесом прочь от контрола под фокусом — фоновая
            // пересборка не дёргает страницу обратно к нему.
            panel.settingsTab = "app"
            DictorControlPanelApp.openFolds = ["look"]
            window.makeFirstResponder(nil)
            rebuild()
            for _ in 0..<60 where (panel.settingsScrollView(in: window)?.contentView.bounds.origin.y ?? 0) <= 50 {
                window.sendEvent(try key(48, in: window))
            }
            guard let scroll = panel.settingsScrollView(in: window),
                  scroll.contentView.bounds.origin.y > 50, window.firstResponder is NSControl else {
                throw SelfTestFailure.failed("Tab does not go below the first screen of settings")
            }
            scroll.contentView.scroll(to: .zero)
            rebuild()
            try expect(window.firstResponder is NSControl, equals: true, "the focus out of sight must survive too")
            try expect(panel.settingsScrollView(in: window)?.contentView.bounds.origin.y ?? -1, equals: 0,
                       "returning the focus must not scroll the page back to it")

            // Смена языка переименовывает все строки — и ту, где её выбрали.
            settings.interfaceLanguage = .russian
            DictorControlPanelApp.openFolds = ["app"]
            window.makeFirstResponder(nil)
            rebuild()
            let english = InterfaceLanguage.english.rawValue
            guard let group = keyboardTestViews(SDPills.self, in: window.contentView ?? NSView())
                .first(where: { $0.buttons.contains { $0.identifier?.rawValue == english } }),
                  let pill = group.buttons.first(where: { $0.identifier?.rawValue == english }) else {
                throw SelfTestFailure.failed("the settings have no interface language")
            }
            window.makeFirstResponder(pill)
            settings.interfaceLanguage = .english
            rebuild()
            let returned = window.firstResponder as? SDChoiceButton
            try expect(returned !== pill && returned?.identifier?.rawValue == english, equals: true,
                       "changing the interface language must keep the focus on the chosen language")

            // Разделы стрелками: каждый шаг пересобирает окно.
            panel.mainSection = .today
            window.makeFirstResponder(nil)
            rebuild()
            window.sendEvent(try key(48, in: window))
            window.sendEvent(try key(125, in: window))
            window.sendEvent(try key(125, in: window))
            try expect(panel.mainSection, equals: .stats, "two ↓ must lead two sections down")
            try expect((window.firstResponder as? SDSidebarItemView)?.section, equals: .stats,
                       "the focus must stay in the sidebar")

            // Нажатие VoiceOver: фокуса на контроле не было, а место в окне
            // после пересборки остаётся за ним.
            @MainActor func content<T: NSView>(_ type: T.Type) -> [T] {
                keyboardTestViews(type, in: window.contentView ?? NSView())
            }
            window.makeFirstResponder(nil)
            for section in [MainWindowSection.history, .settings] {
                _ = content(SDSidebarItemView.self).first { $0.section == section }?.accessibilityPerformPress()
                try expect(panel.mainSection, equals: section, "VoiceOver must open the section")
                try expect((window.firstResponder as? SDSidebarItemView)?.section, equals: section,
                           "a section opened by VoiceOver must keep its place")
            }
            for id in ["dictation", "app"] {
                window.makeFirstResponder(nil)
                guard let tab = content(SDTabButton.self).first(where: { $0.identifier?.rawValue == id }),
                      let element = NSAccessibility.unignoredDescendant(of: tab) as? NSAccessibilityProtocol else {
                    throw SelfTestFailure.failed("the settings have no tab \(id)")
                }
                _ = element.accessibilityPerformPress()
                let now = window.firstResponder as? SDTabButton
                try expect(panel.settingsTab, equals: id, "VoiceOver must open the settings tab")
                try expect(now !== tab && now?.identifier?.rawValue == id, equals: true,
                           "a tab opened by VoiceOver must keep its place")
            }

            // Контрола больше нет: фокус ничей, но Tab продолжает работать.
            panel.mainSection = .history
            rebuild()
            for button in keyboardTestViews(SDSecondaryButton.self, in: window.contentView ?? NSView()).prefix(1) {
                window.makeFirstResponder(button)
            }
            try expect(window.firstResponder is SDSecondaryButton, equals: true, "the history has no buttons")
            panel.mainSection = .settings
            rebuild()
            try expect(window.firstResponder === window, equals: true,
                       "the focus must not jump to a control of another page")
            window.sendEvent(try key(48, in: window))
            try expect(window.firstResponder is SDSidebarItemView, equals: true, "Tab must start over")

            // А карточка службы внизу панели есть на каждой странице, и
            // фокус на её кнопке переход между разделами переживает.
            panel.previewStatusOverride = .failed
            panel.mainSection = .history
            rebuild()
            guard let card = content(SDSolidButton.self).first else {
                throw SelfTestFailure.failed("a service that is down must offer a button")
            }
            window.makeFirstResponder(card)
            panel.mainSection = .settings
            rebuild()
            try expect(window.firstResponder !== card && window.firstResponder is SDSolidButton, equals: true,
                       "the service button must keep the focus in another section")
            panel.previewStatusOverride = .ready(latencyMilliseconds: nil)

            // Список языков пересобирается сам, без окна.
            let editor = LanguageEditorView(selection: .russianEnglish,
                                            state: LanguageEditorState(selection: .russianEnglish),
                                            interfaceLanguage: .russian)
            window.contentView = editor
            window.layoutIfNeeded()
            guard let box = keyboardTestViews(NSButton.self, in: editor).first(where: { $0.identifier != nil }) else {
                throw SelfTestFailure.failed("the language editor has no checkboxes")
            }
            window.makeFirstResponder(box)
            box.performClick(nil)
            let now = window.firstResponder as? NSButton
            try expect(now !== box && now?.identifier == box.identifier, equals: box.canBecomeKeyView,
                       "a ticked language must keep the focus")
        }
    }

    /// Список под фокусом изменился: «Удалить» остаётся у своей записи и
    /// никогда не достаётся чужой — спрашивать перед удалением окно не будет.
    static func testFocusFollowsTheEntry() throws {
        try withKeyboardTestPanel { panel, window in
            let settings = Settings.shared
            @MainActor func deleteButton() throws -> SDSecondaryButton {
                guard let button = keyboardTestViews(SDSecondaryButton.self, in: window.contentView ?? NSView())
                    .last else { throw SelfTestFailure.failed("the history has no buttons") }
                return button
            }
            @MainActor func dictate(_ text: String) {
                settings.recentTranscriptEntries.insert(TranscriptHistoryEntry(text: text, createdAt: Date()), at: 0)
                panel.refresh()
            }
            @MainActor func open(_ entry: TranscriptHistoryEntry?) throws {
                panel.historySelectionKey = entry.map(panel.historyEntryKey)
                panel.refresh(force: true)
                window.makeFirstResponder(try deleteButton())
            }
            panel.mainSection = .history

            // Выбранную запись новая диктовка сдвигает, а не подменяет.
            let chosen = settings.recentTranscriptEntries[5]
            try open(chosen)
            let old = window.firstResponder
            dictate("Новая")
            try expect(window.firstResponder !== old && window.firstResponder === (try deleteButton()), equals: true,
                       "a new dictation must not take the focus from Delete")
            window.sendEvent(try key(49, in: window))
            try expect(settings.recentTranscriptEntries.contains(chosen), equals: false,
                       "Space must delete the chosen entry")
            try expect(settings.recentTranscriptEntries.first?.text, equals: "Новая",
                       "Space must not delete the entry that has just come")

            // Удалил сам — фокус на «Удалить» показанной теперь записи.
            try expect(window.firstResponder === (try deleteButton()), equals: true,
                       "after a deletion the focus must stay on Delete")
            window.sendEvent(try key(49, in: window, isRepeat: true))
            try expect(settings.recentTranscriptEntries.first?.text, equals: "Новая",
                       "a held Space must not delete one entry after another")

            // «×» исчезает вместе с запросом — фокус уходит в поле поиска.
            panel.mainHistorySearch = "Новая"
            panel.refresh(force: true)
            guard let clear = keyboardTestViews(NSButton.self, in: window.contentView ?? NSView())
                .first(where: { $0.action == Selector(("clearMainHistorySearch:")) }) else {
                throw SelfTestFailure.failed("a search has no clear button")
            }
            window.makeFirstResponder(clear)
            clear.performClick(nil)
            try expect((window.firstResponder as? NSTextView)?.delegate === panel.mainHistorySearchField,
                       equals: true, "clearing the search must put the focus into the search field")

            // Ничего не выбрано — справа всегда новейшая, и она сменилась.
            try open(nil)
            dictate("Ещё новее")
            try expect(window.firstResponder === window, equals: true,
                       "Delete of an entry nobody chose to delete must not get the focus")

            settings.recentTranscriptEntries = [chosen]
            try open(chosen)
            window.sendEvent(try key(49, in: window))
            try expect(settings.recentTranscriptEntries.isEmpty, equals: true, "the last entry must go too")
            try expect(window.firstResponder === window, equals: true, "an empty history has nothing to focus")
        }
    }

    /// Словарь меняет и файл синхронизации. «✕» под фокусом принадлежит слову:
    /// пробел не должен стереть то, что встало на его место.
    static func testFocusFollowsTheWord() throws {
        try withKeyboardTestPanel { panel, window in
            let settings = Settings.shared
            let words = settings.transcriptCorrections
            @MainActor func cross(_ word: String) throws -> SDRingButton {
                guard let button = keyboardTestViews(SDRingButton.self, in: window.contentView ?? NSView())
                    .first(where: { $0.accessibilityLabel()?.contains("«\(word)»") == true
                        || $0.accessibilityLabel()?.contains("“\(word)”") == true }) else {
                    throw SelfTestFailure.failed("no ✕ for \(word)")
                }
                return button
            }
            panel.mainSection = .dictionary
            panel.refresh(force: true)
            window.makeFirstResponder(try cross("Probe 3"))

            // Слово раньше в списке исчезло, потом появилось.
            for (list, change) in [(words.filter { $0.source != "проба 1" }, "removed"), (words, "added")] {
                let old = window.firstResponder
                settings.transcriptCorrections = list
                panel.refresh()
                try expect(window.firstResponder !== old && window.firstResponder === (try cross("Probe 3")), equals: true,
                           "a word \(change) before it must not move the focus to another word")
            }
            // Исчезло само слово под фокусом — даже если кнопка осталась одна.
            for rest in [[words[4]], words.filter { $0.source != "проба 3" }] {
                settings.transcriptCorrections = words
                panel.refresh()
                window.makeFirstResponder(try cross("Probe 3"))
                settings.transcriptCorrections = rest
                panel.refresh()
                try expect(window.firstResponder === window, equals: true,
                           "✕ of another word must not get the focus of a word that is gone")
            }

            // Удаляет сам человек: фокус — у следующего слова.
            window.makeFirstResponder(try cross("Probe 5"))
            window.sendEvent(try key(49, in: window))
            try expect(settings.transcriptCorrections, equals: words.filter { !["проба 3", "проба 5"].contains($0.source) },
                       "Space must delete the word under the focus and nothing else")
            try expect(window.firstResponder === (try cross("Probe 6")), equals: true,
                       "after a deletion the focus must go to the next word")
            let left = settings.transcriptCorrections
            window.sendEvent(try key(49, in: window, isRepeat: true))
            try expect(settings.transcriptCorrections, equals: left, "a held Space must not delete word after word")

            window.makeFirstResponder(try cross("Probe 29"))
            window.sendEvent(try key(36, in: window))
            try expect(window.firstResponder === (try cross("Probe 28")), equals: true,
                       "after the last word the focus must go to the new last one")
            settings.transcriptCorrections = [words[0]]
            panel.refresh()
            window.makeFirstResponder(try cross("Probe 0"))
            window.sendEvent(try key(36, in: window))
            try expect(settings.transcriptCorrections.isEmpty && window.firstResponder === window, equals: true,
                       "an empty dictionary has nothing to focus")
        }
    }

    /// Окно с настоящим содержимым и выдуманными записями; данные человека
    /// возвращаются на место.
    static func withKeyboardTestPanel(
        _ body: @MainActor (DictorControlPanelApp, NSWindow) throws -> Void
    ) throws {
        try MainActor.assumeIsolated {
            _ = NSApplication.shared
            SDKeyboardAccess.testOverride = true
            let savedFolds = DictorControlPanelApp.openFolds
            let savedEditor = DictorControlPanelApp.languageEditor
            let settings = Settings.shared
            let savedLanguage = settings.interfaceLanguage
            let (savedHistory, savedWords) = (settings.recentTranscriptEntries, settings.transcriptCorrections)
            let savedPins = settings.pinnedTranscripts
            let panel = DictorControlPanelApp()
            let window = keyboardTestWindow(size: MAIN_WINDOW_SIZE)
            panel.window = window
            // Состояние настоящей службы у каждой машины своё: без неё внизу
            // панели появляется карточка с кнопками, общая для всех разделов.
            panel.previewStatusOverride = .ready(latencyMilliseconds: nil)
            let scrolling = SDWindowKeyboard.followFocus(in: window)
            defer {
                scrolling.invalidate()
                SDKeyboardAccess.testOverride = nil
                DictorControlPanelApp.openFolds = savedFolds
                DictorControlPanelApp.languageEditor = savedEditor
                (settings.recentTranscriptEntries, settings.transcriptCorrections) = (savedHistory, savedWords)
                settings.pinnedTranscripts = savedPins
                settings.interfaceLanguage = savedLanguage
                window.orderOut(nil)
                panel.window = nil
            }
            settings.recentTranscriptEntries = (0..<30).map {
                TranscriptHistoryEntry(text: "Диктовка \($0)", createdAt: Date(timeIntervalSinceNow: Double($0) * -60))
            }
            settings.transcriptCorrections = (0..<30).map {
                TranscriptCorrection(source: "проба \($0)", replacement: "Probe \($0)")
            }
            try body(panel, window)
        }
    }
}
#endif
