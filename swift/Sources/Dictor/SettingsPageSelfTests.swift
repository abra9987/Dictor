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
}
#endif
