import AppKit

/// Окно капсулы и всё, что делает её «всегда под рукой»: перетаскивание,
/// прилипание к краям и память места — своя для каждого монитора.
@MainActor
final class FloatingCapsuleController {
    weak var delegate: FloatingCapsuleDelegate?

    private var panel: NSPanel?
    private var view: FloatingCapsuleView?
    private(set) var state: FloatingCapsuleState = .idle
    /// Центр капсулы в покое. Все состояния растут из него, а не из рамки
    /// окна: та посреди анимации ещё старая, а у края сдвинута внутрь экрана,
    /// и после каждого наведения капсула отъезжала бы от своего места.
    private var restCenter: NSPoint?
    /// Размер — общий с капсулой у курсора: одна настройка, одна геометрия.
    private var size: RecordingHUDSize = .standard
    private let settings = Settings.shared

    func applySize(_ newSize: RecordingHUDSize) {
        guard newSize != size else { return }
        size = newSize
        guard let view else { return }
        view.geometry = FloatingCapsuleGeometry(size: newSize)
        applyState(state, animated: false)
    }

    var isVisible: Bool { panel?.isVisible == true }

    // MARK: - Показ и скрытие

    func show(hotkeyTitle: String, language: InterfaceLanguage) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        view?.hotkeyTitle = hotkeyTitle
        view?.language = language
        let appearing = !panel.isVisible
        let origin = restoredOrigin()
        if appearing { rest(at: origin) }
        applyState(state, animated: false)
        if appearing {
            panel.orderFrontRegardless()
            let remembered = storedOrigin() != nil
            log("floating capsule shown at \(Int(origin.x)),\(Int(origin.y)) "
                + (remembered ? "(remembered)" : "(default corner)"))
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        view = nil
        state = .idle
        restCenter = nil
    }

    private func makePanel() -> NSPanel {
        let view = FloatingCapsuleView(frame: NSRect(origin: .zero,
                                                     size: NSSize(width: 200, height: 82)))
        view.geometry = FloatingCapsuleGeometry(size: size)
        let panel = NSPanel(contentRect: view.frame,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.contentView = view
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // Тень рисуется внутри окна: у системной не задать ни радиус, ни
        // смещение, а в макете они разные для каждого состояния.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // Панель не активирующая: нажатие «Диктовать» не должно уводить фокус
        // из чужого поля ввода — иначе текст будет некуда вставлять.
        panel.becomesKeyOnlyIfNeeded = true

        view.onHoverChange = { [weak self] hovered in
            guard let self, self.state != .recording else { return }
            self.applyState(hovered ? .hover : .idle, animated: true)
        }
        // Капсулу могли схватить, пока она ещё раскрывается: недоигранная
        // анимация вернула бы окно на прежнее место.
        view.onDragStarted = { [weak self] in
            guard let self else { return }
            self.applyState(self.state, animated: false)
        }
        view.onDragMoved = { [weak self] in self?.keepDragOnScreen() }
        view.onDragEnded = { [weak self] in self?.park() }
        view.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .dictate: self.delegate?.floatingCapsuleDidRequestDictation()
            case .history: self.delegate?.floatingCapsuleDidRequestHistory()
            case .menu:
                // Меню — у того конца капсулы, где «⋯».
                let capsule = (self.panel?.frame ?? .zero)
                    .insetBy(dx: FloatingCapsuleMetrics.shadowInset, dy: FloatingCapsuleMetrics.shadowInset)
                self.delegate?.floatingCapsuleDidRequestMenu(
                    at: NSPoint(x: self.view?.actionsMirrored == true ? capsule.minX : capsule.maxX,
                                y: capsule.minY))
            }
        }
        self.view = view
        return panel
    }

    // MARK: - Состояния

    func setRecording(_ recording: Bool) {
        if recording {
            applyState(.recording, animated: true)
        } else if state == .recording {
            settle()
        }
    }

    /// Раскрыться или вернуться к покою — по тому, где курсор сейчас. Капсула
    /// записи шире раскрытой, а отпущенная у края сдвигается: курсор мог
    /// остаться снаружи. Система об этом не сообщит — окно ушло из-под
    /// мыши, а не мышь из окна, — и капсула так и стояла бы раскрытой.
    private func settle() {
        guard let hover = placement(for: .hover) else { return }
        applyState(FloatingCapsuleMetrics.settledState(cursor: NSEvent.mouseLocation,
                                                       hoverFrame: hover.frame), animated: true)
    }

    func update(level: Float, phase: CGFloat, elapsedSeconds: Int) {
        view?.level = level
        view?.phase = phase
        view?.elapsedSeconds = elapsedSeconds
    }

    func updateHotkey(_ title: String, language: InterfaceLanguage) {
        guard view?.hotkeyTitle != title || view?.language != language else { return }
        view?.hotkeyTitle = title
        view?.language = language
        applyState(state, animated: false)
    }

    /// Смена состояния — это смена размера одного окна. Якорь — центр
    /// капсулы: так она растёт «из себя», а не съезжает углом.
    private func applyState(_ newState: FloatingCapsuleState, animated: Bool) {
        guard let panel, let view else { return }
        state = newState
        view.state = newState
        if let (frame, mirrored) = placement(for: newState) {
            view.actionsMirrored = mirrored
            // Всегда через animator: обычный setFrame посреди анимации
            // отменяется её концом, а нулевая длительность — нет.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animated ? FloatingCapsuleMetrics.transitionSeconds : 0
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        }
        view.needsDisplay = true
        panel.invalidateCursorRects(for: view)
    }

    // MARK: - Место на экране

    /// Где окну стоять в этом состоянии.
    private func placement(for state: FloatingCapsuleState) -> (frame: NSRect, mirrored: Bool)? {
        guard let panel, let view else { return nil }
        let center = restCenter ?? NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard let screen = screen(at: center) else { return nil }
        return FloatingCapsuleMetrics.placement(growingFrom: center,
                                                restSize: view.windowSize(for: .idle),
                                                size: view.windowSize(for: state),
                                                visibleFrame: screen.visibleFrame)
    }

    private func screenKey(for screen: NSScreen) -> String {
        let number = screen.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { "display-\($0.intValue)" } ?? "display-main"
    }

    private func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }

    /// Начало окна капсулы в покое: место, где она стояла в прошлый раз на
    /// этом мониторе. Незнакомый монитор получает угол по умолчанию — правый
    /// нижний, подальше от Дока внизу по центру.
    private func restoredOrigin() -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let screen, let view else { return .zero }
        let visible = screen.visibleFrame
        let size = view.windowSize(for: .idle)
        if let stored = storedOrigin() {
            return FloatingCapsuleMetrics.clampedOrigin(stored, windowSize: size,
                                                        visibleFrame: visible)
        }
        return FloatingCapsuleMetrics.defaultOrigin(restSize: size, visibleFrame: visible)
    }

    /// Запомненное место на текущем мониторе, если оно есть.
    private func storedOrigin() -> NSPoint? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        return settings.floatingCapsulePositions[screenKey(for: screen)]
    }

    /// `origin` — начало окна капсулы в покое.
    private func rest(at origin: NSPoint) {
        guard let view else { return }
        let size = view.windowSize(for: .idle)
        restCenter = NSPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
    }

    /// Капсулу тащат: за край экрана она не уходит, а запись, которая
    /// началась или кончилась в это время, не возвращает её на прежнее место.
    private func keepDragOnScreen() {
        guard let panel else { return }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        if let screen = screen(at: center) {
            let origin = FloatingCapsuleMetrics.clampedOrigin(panel.frame.origin,
                                                              windowSize: panel.frame.size,
                                                              visibleFrame: screen.visibleFrame)
            if origin != panel.frame.origin { panel.setFrameOrigin(origin) }
        }
        restCenter = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
    }

    /// Капсулу отпустили: у края она встаёт ровно вдоль него — иначе она
    /// навсегда остаётся «почти у края» и выглядит забытой. Запоминается
    /// место в покое: раскрытая капсула у края стоит не там.
    private func park() {
        guard let panel, let view,
              let screen = screen(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        else { return }
        let origin = FloatingCapsuleMetrics.snappedOrigin(windowFrame: panel.frame,
                                                          restSize: view.windowSize(for: .idle),
                                                          visibleFrame: screen.visibleFrame)
        rest(at: origin)
        if state == .recording { applyState(.recording, animated: true) } else { settle() }
        let key = screenKey(for: screen)
        var positions = settings.floatingCapsulePositions
        positions[key] = origin
        settings.floatingCapsulePositions = positions
        log("floating capsule parked at \(Int(origin.x)),\(Int(origin.y)) on \(key)")
    }
}

/// Что делает клик «Диктовать» или «Готово» на капсуле.
///
/// Запись могла начать клавиша: без сброса переключателя её следующее
/// нажатие стало бы «стопом» уже законченной записи и пропало.
func performCapsuleDictationClick(isRecording: Bool, start: () -> Void,
                                  resetToggle: () -> Void, stop: () -> Void) {
    guard isRecording else { return start() }
    resetToggle()
    stop()
}
