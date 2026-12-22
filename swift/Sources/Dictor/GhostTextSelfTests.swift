import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Текст у курсора и счётчик в углу. Главное обещание обоих — окна не
    /// отнимают фокус у поля, куда человек диктует; второе — черновик
    /// встаёт туда, где начнётся текст, и не расползается по экрану.
    static func testGhostText() throws {
        // Моноширинная мерка: 8 pt на символ — раскладка считается без шрифтов.
        let measure: (String, CGFloat) -> CGFloat = { string, _ in CGFloat(string.count) * 8 }

        // Точный курсор в поле: первая строка начинается сразу за курсором
        // и стоит на его высоте.
        let caret = NSRect(x: 300, y: 500, width: 2, height: 18)
        let field = NSRect(x: 200, y: 480, width: 400, height: 60)
        guard let atCaret = GhostTextLayout.make(text: "перенесём созвон на четверг",
                                                 anchor: .caret(caret, field: field),
                                                 measure: measure) else {
            throw NSError(domain: "ghost-text", code: 1)
        }
        try expect(atCaret.lines, equals: ["перенесём созвон на четверг"],
                   "a short draft should stay on one line")
        try expect(atCaret.frame.minX + GhostTextLayout.padding, equals: caret.maxX + 1,
                   "the draft should start right after the caret")
        try expect(abs((atCaret.frame.maxY - GhostTextLayout.padding - atCaret.lineHeight / 2)
                       - caret.midY) < 1, equals: true,
                   "the first line should sit on the caret's line")

        // Длинная диктовка: перенос по ширине поля, видны три последние
        // строки, начало уходит за «…».
        let long = Array(repeating: "слово", count: 60).joined(separator: " ")
        guard let wrapped = GhostTextLayout.make(text: long, anchor: .caret(caret, field: field),
                                                 measure: measure) else {
            throw NSError(domain: "ghost-text", code: 2)
        }
        try expect(wrapped.lines.count, equals: GhostTextLayout.maxLines,
                   "a long draft should show only its last lines")
        try expect(wrapped.lines[0].hasPrefix("… "), equals: true,
                   "a cut-off draft should start with an ellipsis")
        try expect(wrapped.frame.width <= max(GhostTextLayout.minimumWidth,
                                              field.maxX - GhostTextLayout.fieldInset - caret.maxX - 1)
                       + GhostTextLayout.padding * 2 + 1, equals: true,
                   "wrapped lines should stay within the field's width")

        // Только рамка однострочного поля: строка по центру поля, слева
        // с отступом, как у текста в поле.
        let chat = NSRect(x: 100, y: 100, width: 600, height: 44)
        guard let inField = GhostTextLayout.make(text: "привет", anchor: .field(chat),
                                                 measure: measure) else {
            throw NSError(domain: "ghost-text", code: 3)
        }
        try expect(inField.frame.minX + GhostTextLayout.padding, equals: chat.minX + GhostTextLayout.fieldInset,
                   "without a caret the draft should start at the field's text inset")
        try expect(abs(inField.frame.midY - chat.midY) < 1, equals: true,
                   "in a one-line field the draft should be centred vertically")
        try expect(GhostTextLayout.make(text: "  ", anchor: .field(chat), measure: measure) == nil,
                   equals: true, "an empty draft should show nothing")

        // У края экрана черновик сдвигается внутрь: справа и снизу стоят
        // как раз самые свежие слова. Второй монитор — слева и ниже нуля.
        let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let second = NSRect(x: -1920, y: -200, width: 1920, height: 1080)
        for display in [main, second] {
            let atRight = NSRect(x: display.maxX - 40, y: display.midY, width: 2, height: 18)
            let atBottom = NSRect(x: display.minX + 300, y: display.minY + 11, width: 2, height: 18)
            let wide = NSRect(x: display.minX + 200, y: display.minY + 4, width: 900, height: 40)
            for (place, anchor) in [("the right edge", GhostTextAnchor.caret(atRight, field: nil)),
                                    ("the bottom", .caret(atBottom, field: wide)),
                                    ("the corner", .caret(NSRect(x: display.maxX - 3, y: display.minY + 2,
                                                                 width: 2, height: 18), field: nil))] {
                guard let screen = anchor.screen(among: [main, second]),
                      let layout = GhostTextLayout.make(text: long, anchor: anchor, screen: screen,
                                                        measure: measure) else {
                    throw SelfTestFailure.failed("no draft at \(place)")
                }
                try expect(screen, equals: display, "the draft belongs to the caret's display")
                try expect(layout.lines.count, equals: GhostTextLayout.maxLines,
                           "the draft at \(place) has all its lines")
                try expect(display.contains(layout.frame), equals: true,
                           "the draft at \(place) must stay on the screen: \(layout.frame)")
            }
        }
        // У правого края черновик сдвигается один раз, а дальше растёт на
        // месте: строки разной ширины не возят текст вбок.
        let edgeCaret = GhostTextAnchor.caret(NSRect(x: main.maxX - 160, y: main.midY, width: 2, height: 18),
                                              field: nil)
        func edgeDraft(_ text: String) throws -> NSRect {
            guard let layout = GhostTextLayout.make(text: text, anchor: edgeCaret, screen: main,
                                                    measure: measure) else {
                throw SelfTestFailure.failed("no draft at the right edge")
            }
            return layout.frame
        }
        let unshifted: CGFloat = main.maxX - 160 + 2 + 1 - GhostTextLayout.padding
        try expect(try edgeDraft("да").minX, equals: unshifted, "a draft that fits stays at the caret")
        var widths: Set<CGFloat> = []
        var lefts: Set<CGFloat> = []
        var said = ""
        let speech = "давай перенесём завтрашний созвон на четверг потому что во вторник я не успею "
            + "дочитать договор и собрать вопросы к юристу"
        for word in speech.split(separator: " ") {
            said += said.isEmpty ? String(word) : " " + word
            let frame = try edgeDraft(said)
            guard frame.minX != unshifted else { continue }
            widths.insert(frame.width)
            lefts.insert(frame.minX)
        }
        let shifted: CGFloat = main.maxX - GhostTextLayout.minimumWidth - GhostTextLayout.padding * 2
        try expect(widths.count > 1, equals: true, "the probe must cover drafts of different widths")
        try expect(lefts, equals: [shifted],
                   "a growing draft at the right edge must not slide sideways")
        // Есть место — ни точки разницы: черновик стоит у курсора.
        for text in ["перенесём созвон на четверг", long] {
            try expect(GhostTextLayout.make(text: text, anchor: .caret(caret, field: field),
                                            screen: main, measure: measure),
                       equals: GhostTextLayout.make(text: text, anchor: .caret(caret, field: field),
                                                    measure: measure),
                       "away from the edges the screen must not move the draft")
        }

        // Якорь из цели вставки: «caret» в способе — курсор, иначе поле.
        let identity = FocusedInsertionTargetIdentity(applicationPID: 1, windowToken: 1, elementToken: 1)
        let caretTarget = FocusedInsertionTargetFrame(frame: caret, visualFrame: field,
                                                      resolutionKind: "focused caret range",
                                                      identity: identity)
        try expect(GhostTextAnchor(target: caretTarget), equals: .caret(caret, field: field),
                   "a caret target should anchor at the caret")
        let fieldTarget = FocusedInsertionTargetFrame(frame: chat, visualFrame: chat,
                                                      resolutionKind: "focused text element",
                                                      identity: identity)
        try expect(GhostTextAnchor(target: fieldTarget), equals: .field(chat),
                   "a text element target should anchor at the field")
        let cachedCaret = FocusedInsertionTargetFrame(frame: caret, visualFrame: chat,
                                                      resolutionKind: "focused caret range cache",
                                                      identity: identity)
        try expect(GhostTextAnchor(target: cachedCaret), equals: .field(chat),
                   "a remembered caret is not where the caret is now: use the field")
        let terminal = FocusedInsertionTargetFrame(frame: field.insetBy(dx: 0, dy: -300),
                                                   visualFrame: field.insetBy(dx: 0, dy: -300),
                                                   resolutionKind: "focused text element",
                                                   identity: identity)
        try expect(GhostTextAnchor(target: terminal) == nil, equals: true,
                   "a tall field without a caret gives no anchor: the counter takes over")

        // Умолчания новой установки: только для настоящей новой установки
        // и только один раз.
        try expect(Settings.isFreshInstallForIndicators(alreadyDecided: false, onboardingCompleted: false,
                                                         hasHistory: false, indicatorsTouched: false),
                   equals: true, "a clean install should start with the glow and text at the cursor")
        try expect(Settings.isFreshInstallForIndicators(alreadyDecided: false, onboardingCompleted: true,
                                                         hasHistory: false, indicatorsTouched: false),
                   equals: false, "someone who finished onboarding keeps their indicators")
        try expect(Settings.isFreshInstallForIndicators(alreadyDecided: false, onboardingCompleted: false,
                                                         hasHistory: true, indicatorsTouched: false),
                   equals: false, "someone with dictation history keeps their indicators")
        try expect(Settings.isFreshInstallForIndicators(alreadyDecided: false, onboardingCompleted: false,
                                                         hasHistory: false, indicatorsTouched: true),
                   equals: false, "a toggle someone already set must not be overridden")
        try expect(Settings.isFreshInstallForIndicators(alreadyDecided: true, onboardingCompleted: false,
                                                         hasHistory: false, indicatorsTouched: false),
                   equals: false, "the fresh-install decision must be made only once")

        // «Как показывать запись»: каждый готовый режим — ровно свои тумблеры,
        // и из них же читается обратно; прочее — «свой набор».
        for mode in RecordingIndicatorMode.presets {
            guard let toggles = mode.toggles else {
                throw NSError(domain: "ghost-text", code: 4)
            }
            try expect(RecordingIndicatorMode(toggles: toggles), equals: mode,
                       "the \(mode) preset should read back from its own switches")
        }
        try expect(RecordingIndicatorMode(toggles: .init(capsule: true, glow: false, ghostText: true)),
                   equals: .custom, "capsule plus text at the cursor is not a preset")
        try expect(RecordingIndicatorMode(toggles: .init(capsule: false, glow: false, ghostText: false)),
                   equals: .custom, "everything off is not a preset")
        try expect(Set(RecordingIndicatorMode.presets.compactMap(\.toggles).map {
            "\($0.capsule)\($0.glow)\($0.ghostText)" }).count,
                   equals: RecordingIndicatorMode.presets.count,
                   "two presets must never share the same switches")

        // Угол счётчика: Dock справа — левый угол, иначе правый.
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        try expect(CornerCounterPlacement.side(screenFrame: screen,
                                               visibleFrame: NSRect(x: 0, y: 0, width: 1380, height: 875)),
                   equals: .left, "with the Dock on the right the counter should go left")
        try expect(CornerCounterPlacement.side(screenFrame: screen,
                                               visibleFrame: NSRect(x: 0, y: 70, width: 1440, height: 805)),
                   equals: .right, "with the Dock at the bottom the counter should stay right")
        for style in [CornerCounterStyle.tab, .pill, .ring] {
            let frame = CornerCounterPlacement.frame(style: style, screenFrame: screen,
                                                     visibleFrame: screen)
            try expect(screen.contains(frame), equals: true,
                       "the \(style) counter should stay on the screen")
        }

        try MainActor.assumeIsolated {
            for panel in [GhostTextPanel(frame: field), CornerCounterPanel(frame: field)] as [NSPanel] {
                try expect(panel.canBecomeKey, equals: false,
                           "an indicator window must never become key")
                try expect(panel.styleMask.contains(.nonactivatingPanel), equals: true,
                           "an indicator window must not activate Dictor")
                try expect(panel.ignoresMouseEvents, equals: true,
                           "clicks must pass through to the field underneath")
            }

            // Жизнь черновика: окно появляется только с якорем и текстом,
            // уходит при вставке, ошибка без якоря не рисуется нигде.
            let ghost = GhostTextController()
            ghost.begin()
            ghost.update(text: "привет")
            try expect(ghost.panel == nil, equals: true,
                       "the draft must wait for an anchor before showing")
            ghost.setAnchor(.field(chat))
            try expect(ghost.panel != nil, equals: true,
                       "with an anchor and text the draft should show")
            try expect(NSApp?.keyWindow === ghost.panel, equals: false,
                       "showing the draft must not make it the key window")
            ghost.showTranscribing()
            try expect(ghost.phase, equals: .transcribing,
                       "after release the draft should stay until the text lands")
            ghost.update(text: "другое")
            try expect(ghost.text, equals: "привет",
                       "a late draft must not change the text after release")
            ghost.setAnchor(.caret(caret, field: chat))
            ghost.setAnchor(.field(chat), fromCache: true)
            try expect(ghost.anchor, equals: .caret(caret, field: chat),
                       "a remembered target must not replace a live caret anchor")
            // И само окно, а не только расчёт: контроллер знает свой экран.
            if let screen = NSScreen.screens.first?.frame {
                let edge = GhostTextController()
                edge.begin()
                edge.update(text: long)
                edge.setAnchor(.caret(NSRect(x: screen.maxX - 40, y: screen.minY + 11, width: 2, height: 18),
                                      field: nil))
                let shown = edge.panel?.frame ?? .zero
                edge.tearDown()
                try expect(!shown.isEmpty && screen.contains(shown), equals: true,
                           "the draft window must stay on the screen: \(shown)")
            }
            ghost.vanishForInsertion()
            try expect(ghost.panel == nil, equals: true,
                       "the draft must be gone before the final text is pasted")
            ghost.begin()
            try expect(ghost.fail(message: "Не получилось"), equals: false,
                       "without an anchor the failure belongs to the counter")
            ghost.begin()
            ghost.setAnchor(.field(chat))
            try expect(ghost.fail(message: "Не получилось"), equals: true,
                       "with an anchor the failure shows where the text would go")
            // Без капсулы finishBusyHUD прячет индикаторы раньше, чем
            // звучит ошибка: она всё равно должна показаться.
            ghost.begin()
            ghost.setAnchor(.field(chat))
            ghost.update(text: "привет")
            ghost.hide()
            try expect(ghost.fail(message: "Не получилось"), equals: true,
                       "a failure right after hide should still show at the field")
            try expect(ghost.text, equals: "Не получилось",
                       "the failure message should replace the draft")
            ghost.hide()
            try expect(ghost.phase, equals: .finishing,
                       "a shown failure must not be cut short by another hide")
            ghost.tearDown()
            try expect(ghost.panel == nil, equals: true,
                       "after tear-down no draft window should remain")

            if let screen = NSScreen.screens.first {
                let counter = CornerCounterController()
                counter.showRecording(style: .tab, screen: screen, light: false,
                                      voiceColor: SD.C.voiceDark, language: .russian)
                try expect(counter.phase, equals: .recording, "the counter should start recording")
                counter.hide()
                counter.finish(success: false, wordCount: nil)
                try expect(counter.view?.content, equals: .failed,
                           "a failure right after hide should still show on the counter")
                counter.tearDown()
                try expect(counter.panel == nil, equals: true,
                           "after tear-down no counter window should remain")
            }

            try renderIndicatorPreviews()
        }
    }

    /// Картинки для глаз: DICTOR_GHOST_PNG=<папка> сохраняет черновик и все
    /// виды счётчика в светлой и тёмной теме.
    @MainActor
    private static func renderIndicatorPreviews() throws {
        guard let dir = ProcessInfo.processInfo.environment["DICTOR_GHOST_PNG"] else { return }
        func save(_ view: NSView, _ name: String) throws {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        for (appearance, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let field = NSRect(x: 0, y: 0, width: 520, height: 44)
            if let layout = GhostTextLayout.make(
                text: "Давай перенесём созвон на четверг, после обеда мне удобнее. Захвати свежие замеры",
                anchor: .field(field),
                measure: { GhostTextLayout.measure($0, size: $1) }) {
                let view = GhostTextView(frame: NSRect(origin: .zero, size: layout.frame.size))
                view.appearance = NSAppearance(named: appearance)
                view.layout = layout
                try save(view, "ghost-\(name)")
            }
            for style in [CornerCounterStyle.tab, .pill, .ring] {
                let contents: [(CornerCounterView.Content, String)] = [
                    (.recording, "rec"), (.inserted(words: 14), "done"), (.failed, "fail"),
                ]
                for (content, state) in contents {
                    let view = CornerCounterView(frame: NSRect(origin: .zero,
                                                               size: CornerCounterMetrics.size(for: style)))
                    view.style = style
                    view.light = name == "light"
                    view.content = content
                    view.level = 0.6
                    view.elapsedSeconds = 74
                    view.levels = (0..<13).map { CGFloat(abs(sin(Double($0) * 0.9))) }
                    try save(view, "counter-\(style.rawValue)-\(state)-\(name)")
                }
            }
        }
    }
}
#endif
