import AppKit

#if DEBUG
extension DictorSelfTest {
    static func testKeyboardAndVoiceOver() throws {
        try testControlsWithoutMouse()
        try testFocusRingShape()
        try testWindowIsNamedForVoiceOver()
        try testHistoryListWithoutMouse()
        try testFocusSurvivesRebuild()
        try testFocusFollowsTheEntry()
        try testFocusFollowsTheWord()
    }

    /// Свои контролы без мыши: пробел, Return, стрелки и нажатие VoiceOver
    /// делают то же, что клик, — и ровно один раз.
    static func testControlsWithoutMouse() throws {
        try MainActor.assumeIsolated {
            final class Receiver: NSObject {
                var count = 0
                @objc func hit(_ sender: Any?) { count += 1 }
            }
            _ = NSApplication.shared
            SDKeyboardAccess.testOverride = true
            defer { SDKeyboardAccess.testOverride = nil }
            let window = keyboardTestWindow()
            defer { window.orderOut(nil) }
            @MainActor func show(_ views: [NSView]) {
                let host = SDFlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
                window.contentView = host
                for (index, view) in views.enumerated() {
                    view.frame = NSRect(origin: NSPoint(x: 20, y: 20 + index * 50), size: view.fittingSize)
                    if view.frame.width < 1 { view.setFrameSize(view.intrinsicContentSize) }
                    host.addSubview(view)
                }
                window.initialFirstResponder = host
                window.recalculateKeyViewLoop()
                window.layoutIfNeeded()
            }

            // Тумблер.
            let toggle = SDToggle(), dead = SDToggle()
            _ = SDRowView(title: "Проба", subtitle: "Пояснение", control: toggle)
            var reported: [Bool] = []
            toggle.onToggle = { reported.append($0) }
            dead.isEnabled = false
            dead.onToggle = { _ in reported.append(false) }
            show([dead, toggle])
            window.sendEvent(try key(48, in: window))
            try expect(window.firstResponder === toggle, equals: true,
                       "Tab must skip the disabled toggle and stop at the live one")
            window.sendEvent(try key(49, in: window))
            try expect(reported, equals: [true], "Space must flip the toggle once")
            window.sendEvent(try key(49, in: window, isRepeat: true))
            try expect(reported, equals: [true], "a held Space must not keep flipping")
            window.sendEvent(try key(36, in: window))
            try expect(reported, equals: [true, false], "Return must flip the toggle once")
            try expect(toggle.accessibilityPerformPress(), equals: true, "VoiceOver cannot press the toggle")
            try expect(reported, equals: [true, false, true], "a VoiceOver press must flip the toggle once")
            try expect(toggle.accessibilityValue() as? Bool, equals: true, "VoiceOver must hear the new state")
            try expect(toggle.accessibilityLabel(), equals: "Проба", "the toggle must be called by its row")
            try expect(toggle.accessibilitySubrole(), equals: .switch, "the toggle must be announced as a switch")
            try expect(dead.accessibilityPerformPress(), equals: false, "a disabled toggle must refuse the press")
            dead.keyDown(with: try key(49, in: window))
            try expect(dead.isOn || reported.count != 3, equals: false, "a disabled toggle must not change")
            window.sendEvent(try key(48, in: window))
            try expect(window.firstResponder === toggle, equals: true, "Tab must come back to the only live control")

            // Кнопки.
            let receiver = Receiver()
            let hit = #selector(Receiver.hit(_:))
            let icon = SDRowIconButton(symbolName: "doc.on.doc", tooltip: "Копировать")
            icon.onClick = { receiver.count += 1 }
            let buttons: [SDPressControl] = [
                SDPrimaryActionButton(title: "Главная", shortcut: "⌘C", target: receiver, action: hit),
                SDSecondaryButton(title: "Вторая", target: receiver, action: hit), icon,
            ]
            show(buttons)
            for (index, button) in buttons.enumerated() {
                receiver.count = 0
                window.sendEvent(try key(48, in: window))
                try expect(window.firstResponder === button, equals: true, "Tab must reach button \(index)")
                window.sendEvent(try key(49, in: window))
                window.sendEvent(try key(36, in: window))
                _ = button.accessibilityPerformPress()
                try expect(receiver.count, equals: 3, "Space, Return and VoiceOver must press button \(index)")
                try expect(button.accessibilityRole(), equals: .button, "button \(index) has no role")
                try expect(button.accessibilityLabel()?.isEmpty ?? true, equals: false, "button \(index) has no name")
            }

            // Ряд вариантов: один заход по Tab, стрелки выбирают соседа.
            let pills = SDPills(options: ["a", "b", "c"].map { .init(title: $0.uppercased(), value: $0) },
                                selected: "b")
            let segmented = SDSegmented(titles: ["S", "M"], values: ["s", "m"], selected: "s")
            var chosen: [String] = []
            pills.onSelect = { chosen.append($0) }
            segmented.onSelect = { chosen.append($0) }
            show([pills, segmented])
            @MainActor func focusedChoice() -> String? {
                (window.firstResponder as? SDChoiceButton)?.identifier?.rawValue
            }
            window.sendEvent(try key(48, in: window))
            try expect(focusedChoice(), equals: "b", "Tab must enter the pills at the chosen one")
            window.sendEvent(try key(124, in: window))
            window.sendEvent(try key(124, in: window))
            try expect(chosen, equals: ["c"], "→ must choose the next pill and stop at the last")
            try expect(focusedChoice(), equals: "c", "the focus must follow the choice")
            window.sendEvent(try key(48, in: window))
            try expect(focusedChoice(), equals: "s", "the next Tab must leave the pills")
            window.sendEvent(try key(125, in: window))
            try expect(chosen, equals: ["c", "m"], "↓ must choose the next segment")
            for button in pills.buttons {
                let element = NSAccessibility.unignoredDescendant(of: button) as? NSAccessibilityProtocol
                try expect(element?.accessibilityRole(), equals: .radioButton, "a pill must be announced as a choice")
                try expect((element?.accessibilityValue() as? NSNumber)?.boolValue,
                           equals: button.identifier?.rawValue == "c",
                           "VoiceOver must hear which pill is chosen")
            }

            window.makeFirstResponder(nil)
            let middle = pills.buttons[1]
            let point = middle.convert(NSPoint(x: middle.bounds.midX, y: middle.bounds.midY), to: nil)
            @MainActor func click(_ type: NSEvent.EventType) throws -> NSEvent {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1) else {
                    throw SelfTestFailure.failed("no mouse event")
                }
                return event
            }
            // Кнопка ждёт отпускания мыши в своём цикле: оно уже в очереди.
            NSApp.postEvent(try click(.leftMouseUp), atStart: true)
            middle.mouseDown(with: try click(.leftMouseDown))
            try expect(chosen.last, equals: "b", "a click must choose the pill")
            try expect(window.firstResponder === window, equals: true, "a click must not take the focus")

            // Степпер и кружки цвета.
            let stepper = SDStepperRow(value: 20, step: 20, range: 0...40, suffix: "ms")
            var values: [Int] = []
            stepper.onChange = { values.append($0) }
            let swatches = SDColorSwatches(swatches: ["x", "y", "z"].map {
                .init(value: $0, color: .red, name: "Цвет \($0)")
            }, selected: "x")
            var colors: [String] = []
            swatches.onSelect = { colors.append($0) }
            show([stepper, swatches])
            window.sendEvent(try key(48, in: window))
            for code: UInt16 in [126, 126, 125] { window.sendEvent(try key(code, in: window)) }
            try expect(values, equals: [40, 20], "↑ and ↓ must step within the range")
            guard let arrows = window.firstResponder as? SDStepperArrows else {
                throw SelfTestFailure.failed("Tab does not reach the stepper")
            }
            _ = arrows.accessibilityPerformDecrement()
            try expect(values, equals: [40, 20, 0], "VoiceOver must step the value")
            try expect(arrows.accessibilityValue() as? String, equals: "0 ms", "VoiceOver must hear the value")
            window.sendEvent(try key(48, in: window))
            window.sendEvent(try key(124, in: window))
            let names = (swatches.accessibilityChildren() ?? []).compactMap { $0 as? SDSwatchElement }
            try expect(names.map { $0.accessibilityLabel() ?? "" }, equals: ["Цвет x", "Цвет y", "Цвет z"],
                       "every colour needs a name")
            _ = names[2].accessibilityPerformPress()
            try expect(colors, equals: ["y", "z"], "arrows and VoiceOver must choose a colour")
            stepper.isEnabled = false
            try expect(arrows.canBecomeKeyView || arrows.accessibilityPerformIncrement(), equals: false,
                       "a dimmed stepper must not react")

            // Системная настройка выключена — Tab ведёт себя как раньше.
            SDKeyboardAccess.testOverride = false
            try expect([toggle, buttons[0], pills.buttons[2], swatches].contains { $0.canBecomeKeyView },
                       equals: false, "without keyboard navigation Tab must not stop at buttons")
        }
    }

    /// Кольцо повторяет форму контрола и не выходит туда, где его срежут.
    static func testFocusRingShape() throws {
        try MainActor.assumeIsolated {
            let pill = SDPills(options: [.init(title: "Один", value: "1")], selected: "1").buttons[0]
            pill.frame = NSRect(x: 0, y: 0, width: 60, height: 23)
            let icon = SDRowIconButton(symbolName: "doc.on.doc", tooltip: "Копировать")
            icon.frame = NSRect(x: 0, y: 0, width: 22, height: 22)
            let whole = SDDisclosureRow(title: "Раздел", summary: "", isOpen: false).button
            whole.frame = NSRect(x: 0, y: 0, width: 200, height: 44)
            for (name, view) in [("toggle", SDToggle(frame: NSRect(x: 0, y: 0, width: 36, height: 22))),
                                 ("pill", pill), ("icon", icon), ("disclosure", whole)] as [(String, NSView)] {
                let mask = view.focusRingMaskBounds
                try expect(view.bounds.contains(mask) && mask.width > 10, equals: true,
                           "the \(name) has no ring of its own: \(mask)")
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds),
                      let context = NSGraphicsContext(bitmapImageRep: rep) else {
                    throw SelfTestFailure.failed("no bitmap for the \(name)")
                }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                NSColor.black.setFill()
                view.drawFocusRingMask()
                NSGraphicsContext.restoreGraphicsState()
                let scale = CGFloat(rep.pixelsWide) / view.bounds.width
                @MainActor func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                    rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0
                }
                try expect(alpha(mask.minX + 0.5, mask.minY + 0.5) < 0.5, equals: true,
                           "the ring of the \(name) must follow its rounded corner")
                try expect(alpha(mask.midX, mask.minY + 1) > 0.5, equals: true,
                           "the ring of the \(name) must reach its edge")
            }
        }
    }

    /// Окно целиком: у каждого своего контрола есть роль и имя, и до каждого
    /// раздела можно дойти стрелками. Настоящие контролы здесь не нажимаются.
    static func testWindowIsNamedForVoiceOver() throws {
        try MainActor.assumeIsolated {
            _ = NSApplication.shared
            SDKeyboardAccess.testOverride = true
            let savedFolds = DictorControlPanelApp.openFolds
            defer {
                SDKeyboardAccess.testOverride = nil
                DictorControlPanelApp.openFolds = savedFolds
            }
            let panel = DictorControlPanelApp()
            @MainActor func check(_ view: NSView, _ place: String) throws {
                for control in keyboardTestViews(SDPressControl.self, in: view) where !(control is SDColorSwatches) {
                    let known: [NSAccessibility.Role] = [.button, .checkBox, .incrementor]
                    try expect(control.isAccessibilityElement()
                                && known.contains(control.accessibilityRole() ?? .unknown), equals: true,
                               "\(type(of: control)) in \(place) is not announced as a control")
                    try expect(control.accessibilityLabel()?.isEmpty ?? true, equals: false,
                               "a \(type(of: control)) in \(place) has no name")
                }
                for group in keyboardTestViews(SDChoiceGroup.self, in: view) as [NSView]
                    + keyboardTestViews(SDColorSwatches.self, in: view) {
                    try expect(group.accessibilityRole() == .radioGroup
                                && group.accessibilityLabel()?.isEmpty == false, equals: true,
                               "a \(type(of: group)) in \(place) has no name")
                }
                for button in keyboardTestViews(NSButton.self, in: view) where ["×", "✕", ""].contains(button.title) {
                    try expect(button.accessibilityLabel()?.isEmpty ?? true, equals: false,
                               "a button «\(button.title)» in \(place) has no name")
                    try expect(button.accessibilityLabel() == button.title, equals: false,
                               "a button «\(button.title)» in \(place) is read as a sign, not a word")
                }
            }
            for section in MainWindowSection.allCases where section != .settings {
                panel.mainSection = section
                try check(panel.makeMainWindowView(), section.rawValue)
            }
            panel.mainHistorySearch = "проба"
            panel.mainSection = .history
            try check(panel.makeMainWindowView(), "history search")
            for tab in SETTINGS_TABS {
                for fold in tab.id == "app" ? SETTINGS_FOLDS.map(\.id) : [""] {
                    panel.settingsTab = tab.id
                    DictorControlPanelApp.openFolds = [fold]
                    try check(panel.makeSettingsContentView(), "settings \(tab.id) \(fold)")
                }
            }

            for step in OnboardingStep.allCases {
                let page = OnboardingPageView(language: .russian, actions: nil)
                page.apply(step: step, snapshot: previewSnapshot(for: step, language: .russian, triggerMode: .toggle))
                try check(page, "onboarding \(step)")
            }
            let quick = DictorQuickPanel(state: QuickPanelState(
                enabled: true, language: .russian, selectedMicrophoneUID: "", microphoneFailure: nil, devices: [],
                recent: [TranscriptHistoryEntry(text: "первая диктовка", createdAt: Date())],
                historyKeepingEnabled: true, interfaceLanguage: .russian,
                availableUpdateVersion: "9.9.9", installedVersion: "0",
                serviceStatus: .ready(latencyMilliseconds: nil)))
            quick.isReleasedWhenClosed = false
            try check(quick.contentView ?? NSView(), "the menu-bar panel")

            // Разделы: Tab заходит на открытый, стрелка открывает соседний.
            final class Receiver: NSObject {
                var opened: [MainWindowSection] = []
                @objc func open(_ sender: SDSidebarItemView) { opened.append(sender.section) }
            }
            let receiver = Receiver()
            let list = NSStackView(views: MainWindowSection.allCases.map {
                SDSidebarItemView(section: $0, title: $0.rawValue, count: 3, language: .russian,
                                  isSelected: $0 == .history, target: receiver, action: #selector(Receiver.open(_:)))
            })
            let window = keyboardTestWindow()
            defer { window.orderOut(nil) }
            window.contentView = list
            window.initialFirstResponder = list
            window.recalculateKeyViewLoop()
            window.sendEvent(try key(48, in: window))
            try expect((window.firstResponder as? SDSidebarItemView)?.section, equals: .history,
                       "Tab must enter the sidebar at the open section")
            window.sendEvent(try key(125, in: window))
            try expect(receiver.opened, equals: [.stats], "↓ must open the next section")
        }
    }

    /// История: один заход по Tab на открытую запись, дальше стрелки — и
    /// строка, до которой они дошли, видна целиком.
    static func testHistoryListWithoutMouse() throws {
        try MainActor.assumeIsolated {
            final class Receiver: NSObject {
                var opened: [Int] = []
                @objc func open(_ row: SDHistoryResultRow) { opened.append(row.entryIndex) }
            }
            _ = NSApplication.shared
            SDKeyboardAccess.testOverride = true
            defer { SDKeyboardAccess.testOverride = nil }
            let receiver = Receiver()
            let window = keyboardTestWindow()
            defer { window.orderOut(nil) }
            let list = SDHistoryListView(rowCount: 200) { position in
                SDHistoryResultRow(entryIndex: position, meta: "Заметки", time: "10:0\(position)",
                                   text: "Запись \(position)", highlight: "", isPinned: false,
                                   isSelected: position == 2, target: receiver,
                                   action: #selector(Receiver.open(_:)))
            }
            let before = SDSecondaryButton(title: "До", target: nil, action: #selector(Receiver.open(_:)))
            let after = SDSecondaryButton(title: "После", target: nil, action: #selector(Receiver.open(_:)))
            let host = SDFlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
            before.frame = NSRect(x: 0, y: 0, width: 80, height: 30)
            list.frame = NSRect(x: 0, y: 40, width: 400, height: 300)
            after.frame = NSRect(x: 0, y: 350, width: 80, height: 30)
            for view in [before, list, after] { host.addSubview(view) }
            window.contentView = host
            window.layoutIfNeeded()
            window.initialFirstResponder = host
            window.recalculateKeyViewLoop()
            window.sendEvent(try key(48, in: window))
            window.sendEvent(try key(48, in: window))
            @MainActor func focused() -> SDHistoryResultRow? { window.firstResponder as? SDHistoryResultRow }
            try expect(focused()?.entryIndex, equals: 2, "Tab must enter the list at the open entry")
            try expect(focused()?.accessibilityLabel(), equals: "Запись 2, Заметки, 10:02",
                       "VoiceOver must hear what was dictated, where and when")
            for _ in 0..<12 { window.sendEvent(try key(125, in: window)) }
            try expect(receiver.opened, equals: Array(3...14), "each ↓ must open the next entry once")
            guard let row = focused() else { throw SelfTestFailure.failed("the arrows lost the focus") }
            try expect(row.visibleRect.height, equals: row.bounds.height,
                       "the entry reached with the arrows must be in sight")
            window.sendEvent(try key(126, in: window))
            try expect(receiver.opened.last, equals: 13, "↑ must go back")
            window.sendEvent(try key(48, in: window))
            try expect(window.firstResponder === after, equals: true, "Tab must leave the list in one step")
            window.sendEvent(try key(48, in: window, shift: true))
            try expect(focused() != nil, equals: true, "⇧Tab must come back into the list")
            window.sendEvent(try key(48, in: window, shift: true))
            try expect(window.firstResponder === before, equals: true, "⇧Tab must leave the list in one step")
        }
    }

    /// Окно за краем экрана: ключевым его не делаем, чтобы не забрать
    /// клавиатуру у человека, — событие в него посылает сам тест.
    @MainActor
    static func keyboardTestWindow(size: NSSize = NSSize(width: 400, height: 400)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        return window
    }

    @MainActor
    static func keyboardTestViews<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { keyboardTestViews(type, in: $0) }
    }

    @MainActor
    static func key(_ code: UInt16, in window: NSWindow, isRepeat: Bool = false, shift: Bool = false) throws -> NSEvent {
        let characters = [48: shift ? "\u{19}" : "\t", 49: " ", 36: "\r"][code] ?? ""
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: isRepeat, keyCode: code) else {
            throw SelfTestFailure.failed("no key event for \(code)")
        }
        return event
    }
}
#endif
