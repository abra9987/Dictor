import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Страница настроек вокруг строк: новость об обновлении в шапке, языки,
    /// которые раскрываются на месте, и клавиша, которую нажимают саму.
    static func testSettingsPage() throws {
        try MainActor.assumeIsolated {
            let savedFolds = DictorControlPanelApp.openFolds
            let savedEditor = DictorControlPanelApp.languageEditor
            defer {
                DictorControlPanelApp.openFolds = savedFolds
                DictorControlPanelApp.languageEditor = savedEditor
            }
            DictorControlPanelApp.openFolds = []
            DictorControlPanelApp.languageEditor = nil

            @MainActor func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
                ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
            }
            let panel = DictorControlPanelApp()
            let width = MAIN_WINDOW_SIZE.width - MAIN_WINDOW_SIDEBAR_WIDTH - 1
            @MainActor func page(_ tab: String) -> NSView {
                panel.settingsTab = tab
                let view = panel.makeSettingsContentView()
                let height = DictorControlPanelApp.settingsContentHeight(for: view, width: width)
                view.frame = NSRect(x: 0, y: 0, width: width, height: height)
                view.layoutSubtreeIfNeeded()
                return view
            }
            @MainActor func expectClickable(_ button: NSButton, in view: NSView, _ what: String) throws {
                let centre = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
                let hit = view.hitTest(centre)
                try expect(hit === button || (hit?.isDescendant(of: button) ?? false), equals: true,
                           "a click in the middle of \(what) does not reach it")
                try expect(button.isEnabled && button.target != nil && button.action != nil, equals: true,
                           "\(what) has no receiver")
            }

            // Обновление видно на обеих вкладках и на странице состояния.
            let release = DictorRelease(tagName: "v9.9.9", version: "9.9.9", body: "", htmlURL: "")
            let reason = String(repeating: "Скачивание обрывалось, попробуйте другую сеть. ", count: 5)
            for tab in ["dictation", "app", "service"] {
                panel.updateState = .notChecked
                try expect(panel.updateNotice() == nil, equals: true, "no news, no notice in the header")

                panel.updateState = .available(release)
                var view = page(tab)
                @MainActor func headerButton() -> NSButton? {
                    all(NSButton.self, in: view).first {
                        $0.action.map(NSStringFromSelector) == "updateRowButtonClicked:"
                            && $0.convert($0.bounds, to: view).maxY >= view.bounds.maxY - MAIN_WINDOW_HEADER_HEIGHT
                    }
                }
                guard let update = headerButton() else {
                    throw SelfTestFailure.failed("an available update is missing from the header of «\(tab)»")
                }
                try expectClickable(update, in: view, "the update button of «\(tab)»")

                panel.updateState = .failed(reason)
                view = page(tab)
                guard headerButton() != nil else {
                    throw SelfTestFailure.failed("a failed update cannot be retried from «\(tab)»")
                }
                guard let label = all(NSTextField.self, in: view).first(where: {
                    $0.identifier?.rawValue == "dictor.settings.update-failure"
                }) else {
                    throw SelfTestFailure.failed("«\(tab)» hides why the update failed")
                }
                // Длинная причина переносится, а не обрезается.
                let needed = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width,
                                                                    height: 10_000)).height ?? 0
                try expect(label.bounds.height + 0.5 >= needed, equals: true,
                           "the reason of a failed update is cut off on «\(tab)»")
            }

            // Без сети сорвалась только проверка: окно начинает её само, и
            // «Обновление не удалось» говорило бы о том, чего не было.
            let offline = panel.stateAfterFailedCheck(.network)
            guard case .checkFailed(let offlineReason) = offline else {
                throw SelfTestFailure.failed("a failed check is reported as a failed update")
            }
            panel.updateState = offline
            try expect(panel.updateNotice() == nil, equals: true,
                       "a failed check must not be announced as a failed update")
            let versionRow = panel.versionRow()
            try expect(all(NSTextField.self, in: versionRow).contains { $0.stringValue == offlineReason },
                       equals: true, "the version row must say why the check failed")
            try expect(all(NSButton.self, in: versionRow).contains { $0.isEnabled && $0.target != nil },
                       equals: true, "a failed check can be retried from the version row")
            panel.updateState = .notChecked

            // Клавиша меняется нажатием на неё саму.
            let main = page("dictation")
            guard let key = all(SDKeycapButton.self, in: main).first else {
                throw SelfTestFailure.failed("the dictation key is missing from Main")
            }
            try expectClickable(key.button, in: main, "the dictation key")
            try expect(key.button.tag, equals: ControlPanelShortcutKind.dictation.rawValue,
                       "the key on Main must record the dictation shortcut")

            // Языки: одна строка, список раскрывается под ней и закрывается.
            try expect(all(LanguageEditorView.self, in: main).isEmpty, equals: true,
                       "the language list must start closed")
            @MainActor func summary(_ view: NSView) throws -> NSButton {
                guard let button = all(SDValueButton.self, in: view).first(where: {
                    $0.action.map(NSStringFromSelector) == "languageSummaryClicked:"
                }) else { throw SelfTestFailure.failed("the languages row has no summary button") }
                return button
            }
            try expectClickable(try summary(main), in: main, "the languages summary")
            try summary(main).performClick(nil)
            let opened = page("dictation")
            try expect(all(LanguageEditorView.self, in: opened).count, equals: 1,
                       "a click on the languages must open the list in place")
            try summary(opened).performClick(nil)
            try expect(all(LanguageEditorView.self, in: page("dictation")).isEmpty, equals: true,
                       "a second click must close the list")

            // Написать автору можно со страницы состояния.
            let service = page("service")
            guard let write = all(NSButton.self, in: service).first(where: {
                $0.action.map(NSStringFromSelector) == "reportProblemFromPanel:"
            }) else { throw SelfTestFailure.failed("the status page has no way to write to the author") }
            try expectClickable(write, in: service, "«Написать…»")
        }
    }

    /// Ни один раздел не меняет размер окна. Отдельно от окна экраны выглядели
    /// верно, а в приложении «Словарь» на 235 слов растягивал его до 4092 pt,
    /// «История» и недельная «Статистика» — на 30 pt в ширину.
    static func testWindowKeepsItsSize() throws {
        try MainActor.assumeIsolated {
            let settings = Settings.shared
            let savedCorrections = settings.transcriptCorrections
            let savedEntries = settings.recentTranscriptEntries
            let savedUsage = settings.dailyDictationUsage
            let savedLanguage = settings.interfaceLanguage
            let savedFolds = DictorControlPanelApp.openFolds
            let savedEditor = DictorControlPanelApp.languageEditor
            defer {
                settings.transcriptCorrections = savedCorrections
                settings.dailyDictationUsage = savedUsage
                settings.recentTranscriptEntries = savedEntries
                settings.interfaceLanguage = savedLanguage
                DictorControlPanelApp.openFolds = savedFolds
                DictorControlPanelApp.languageEditor = savedEditor
            }
            settings.transcriptCorrections = (0..<235).map {
                TranscriptCorrection(source: "проба \($0)", replacement: "Probe \($0)")
            }
            // Адрес или подпись вместо слова: одна такая запись раздвигала
            // окно до 2500 pt, и сузить его обратно нечем.
            let longWord = String(repeating: "Длинная замена ", count: 20).trimmingCharacters(in: .whitespaces)
            let longSource = String(repeating: "как слышится ", count: 9).trimmingCharacters(in: .whitespaces)
            settings.transcriptCorrections = [
                TranscriptCorrection(source: "мой адрес", replacement: longWord),
                TranscriptCorrection(source: longSource, replacement: "Коротко"),
            ] + settings.transcriptCorrections
            settings.recentTranscriptEntries = [TranscriptHistoryEntry(
                text: String(repeating: "Длинная диктовка для проверки окна. ", count: 200),
                createdAt: Date())]

            let dayFormatter = DateFormatter()
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.dateFormat = "yyyy-MM-dd"
            let panel = DictorControlPanelApp()
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000),
                                                      size: MAIN_WINDOW_SIZE),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentMinSize = MAIN_WINDOW_SIZE
            window.contentMaxSize = MAIN_WINDOW_SIZE
            panel.window = window
            // Раскладка меняет размер только показанному окну.
            window.orderFrontRegardless()
            defer {
                window.orderOut(nil)
                panel.window = nil
            }
            @MainActor func check(_ what: String) throws {
                panel.refresh(force: true)
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                try expect(window.contentView?.frame.size ?? .zero, equals: MAIN_WINDOW_SIZE,
                           "\(what) must not resize the window")
            }
            let release = DictorRelease(tagName: "v9.9.9", version: "9.9.9", body: "", htmlURL: "")
            for language in [InterfaceLanguage.russian, .english] {
                settings.interfaceLanguage = language
                for section in [MainWindowSection.today, .history, .dictionary] {
                    panel.mainSection = section
                    try check("\(section), \(language)")
                }
                // Окно цело, но и текст не раздавлен в столбик по букве.
                for text in [longWord, "мой адрес", longSource, "Коротко"] {
                    guard let label = window.contentView.flatMap({ Self.textField(containing: text, in: $0) }) else {
                        throw SelfTestFailure.failed("the dictionary lost «\(text.prefix(20))…»")
                    }
                    try expect(label.frame.width > 40, equals: true,
                               "«\(text.prefix(20))…» is squeezed to \(label.frame.width) pt, \(language)")
                }
                panel.mainSection = .stats
                // Пусто, мало (длинная сноска) и много (длинные числа с приростом).
                for characters in [0, 1_000, 400_000] {
                    settings.dailyDictationUsage = characters == 0 ? [] : (0..<400).map { back in
                        let date = Calendar.current.date(byAdding: .day, value: -back, to: Date()) ?? Date()
                        return DailyDictationUsage(day: dayFormatter.string(from: date),
                                                   dictationCount: 40,
                                                   characterCount: back < 32 ? characters : characters / 9,
                                                   audioSeconds: Double(characters) / 15, asrSeconds: 1)
                    }
                    for period in StatsPeriod.allCases {
                        panel.statsPeriod = period
                        try check("stats \(period) at \(characters), \(language)")
                    }
                }
                panel.mainSection = .settings
                for tab in ["dictation", "app", "service"] {
                    panel.settingsTab = tab
                    for state in [ControlPanelUpdateState.notChecked, .available(release),
                                  .failed(String(repeating: "Скачивание обрывалось. ", count: 12))] {
                        panel.updateState = state
                        try check("settings \(tab), \(language)")
                    }
                }
                panel.updateState = .notChecked
                panel.settingsTab = "dictation"
                DictorControlPanelApp.languageEditor = LanguageEditorState(selection: .russianEnglish)
                try check("the open language list, \(language)")
                DictorControlPanelApp.languageEditor = nil
            }

            // Удаление слова пересобирает раздел и не отбрасывает к началу.
            panel.mainSection = .dictionary
            panel.refresh(force: true)
            window.layoutIfNeeded()
            guard let scroll = panel.settingsScrollView(in: window) else {
                throw SelfTestFailure.failed("the dictionary does not scroll")
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 1500))
            settings.transcriptCorrections = Array(settings.transcriptCorrections.dropLast())
            panel.refresh(force: true)
            try expect(panel.settingsScrollView(in: window)?.contentView.bounds.origin.y ?? 0, equals: 1500,
                       "removing a word must keep the place in the dictionary")
        }
        try testOnboardingKeepsTheWindowSize()
    }

    /// Первый запуск не раздвигает окно: сноска в одну строку делала его
    /// 1267 pt шириной, и таким оно оставалось и после знакомства. Окно на
    /// каждый шаг своё — раздвинутое само уже не сужается.
    private static func testOnboardingKeepsTheWindowSize() throws {
        try MainActor.assumeIsolated {
            for language in [InterfaceLanguage.russian, .english] {
                for step in OnboardingStep.allCases {
                    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000),
                                                              size: MAIN_WINDOW_SIZE),
                                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                          backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentMinSize = MAIN_WINDOW_SIZE
                    window.contentMaxSize = MAIN_WINDOW_SIZE
                    window.orderFrontRegardless()
                    defer { window.orderOut(nil) }
                    let page = OnboardingPageView(language: language, actions: nil)
                    window.contentView = page
                    for snapshot in onboardingSnapshotsToMeasure(for: step, language: language) {
                        page.apply(step: step, snapshot: snapshot)
                        window.layoutIfNeeded()
                        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                        try expect(window.contentView?.frame.size ?? .zero, equals: MAIN_WINDOW_SIZE,
                                   "onboarding step \(step), \(language), must not resize the window")
                    }
                }
            }
        }
    }

    @MainActor
    private static func onboardingSnapshotsToMeasure(for step: OnboardingStep,
                                                     language: InterfaceLanguage) -> [OnboardingSnapshot] {
        [previewSnapshot(for: step, language: language, triggerMode: .toggle),
         previewSnapshot(for: step, language: language, triggerMode: .hold)]
            + troubledSnapshots(language: language).filter { $0.0 == step }.map { $0.2 }
    }

    @MainActor
    static func textField(containing text: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue.contains(text) { return field }
        for child in view.subviews {
            if let found = textField(containing: text, in: child) { return found }
        }
        return nil
    }

    /// Сочетание, которое занято вторым, не остаётся в окне как выбранное:
    /// раньше служба его молча не получала, и человек жал клавишу впустую.
    static func testShortcutConflictIsRefusedAloud() throws {
        try MainActor.assumeIsolated {
            let panel = DictorControlPanelApp()
            let savedKind = DictorControlPanelApp.hotkeyNoticeKind
            defer { DictorControlPanelApp.hotkeyNoticeKind = savedKind }
            func choice(_ name: String) throws -> HotkeyChoice {
                guard let found = MODIFIER_HOTKEY_CHOICES.first(where: { $0.name == name }) else {
                    throw SelfTestFailure.failed("no shortcut named \(name)")
                }
                return found
            }
            let command = try choice("Right Command"), option = try choice("Right Option")
            var draft = ControlPanelSettingsDraft(settings: Settings.shared)
            draft.dictationHotkey = command
            draft.alternateCompletionHotkey = option
            draft.alternateCompletionEnabled = true
            panel.settingsDraft = draft

            for (selected, kind) in [(option, ControlPanelShortcutKind.dictation),
                                     (command, .alternateCompletion)] {
                panel.hotkeyNotice = nil
                panel.adoptRecordedShortcut(selected, kind: kind)
                try expect(panel.settingsDraft, equals: draft, "a refused shortcut must not stay selected")
                try expect(panel.hotkeyNotice?.isEmpty ?? true, equals: false, "the refusal must be shown")
                try expect(panel.pendingSettingsApply == nil, equals: true, "nothing to apply after a refusal")
            }
            // Клавиша-часть второго сочетания — тоже отказ.
            var overlapping = draft
            overlapping.alternateCompletionHotkey = HotkeyChoice(name: "Command D", keycode: 2, isModifier: false,
                                                                 modifierFlag: nil,
                                                                 requiredModifiers: .maskCommand)
            try expect(panel.shortcutRefusal(overlapping, changed: .dictation) == nil, equals: false,
                       "a shortcut that is part of the other one must be refused")
            // Второе сочетание выключено — его клавиша свободна.
            var off = draft
            off.alternateCompletionEnabled = false
            off.dictationHotkey = option
            try expect(panel.shortcutRefusal(off, changed: .dictation) == nil, equals: true,
                       "a switched-off shortcut must not block its key")

            let shift = try choice("Right Shift")
            panel.adoptRecordedShortcut(shift, kind: .alternateCompletion)
            panel.pendingSettingsApply?.cancel()
            try expect(panel.settingsDraft?.alternateCompletionHotkey, equals: shift,
                       "a free shortcut is accepted")
        }
    }
}
#endif
