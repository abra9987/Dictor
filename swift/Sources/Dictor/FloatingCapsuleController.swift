import AppKit

/// Окно капсулы и всё, что делает её «всегда под рукой»: перетаскивание,
/// прилипание к краям и память места — своя для каждого монитора.
@MainActor
final class FloatingCapsuleController {
    weak var delegate: FloatingCapsuleDelegate?

    private var panel: NSPanel?
    private var view: FloatingCapsuleView?
    private(set) var state: FloatingCapsuleState = .idle
    private var isHovered = false
    /// Размер — общий с капсулой у курсора: одна настройка, одна геометрия.
    private var size: RecordingHUDSize = .standard
    private let settings = Settings.shared

    func applySize(_ newSize: RecordingHUDSize) {
        guard newSize != size else { return }
        size = newSize
        guard let view else { return }
        view.geometry = FloatingCapsuleGeometry(size: newSize)
        applyState(state, animated: false)
        clampIntoScreen()
    }

    var isVisible: Bool { panel?.isVisible == true }

    // MARK: - Показ и скрытие

    func show(hotkeyTitle: String, language: InterfaceLanguage) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        view?.hotkeyTitle = hotkeyTitle
        view?.language = language
        applyState(state, animated: false)
        if !panel.isVisible {
            let origin = restoredOrigin(for: panel)
            panel.setFrameOrigin(origin)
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
        isHovered = false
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
            guard let self else { return }
            self.isHovered = hovered
            guard self.state != .recording else { return }
            self.applyState(hovered ? .hover : .idle, animated: true)
        }
        view.onDragMoved = { [weak self] in self?.clampIntoScreen() }
        view.onDragEnded = { [weak self] in
            self?.snapToEdges()
            self?.storeOrigin()
        }
        view.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .dictate: self.delegate?.floatingCapsuleDidRequestDictation()
            case .history: self.delegate?.floatingCapsuleDidRequestHistory()
            case .menu:
                let frame = self.panel?.frame ?? .zero
                self.delegate?.floatingCapsuleDidRequestMenu(
                    at: NSPoint(x: frame.maxX - FloatingCapsuleMetrics.shadowInset,
                                y: frame.minY + FloatingCapsuleMetrics.shadowInset))
            }
        }
        self.view = view
        return panel
    }

    // MARK: - Состояния

    func setRecording(_ recording: Bool) {
        if recording {
            applyState(.recording, animated: true)
        } else {
            applyState(isHovered ? .hover : .idle, animated: true)
        }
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
        let size = view.windowSize(for: newState)
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let frame = NSRect(x: center.x - size.width / 2,
                           y: center.y - size.height / 2,
                           width: size.width, height: size.height)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = FloatingCapsuleMetrics.transitionSeconds
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
        view.needsDisplay = true
        panel.invalidateCursorRects(for: view)
        clampIntoScreen()
    }

    // MARK: - Место на экране

    private func screenKey(for screen: NSScreen) -> String {
        let number = screen.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { "display-\($0.intValue)" } ?? "display-main"
    }

    private func currentScreen() -> NSScreen? {
        guard let panel else { return NSScreen.main }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    /// Место, где капсула стояла в прошлый раз на этом мониторе. Незнакомый
    /// монитор получает угол по умолчанию — правый нижний, подальше от Дока
    /// внизу по центру.
    private func restoredOrigin(for panel: NSPanel) -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return .zero }
        let visible = screen.visibleFrame
        if let stored = storedOrigin() {
            return FloatingCapsuleMetrics.clampedOrigin(stored,
                                                        windowSize: panel.frame.size,
                                                        visibleFrame: visible)
        }
        let inset = FloatingCapsuleMetrics.shadowInset
        return NSPoint(x: visible.maxX - panel.frame.width + inset
                        - FloatingCapsuleMetrics.snapMargin,
                       y: visible.minY - inset + FloatingCapsuleMetrics.snapMargin + 40)
    }

    /// Запомненное место на текущем мониторе, если оно есть.
    private func storedOrigin() -> NSPoint? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        return settings.floatingCapsulePositions[screenKey(for: screen)]
    }

    private func storeOrigin() {
        guard let panel, let screen = currentScreen() else { return }
        var positions = settings.floatingCapsulePositions
        positions[screenKey(for: screen)] = panel.frame.origin
        settings.floatingCapsulePositions = positions
        log("floating capsule parked at \(Int(panel.frame.origin.x)),"
            + "\(Int(panel.frame.origin.y)) on \(screenKey(for: screen))")
    }

    private func clampIntoScreen() {
        guard let panel, let screen = currentScreen() else { return }
        let origin = FloatingCapsuleMetrics.clampedOrigin(panel.frame.origin,
                                                          windowSize: panel.frame.size,
                                                          visibleFrame: screen.visibleFrame)
        if origin != panel.frame.origin { panel.setFrameOrigin(origin) }
    }

    /// Прилипание: капсула, отпущенная у края, встаёт ровно вдоль него.
    /// Иначе она навсегда остаётся «почти у края» и выглядит забытой.
    private func snapToEdges() {
        guard let panel, let screen = currentScreen() else { return }
        let origin = FloatingCapsuleMetrics.snappedOrigin(windowFrame: panel.frame,
                                                          visibleFrame: screen.visibleFrame)
        guard origin != panel.frame.origin else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = FloatingCapsuleMetrics.transitionSeconds
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrameOrigin(origin)
        }
    }
}
