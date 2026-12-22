import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Плавающая капсула (макет 6c): прилипание к краям и удержание в
    /// пределах экрана. Проверить это мышью нельзя — нужен второй монитор,
    /// терпение и хорошая память на пиксели.
    static func testFloatingCapsuleGeometry() throws {
        let m = FloatingCapsuleMetrics.self
        // Экран без Дока и строки меню: visibleFrame, а не frame.
        let visible = NSRect(x: 0, y: 60, width: 1440, height: 840)
        let size = NSSize(width: 200 + m.shadowInset * 2, height: 30 + m.shadowInset * 2)

        func window(capsuleAt point: NSPoint) -> NSRect {
            // Из положения капсулы — положение окна: оно шире на поле под тень.
            NSRect(origin: NSPoint(x: point.x - m.shadowInset, y: point.y - m.shadowInset),
                   size: size)
        }

        // Отпущена в семи точках от левого края — прилипает и встаёт на 16.
        let nearLeft = FloatingCapsuleMetrics.snappedOrigin(
            windowFrame: window(capsuleAt: NSPoint(x: visible.minX + 7, y: 400)),
            restSize: size, visibleFrame: visible)
        try expect(nearLeft.x + m.shadowInset, equals: visible.minX + m.snapMargin,
                   "a capsule dropped near the left edge should snap to it")

        // Отпущена посреди экрана — остаётся там, где её отпустили.
        let middlePoint = NSPoint(x: 600, y: 400)
        let middle = FloatingCapsuleMetrics.snappedOrigin(
            windowFrame: window(capsuleAt: middlePoint), restSize: size, visibleFrame: visible)
        try expect(middle, equals: window(capsuleAt: middlePoint).origin,
                   "a capsule dropped in the open should stay where it was left")

        // Правый край: прилипает правым боком капсулы, а не окна.
        let nearRight = FloatingCapsuleMetrics.snappedOrigin(
            windowFrame: window(capsuleAt: NSPoint(x: visible.maxX - 200 - 5, y: 400)),
            restSize: size, visibleFrame: visible)
        try expect(nearRight.x + m.shadowInset + 200,
                   equals: visible.maxX - m.snapMargin,
                   "the capsule's own right edge should land on the margin")

        // Низ экрана: над Доком, а не под ним.
        let nearBottom = FloatingCapsuleMetrics.snappedOrigin(
            windowFrame: window(capsuleAt: NSPoint(x: 600, y: visible.minY + 9)),
            restSize: size, visibleFrame: visible)
        try expect(nearBottom.y + m.shadowInset, equals: visible.minY + m.snapMargin,
                   "a capsule near the bottom should sit above the Dock, not under it")

        // Уехавшую за экран возвращаем: монитор мог отключиться или сменить
        // разрешение, и капсула осталась бы недосягаемой.
        let offscreen = FloatingCapsuleMetrics.clampedOrigin(
            NSPoint(x: 5000, y: -3000), windowSize: size, visibleFrame: visible)
        try expect(offscreen.x + m.shadowInset + 200, equals: visible.maxX,
                   "a capsule off the right side should come back to the edge")
        try expect(offscreen.y + m.shadowInset, equals: visible.minY,
                   "a capsule below the screen should come back to the bottom")

        // Состояния растут в одну сторону: покой → наведение → запись.
        try MainActor.assumeIsolated {
            let view = FloatingCapsuleView(frame: .zero)
            view.hotkeyTitle = "⌘ ⌥"
            let idle = view.capsuleWidth(for: .idle)
            let hover = view.capsuleWidth(for: .hover)
            let recording = view.capsuleWidth(for: .recording)
            try expect(idle < hover, equals: true,
                       "hover shows actions and must be wider than rest: \(idle) vs \(hover)")
            // Строго по макету 6c: запись — самое широкое состояние. Раньше
            // здесь стояла дизъюнкция (hover < recording || recording > idle),
            // которая при уже доказанном idle < hover почти не могла упасть.
            try expect(hover < recording, equals: true,
                       "recording is the widest state: \(hover) vs \(recording)")
            try expect(view.geometry.height(for: .idle)
                        < view.geometry.height(for: .recording), equals: true,
                       "the capsule grows from rest to recording, never shrinks")

            // Размер — общий с капсулой у курсора: в записи высоты совпадают
            // число в число, Large — макет 6c как есть, и ширина следует за
            // размером, а не остаётся от прежнего.
            let large = FloatingCapsuleGeometry(size: .large)
            try expect([large.idleHeight, large.hoverHeight, large.recordingHeight],
                       equals: [30, 40, 44],
                       "Large keeps the mockup 6c heights")
            for size in RecordingHUDSize.allCases {
                let geometry = FloatingCapsuleGeometry(size: size)
                try expect(geometry.recordingHeight, equals: size.capsuleHeight,
                           "recording height must match the cursor capsule for \(size.rawValue)")
                try expect(geometry.idleHeight < geometry.hoverHeight
                            && geometry.hoverHeight < geometry.recordingHeight, equals: true,
                           "states must grow rest → hover → recording for \(size.rawValue)")
                for pointSize in [geometry.hotkeyFontSize, geometry.dictateFontSize,
                                  geometry.historyFontSize, geometry.timerFontSize,
                                  geometry.hintFontSize] {
                    try expect(pointSize >= 10, equals: true,
                               "no capsule text may drop below 10 pt for \(size.rawValue)")
                }
            }
            view.geometry = FloatingCapsuleGeometry(size: .compact)
            let compactRecording = view.capsuleWidth(for: .recording)
            try expect(compactRecording < recording, equals: true,
                       "a compact capsule must be narrower than the large one: \(compactRecording) vs \(recording)")
            try expect(view.windowSize(for: .recording).height,
                       equals: RecordingHUDSize.compact.capsuleHeight + FloatingCapsuleMetrics.shadowInset * 2,
                       "the window follows the geometry height")
        }
        try testFloatingCapsuleClicks()
        try testFloatingCapsuleGrowsInsideScreen()
        try testRestingPlaceIsDictate()
    }

    /// Где бы капсула ни стояла, клик по ней без прицеливания — диктовка:
    /// место в покое после раскрытия лежит под «Диктовать», а «История» и
    /// «⋯» остаются в стороне.
    static func testRestingPlaceIsDictate() throws {
        try MainActor.assumeIsolated {
            let m = FloatingCapsuleMetrics.self
            let visible = NSRect(x: -1920, y: -200, width: 1920, height: 1055)
            for size in RecordingHUDSize.allCases {
                for language in [InterfaceLanguage.russian, .english] {
                    let view = FloatingCapsuleView(frame: .zero)
                    view.hotkeyTitle = "⌘ ⌥"
                    view.language = language
                    view.geometry = FloatingCapsuleGeometry(size: size)
                    view.state = .hover
                    let rest = view.windowSize(for: .idle)
                    let corner = m.defaultOrigin(restSize: rest, visibleFrame: visible)
                    let leftmost = visible.minX - m.shadowInset
                    let rightmost = visible.maxX - rest.width + m.shadowInset
                    // Прилипшая, вплотную к краю, посередине и на полпути:
                    // там капсула раскрывается не ровно в одну сторону.
                    let places = [("the default corner", corner.x),
                                  ("the left margin", leftmost + m.snapMargin),
                                  ("the left edge", leftmost), ("the right edge", rightmost),
                                  ("near the left", leftmost + 50), ("near the right", rightmost - 50),
                                  ("the middle", visible.midX)]
                    for (place, x) in places {
                        let center = NSPoint(x: x + rest.width / 2, y: corner.y + rest.height / 2)
                        let open = m.placement(growingFrom: center, restSize: rest,
                                               size: view.windowSize(for: .hover), visibleFrame: visible)
                        // Клик может прийти и посреди анимации.
                        for progress in [CGFloat(0.3), 0.7, 1] {
                            let width = rest.width + (open.frame.width - rest.width) * progress
                            let height = rest.height + (open.frame.height - rest.height) * progress
                            let window = NSRect(x: x + (open.frame.minX - x) * progress,
                                                y: corner.y + (open.frame.minY - corner.y) * progress,
                                                width: width, height: height)
                            view.frame = NSRect(origin: .zero, size: window.size)
                            view.actionsMirrored = open.mirrored
                            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                                throw SelfTestFailure.failed("the capsule could not be drawn")
                            }
                            view.cacheDisplay(in: view.bounds, to: rep)
                            let point = NSPoint(x: center.x - window.minX, y: center.y - window.minY)
                            try expect(view.action(at: point), equals: .dictate,
                                       "\(size.rawValue) \(language): the resting place at \(place) must dictate, opened by \(progress)")
                        }
                    }
                    // Зеркальный ряд — полный: оба других действия на месте.
                    view.frame = NSRect(origin: .zero, size: view.windowSize(for: .hover))
                    view.actionsMirrored = true
                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                        throw SelfTestFailure.failed("the capsule could not be drawn")
                    }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    var actions: [FloatingCapsuleAction] = []
                    for x in stride(from: CGFloat(0), to: view.bounds.width, by: 1) {
                        guard let action = view.action(at: NSPoint(x: x, y: view.bounds.midY)),
                              actions.last != action else { continue }
                        actions.append(action)
                    }
                    try expect(actions, equals: [.menu, .history, .dictate],
                               "\(size.rawValue) \(language): the mirrored row keeps all three actions")
                }
            }
        }
    }

    /// Нажатия по капсуле: запись кончается кликом, дрожь руки клик не
    /// отменяет, двойной щелчок не начинает и не кончает запись разом.
    static func testFloatingCapsuleClicks() throws {
        try MainActor.assumeIsolated {
            let view = FloatingCapsuleView(frame: .zero)
            view.hotkeyTitle = "⌘ ⌥"
            // Окно никогда не показывается: оно нужно только событиям мыши.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(view)
            var actions: [FloatingCapsuleAction] = []
            var dragsEnded = 0
            view.onAction = { actions.append($0) }
            view.onDragEnded = { dragsEnded += 1 }
            // Курсор свой: настоящим сейчас двигает человек за компьютером.
            var cursor = NSPoint.zero
            view.cursorOnScreen = { cursor }

            @MainActor func enter(_ state: FloatingCapsuleState) throws {
                view.state = state
                view.frame = NSRect(origin: .zero, size: view.windowSize(for: state))
                // Области нажатий считаются при отрисовке.
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw SelfTestFailure.failed("the capsule could not be drawn")
                }
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            /// `point` — в координатах окна, как их сообщает система.
            @MainActor func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int) throws -> NSEvent {
                cursor = window.convertPoint(toScreen: point)
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0,
                                                     clickCount: clicks, pressure: 1) else {
                    throw SelfTestFailure.failed("no synthetic mouse event")
                }
                return event
            }
            @MainActor func click(_ point: NSPoint, clicks: Int = 1, jitter: CGFloat = 0) throws
                -> [FloatingCapsuleAction] {
                actions = []
                let end = NSPoint(x: point.x + jitter, y: point.y)
                view.mouseDown(with: try mouse(.leftMouseDown, point, clicks: clicks))
                if jitter > 0 {
                    view.mouseDragged(with: try mouse(.leftMouseDragged, end, clicks: clicks))
                }
                view.mouseUp(with: try mouse(.leftMouseUp, end, clicks: clicks))
                return actions
            }

            try enter(.recording)
            let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            try expect(try click(center), equals: [.dictate],
                       "a click on the capsule must finish the recording it shows")
            try expect(try click(NSPoint(x: 4, y: 4)), equals: [],
                       "the shadow around the capsule is not a button")
            try expect(try click(center, jitter: 2), equals: [.dictate],
                       "a trembling hand must still finish the recording")
            try expect(try click(center, clicks: 2), equals: [],
                       "the second click of a double-click must not stop what the first started")

            try enter(.hover)
            let dictate = NSPoint(x: FloatingCapsuleMetrics.shadowInset + 24, y: view.bounds.midY)
            try expect(try click(dictate, jitter: 2), equals: [.dictate],
                       "a trembling hand must still start dictation")
            try expect(dragsEnded, equals: 0, "a click must not rewrite the capsule's place")

            try enter(.idle)
            try expect(try click(NSPoint(x: view.bounds.midX, y: view.bounds.midY)), equals: [],
                       "the resting capsule shows no actions and performs none")

            // Капсула раскрывается: окно едет под рукой, а рука стоит.
            try enter(.hover)
            actions = []
            let press = NSPoint(x: dictate.x + 40, y: dictate.y)
            let opening = window.frame.origin
            view.mouseDown(with: try mouse(.leftMouseDown, press, clicks: 1))
            window.setFrameOrigin(NSPoint(x: opening.x + 40, y: opening.y))
            let landed = NSPoint(x: press.x - 39, y: press.y)
            view.mouseDragged(with: try mouse(.leftMouseDragged, landed, clicks: 1))
            view.mouseUp(with: try mouse(.leftMouseUp, landed, clicks: 1))
            try expect(actions, equals: [.dictate],
                       "a click while the capsule is still opening must not be lost")
            try expect(dragsEnded, equals: 0, "the window's own movement is not a drag")

            // Настоящее перетаскивание, начатое посреди раскрытия: капсула
            // проходит ровно столько, сколько рука.
            window.setFrameOrigin(opening)
            let opened = NSPoint(x: opening.x - 30, y: opening.y)
            view.onDragStarted = { window.setFrameOrigin(opened) }
            view.mouseDown(with: try mouse(.leftMouseDown, press, clicks: 1))
            let pulled = NSPoint(x: press.x + 10, y: press.y)
            view.mouseDragged(with: try mouse(.leftMouseDragged, pulled, clicks: 1))
            try expect(window.frame.origin, equals: NSPoint(x: opened.x + 10, y: opened.y),
                       "a drag begun during the opening must not make the capsule jump")
            view.mouseUp(with: try mouse(.leftMouseUp, pulled, clicks: 1))
            try expect(dragsEnded, equals: 1, "a real drag must end by parking the capsule")

            let start = NSPoint(x: 100, y: 40)
            try expect(FloatingCapsuleMetrics.isDrag(from: start, to: NSPoint(x: 102, y: 41)),
                       equals: false, "two points of movement are a click")
            try expect(FloatingCapsuleMetrics.isDrag(from: start, to: NSPoint(x: 100, y: 50)),
                       equals: true, "ten points of movement are a drag")
        }

        try testCapsuleClickReleasesToggle()
    }

    /// Начали клавишей, закончили капсулой: следующее нажатие клавиши
    /// начинает запись, а не пропадает. Клик идёт тем же путём, что в службе.
    static func testCapsuleClickReleasesToggle() throws {
        var toggle = HotkeyTransitionState()
        var recording = false
        let key = hotkeyChoice(forKeycode: 96)
        func pressKey() -> [HotkeyTransitionAction] {
            let actions = toggle.transition(for: event(.keyDown, keycode: key.keycode), hotkey: key,
                                            triggerMode: .toggle, isRecording: recording,
                                            canStartRecording: !recording).actions
            if actions == [.press] { recording = true }
            _ = toggle.transition(for: event(.keyUp, keycode: key.keycode), hotkey: key,
                                  triggerMode: .toggle, isRecording: recording)
            return actions
        }
        func clickCapsule() {
            performCapsuleDictationClick(isRecording: recording,
                                         start: { recording = true },
                                         resetToggle: { toggle.resetToggleState() },
                                         stop: { recording = false })
        }
        try expect(pressKey(), equals: [.press], "the hotkey starts")
        clickCapsule()
        try expect(recording, equals: false, "a click on the capsule finishes the recording")
        try expect(pressKey(), equals: [.press],
                   "after a click on the capsule the next press must start a new recording")
        clickCapsule()
        clickCapsule()
        try expect(recording, equals: true, "without a recording the click starts one")
    }

    /// Раскрытая капсула остаётся на экране, откуда бы ни росла, и после
    /// наведения возвращается ровно на своё место.
    static func testFloatingCapsuleGrowsInsideScreen() throws {
        try MainActor.assumeIsolated {
            let m = FloatingCapsuleMetrics.self
            // Второй монитор слева от главного: координаты отрицательные.
            for visible in [NSRect(x: 0, y: 60, width: 1440, height: 840),
                            NSRect(x: -1920, y: -200, width: 1920, height: 1055)] {
                for size in RecordingHUDSize.allCases {
                    let view = FloatingCapsuleView(frame: .zero)
                    view.hotkeyTitle = "⌘ ⌥"
                    view.geometry = FloatingCapsuleGeometry(size: size)
                    let rest = view.windowSize(for: .idle)
                    func capsule(_ window: NSRect) -> NSRect {
                        window.insetBy(dx: m.shadowInset, dy: m.shadowInset)
                    }
                    @MainActor func grown(_ state: FloatingCapsuleState, from origin: NSPoint) -> NSRect {
                        m.placement(growingFrom: NSPoint(x: origin.x + rest.width / 2,
                                                         y: origin.y + rest.height / 2),
                                    restSize: rest, size: view.windowSize(for: state),
                                    visibleFrame: visible).frame
                    }

                    let places: [(String, NSPoint)] = [
                        ("the default corner", m.defaultOrigin(restSize: rest, visibleFrame: visible)),
                        ("the left edge", NSPoint(x: visible.minX - m.shadowInset, y: visible.midY)),
                        ("the right edge", NSPoint(x: visible.maxX - rest.width + m.shadowInset,
                                                   y: visible.midY)),
                        ("the middle", NSPoint(x: visible.midX, y: visible.midY)),
                    ]
                    for (place, origin) in places {
                        let idle = grown(.idle, from: origin)
                        try expect(idle.origin, equals: origin,
                                   "\(size.rawValue): at rest the capsule stays at \(place)")
                        for state in [FloatingCapsuleState.hover, .recording] {
                            let open = grown(state, from: origin)
                            try expect(visible.contains(capsule(open)), equals: true,
                                       "\(size.rawValue) \(state) must fit the screen from \(place): \(capsule(open))")
                            try expect(capsule(open).contains(capsule(idle)), equals: true,
                                       "\(size.rawValue) \(state) must cover the resting capsule at \(place)")
                        }
                    }

                    // Запись кончена, а курсор остался там, где была капсула
                    // записи: у дальнего её конца действий уже не будет.
                    let corner = m.defaultOrigin(restSize: rest, visibleFrame: visible)
                    for origin in [corner, NSPoint(x: visible.midX, y: visible.midY)] {
                        let recorded = capsule(grown(.recording, from: origin))
                        let actions = grown(.hover, from: origin)
                        let far = NSPoint(x: recorded.minX + 3, y: recorded.midY)
                        try expect(recorded.contains(far), equals: true, "the cursor is on the recording capsule")
                        try expect(m.settledState(cursor: far, hoverFrame: actions), equals: .idle,
                                   "\(size.rawValue): actions must not stay open away from the cursor")
                        let near = NSPoint(x: capsule(actions).minX + 3, y: recorded.midY)
                        try expect(m.settledState(cursor: near, hoverFrame: actions), equals: .hover,
                                   "\(size.rawValue): a cursor on the actions keeps them open")
                    }

                    // Тащат раскрытую капсулу, а прилипнуть должна свёрнутая.
                    let hover = view.windowSize(for: .hover)
                    let dropped = NSRect(x: visible.maxX - hover.width + m.shadowInset, y: visible.midY,
                                         width: hover.width, height: hover.height)
                    let parked = NSRect(origin: m.snappedOrigin(windowFrame: dropped, restSize: rest,
                                                                visibleFrame: visible), size: rest)
                    try expect(capsule(parked).maxX, equals: visible.maxX - m.snapMargin,
                               "\(size.rawValue): dropped at the edge, the capsule rests along it")
                    let open = visible.insetBy(dx: 400, dy: 300)
                    let middle = NSRect(origin: open.origin, size: hover)
                    let left = m.snappedOrigin(windowFrame: middle, restSize: rest, visibleFrame: visible)
                    try expect(left.x + rest.width / 2, equals: middle.midX,
                               "\(size.rawValue): dropped in the open, it shrinks in place")
                }
            }
        }
    }
}
#endif
