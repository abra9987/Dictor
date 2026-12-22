import AppKit

// MARK: - Текст у курсора
//
// Черновик диктовки курсивом прямо там, куда встанет текст. В само поле
// ничего не печатается: это отдельное прозрачное окно поверх него. Печать
// по-настоящему с последующим стиранием оставляла бы следы — историю
// отмены, автосохранение, «печатает…» в мессенджерах, — а Esc не смог бы
// убрать её начисто. Окно исчезает в тот миг, когда вставляется чистовик.
//
// Где поле, Dictor узнаёт через Accessibility (InsertionTarget.swift):
// иногда точное место курсора, чаще — только рамку поля. Под строками
// лежит размытая подложка: цвет поля неизвестен, а в пустом поле на том же
// месте стоит подсказка вроде «Напишите сообщение».

/// Куда ставить черновик.
enum GhostTextAnchor: Equatable {
    /// Известно место курсора и, если повезло, рамка поля вокруг него.
    case caret(NSRect, field: NSRect?)
    /// Известна только рамка поля.
    case field(NSRect)

    var logName: String {
        switch self {
        case .caret: return "caret"
        case .field: return "field"
        }
    }

    /// Экран, на котором стоит якорь: тот, что его содержит, иначе ближайший.
    func screen(among screens: [NSRect]) -> NSRect? {
        let place: NSRect
        switch self {
        case .caret(let caret, _): place = caret
        case .field(let field): place = field
        }
        func distance(to screen: NSRect) -> CGFloat {
            hypot(max(screen.minX - place.midX, 0, place.midX - screen.maxX),
                  max(screen.minY - place.midY, 0, place.midY - screen.maxY))
        }
        return screens.min { distance(to: $0) < distance(to: $1) }
    }

    /// Самое высокое поле, в котором черновик ставится без курсора: две
    /// строки с отступами. В высоком поле (терминал, многострочный ввод)
    /// без курсора не угадать, где встанет текст, — лучше счётчик.
    static let maxFieldHeight: CGFloat = 72

    /// Из цели вставки: «caret» в названии способа — точное место курсора.
    /// Цель из кэша («cache») — место, где курсор был раньше: курсором её
    /// не считаем, только полем.
    init?(target: FocusedInsertionTargetFrame) {
        let kind = target.resolutionKind
        if kind.contains("caret"), !kind.contains("cache") {
            let field = target.visualFrame == target.frame ? nil : target.visualFrame
            self = .caret(target.frame, field: field)
        } else if target.visualFrame.height <= Self.maxFieldHeight {
            self = .field(target.visualFrame)
        } else {
            return nil
        }
    }
}

struct GhostTextLayout: Equatable {
    /// Рамка окна в координатах экрана.
    var frame: NSRect
    /// Строки сверху вниз.
    var lines: [String]
    var fontSize: CGFloat
    var lineHeight: CGFloat

    static let maxLines = 3
    static let padding: CGFloat = 6
    static let minimumWidth: CGFloat = 220
    static let fieldInset: CGFloat = 10

    /// Раскладка черновика у якоря. `measure` — ширина строки этим шрифтом:
    /// параметром, чтобы самотест считал без шрифтов. `screen` — экран
    /// якоря: у его края черновик сдвигается внутрь, иначе у курсора в конце
    /// строки или в чате у нижнего края самые свежие слова были не видны.
    /// Экран целиком, без вычета Дока: окно черновика стоит поверх него.
    static func make(text: String, anchor: GhostTextAnchor, screen: NSRect? = nil,
                     measure: (String, CGFloat) -> CGFloat) -> GhostTextLayout? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        guard !words.isEmpty else { return nil }

        let fontSize: CGFloat
        let left: CGFloat
        var right: CGFloat
        let firstLineMidY: CGFloat
        switch anchor {
        case .caret(let caret, let field):
            fontSize = min(28, max(11, (caret.height * 0.78).rounded()))
            left = caret.maxX + 1
            right = field.map { $0.maxX - fieldInset } ?? (left + minimumWidth * 2)
            firstLineMidY = caret.midY
        case .field(let field):
            fontSize = 15
            left = field.minX + fieldInset
            right = field.maxX - fieldInset
            let line = (fontSize * 1.35).rounded()
            // Однострочное поле — строка посередине, высокое — сверху.
            firstLineMidY = field.height <= line * 2 + 16
                ? field.midY
                : field.maxY - fieldInset - line / 2
        }
        let lineHeight = (fontSize * 1.35).rounded()
        if let screen { right = min(right, screen.maxX - padding) }
        let width = max(minimumWidth, right - left)

        // Перенос по словам. Слово длиннее строки остаётся строкой целиком —
        // режет его подложка, а не середина слова.
        var lines: [String] = []
        var current = ""
        for word in words {
            let candidate = current.isEmpty ? word : current + " " + word
            if current.isEmpty || measure(candidate, fontSize) <= width {
                current = candidate
            } else {
                lines.append(current)
                current = word
            }
        }
        if !current.isEmpty { lines.append(current) }

        // Видны последние строки, начало уходит за «…» — как в капсуле.
        if lines.count > maxLines {
            lines = Array(lines.suffix(maxLines))
            lines[0] = "… " + lines[0]
        }

        let widest = lines.map { measure($0, fontSize) }.max() ?? 0
        let windowWidth = (min(width, widest) + padding * 2).rounded(.up)
        let windowHeight = lineHeight * CGFloat(lines.count) + padding * 2
        let top = firstLineMidY + lineHeight / 2 + padding
        var frame = NSRect(x: (left - padding).rounded(),
                           y: (top - windowHeight).rounded(),
                           width: windowWidth,
                           height: windowHeight)
        if let screen {
            // Не влез справа от курсора — встаёт на всю ширину переноса, а не
            // на ширину строк: та меняется с каждым словом, и текст ездил бы
            // вбок прямо под глазами.
            let free = screen.maxX - padding - left
            if width > free, lines.count > 1 || widest > free {
                frame.origin.x = (screen.maxX - width - padding * 2).rounded(.down)
            }
            frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
            frame.origin.y = max(screen.minY, frame.minY)
        }
        return GhostTextLayout(frame: frame, lines: lines, fontSize: fontSize,
                               lineHeight: lineHeight)
    }

    static func italicFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }

    static func measure(_ string: String, size: CGFloat) -> CGFloat {
        NSAttributedString(string: string, attributes: [.font: italicFont(size: size)])
            .size().width.rounded(.up)
    }
}

/// Окно черновика: не берёт фокус и пропускает клики к полю под ним.
final class GhostTextPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect) {
        super.init(contentRect: frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

final class GhostTextView: NSView {
    var layout: GhostTextLayout? { didSet { needsDisplay = true } }
    var failed = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    /// Прямоугольники подложки — по строке на каждую, в координатах вида.
    static func lineRects(for layout: GhostTextLayout) -> [NSRect] {
        layout.lines.enumerated().map { index, line in
            let width = GhostTextLayout.measure(line, size: layout.fontSize)
            return NSRect(x: 0,
                          y: GhostTextLayout.padding + CGFloat(index) * layout.lineHeight - 1,
                          width: min(layout.frame.width, width + GhostTextLayout.padding * 2),
                          height: layout.lineHeight + 2)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let layout else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let fill = dark ? NSColor(hex: 0x1E1D1B, alpha: CapsuleGlass.isEnabled ? 0.55 : 0.94)
                        : NSColor(hex: 0xFCFBF9, alpha: CapsuleGlass.isEnabled ? 0.6 : 0.96)
        fill.setFill()
        for rect in Self.lineRects(for: layout) {
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        }
        let color: NSColor = failed
            ? NSColor(hex: 0xE0A21B)
            : (dark ? NSColor(hex: 0xF2F1EE, alpha: 0.78) : NSColor(hex: 0x1C1B19, alpha: 0.68))
        let font = GhostTextLayout.italicFont(size: layout.fontSize)
        for (index, line) in layout.lines.enumerated() {
            let text = NSAttributedString(string: line, attributes: [
                .font: font,
                .foregroundColor: color,
            ])
            let height = text.size().height
            let y = GhostTextLayout.padding + CGFloat(index) * layout.lineHeight
                + (layout.lineHeight - height) / 2
            text.draw(at: NSPoint(x: GhostTextLayout.padding, y: y.rounded()))
        }
    }
}

/// Показывает черновик у курсора и убирает его. Окно есть только пока есть
/// что показать.
@MainActor
final class GhostTextController {
    enum Phase: Equatable {
        case hidden
        case live
        case transcribing
        case finishing
    }

    private(set) var phase: Phase = .hidden
    private(set) var panel: GhostTextPanel?
    private var view: GhostTextView?
    private var backdrop: NSVisualEffectView?
    private(set) var anchor: GhostTextAnchor?
    private(set) var text = ""
    private var token = 0
    /// Уход начат без итога (hide). Если сразу следом приходит ошибка, её
    /// ещё надо показать: при выключенной капсуле finishBusyHUD прячет всё
    /// раньше, чем звучит signalDictationFailure.
    private var hidingWithoutResult = false

    var isVisible: Bool { panel?.isVisible == true && phase != .hidden }

    /// Новая запись: старый черновик и его таймеры забываются.
    func begin() {
        tearDown()
        phase = .live
    }

    /// `fromCache` — ответ не от поля, а из памяти о нём (живой запрос в
    /// этот раз не ответил). Такой ответ годится, только пока якоря нет:
    /// иначе черновик на один тик прыгал бы с курсора к краю поля.
    func setAnchor(_ anchor: GhostTextAnchor?, fromCache: Bool = false) {
        guard phase == .live || phase == .transcribing else { return }
        if fromCache, self.anchor != nil { return }
        guard self.anchor != anchor else { return }
        if let old = self.anchor, old.logName != anchor?.logName {
            log("ghost text: anchor changed from \(old.logName) to \(anchor?.logName ?? "none")")
        }
        self.anchor = anchor
        relayout()
    }

    func update(text: String) {
        guard phase == .live else { return }
        self.text = text
        relayout()
    }

    /// Клавишу отпустили: черновик остаётся и дышит до вставки чистовика.
    func showTranscribing() {
        guard phase == .live else { return }
        phase = .transcribing
        guard let layer = view?.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 1
        breathe.toValue = 0.5
        breathe.duration = 0.9
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(breathe, forKey: "breathe")
    }

    /// Чистовик вот-вот встанет на это место — черновик уходит сразу,
    /// иначе на долю секунды видны оба.
    func vanishForInsertion() {
        tearDown()
    }

    /// Не получилось: на месте черновика коротко говорится об этом.
    /// Возвращает true, если сказать было где.
    @discardableResult
    func fail(message: String) -> Bool {
        let canShow = phase == .live || phase == .transcribing
            || (phase == .finishing && hidingWithoutResult)
        guard canShow, anchor != nil else {
            tearDown()
            return false
        }
        phase = .finishing
        hidingWithoutResult = false
        panel?.alphaValue = 1
        view?.layer?.removeAnimation(forKey: "breathe")
        text = message
        view?.failed = true
        relayout(force: true)
        fadeOut(after: CornerCounterMetrics.failedHoldSeconds)
        return panel != nil
    }

    /// Запись кончилась без текста (отмена, Esc, сон).
    func hide() {
        guard phase != .hidden, phase != .finishing else { return }
        phase = .finishing
        hidingWithoutResult = true
        view?.layer?.removeAnimation(forKey: "breathe")
        fadeOut(after: 0)
    }

    func tearDown() {
        token += 1
        phase = .hidden
        hidingWithoutResult = false
        anchor = nil
        text = ""
        view?.layer?.removeAllAnimations()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        view = nil
        backdrop = nil
    }

    private func relayout(force: Bool = false) {
        guard force || phase == .live || phase == .transcribing else { return }
        guard let anchor,
              let layout = GhostTextLayout.make(text: text, anchor: anchor,
                                                screen: anchor.screen(among: NSScreen.screens.map(\.frame)),
                                                measure: { GhostTextLayout.measure($0, size: $1) })
        else {
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? build(frame: layout.frame)
        panel.setFrame(layout.frame, display: false)
        view?.frame = NSRect(origin: .zero, size: layout.frame.size)
        view?.layout = layout
        if let backdrop {
            backdrop.frame = view?.bounds ?? .zero
            backdrop.maskImage = Self.mask(for: layout)
        }
        panel.orderFrontRegardless()
    }

    private func build(frame: NSRect) -> GhostTextPanel {
        let panel = GhostTextPanel(frame: frame)
        let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        if CapsuleGlass.isEnabled {
            let effect = NSVisualEffectView(frame: host.bounds)
            effect.blendingMode = .behindWindow
            effect.material = .popover
            effect.state = .active
            host.addSubview(effect)
            backdrop = effect
        }
        let view = GhostTextView(frame: host.bounds)
        view.wantsLayer = true
        host.addSubview(view)
        panel.contentView = host
        self.panel = panel
        self.view = view
        return panel
    }

    /// Маска размытия по строкам: размытие «за окном» рисует WindowServer,
    /// и форму он берёт только из картинки-маски.
    private static func mask(for layout: GhostTextLayout) -> NSImage {
        let size = layout.frame.size
        return NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            for rect in GhostTextView.lineRects(for: layout) {
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            }
            return true
        }
    }

    private func fadeOut(after delay: TimeInterval) {
        token += 1
        let current = token
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.token == current, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = CornerCounterMetrics.fadeOutSeconds
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.token == current else { return }
                    self.tearDown()
                }
            })
        }
    }
}
