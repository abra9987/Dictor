import AppKit

// MARK: - Счётчик записи в углу экрана
//
// Спутник света по краям: свет говорит «идёт запись», а сколько она идёт и
// слышит ли Dictor голос, видно в маленьком стеклянном счётчике внизу
// экрана. Счётчик живёт только вместе со светом и только пока идёт
// диктовка: в покое окна нет. Угол — тот, где нет Dock: Dock справа —
// счётчик слева, иначе справа. Ширину Dock внизу узнать нельзя, но он
// стоит по центру и до угла обычно не доходит.

enum CornerCounterStyle: String, CaseIterable {
    /// Вырастает из нижнего края экрана, как продолжение света.
    case tab
    /// Волна и время, как запись в капсуле.
    case pill
    /// Круглый значок со временем, голос — толщина кольца.
    case ring
    case off
}

enum CornerCounterSide: Equatable {
    case left
    case right
}

enum CornerCounterMetrics {
    static let tabSize = NSSize(width: 128, height: 38)
    static let tabRadius: CGFloat = 14
    static let tabInset: CGFloat = 40
    static let pillSize = NSSize(width: 104, height: 30)
    static let ringDiameter: CGFloat = 52
    /// Кольцо голоса рисуется снаружи круга — окну нужен запас.
    static let ringMargin: CGFloat = 6
    static let cornerInset: CGFloat = 30
    static let tabBars = 13
    static let pillBars = 9
    static let barWidth: CGFloat = 2
    static let barGap: CGFloat = 2
    static let slideSeconds: TimeInterval = 0.24
    static let fadeOutSeconds: TimeInterval = 0.25
    static let failedHoldSeconds: TimeInterval = 1.4
    /// Сколько раз в секунду новая полоска уходит в волну. Таймер записи
    /// тикает 24 раза в секунду — волна с той же скоростью мельтешила бы.
    static let barsPerSecond: Double = 12

    static func size(for style: CornerCounterStyle) -> NSSize {
        switch style {
        case .tab, .off: return tabSize
        case .pill: return pillSize
        case .ring:
            let edge = ringDiameter + ringMargin * 2
            return NSSize(width: edge, height: edge)
        }
    }
}

enum CornerCounterPlacement {
    /// Dock справа отнимает у видимой области правый край — тогда угол
    /// левый. Dock внизу, слева, скрытый или на другом экране — правый.
    static func side(screenFrame: NSRect, visibleFrame: NSRect) -> CornerCounterSide {
        visibleFrame.maxX < screenFrame.maxX - 1 ? .left : .right
    }

    /// Рамка окна счётчика. Язычок стоит на самом нижнем крае экрана (поверх
    /// полосы света), пилюля и кольцо — с отступом от угла.
    static func frame(style: CornerCounterStyle, screenFrame: NSRect,
                      visibleFrame: NSRect) -> NSRect {
        let size = CornerCounterMetrics.size(for: style)
        let side = side(screenFrame: screenFrame, visibleFrame: visibleFrame)
        let inset: CGFloat
        let bottom: CGFloat
        switch style {
        case .tab, .off:
            inset = CornerCounterMetrics.tabInset
            bottom = 0
        case .pill:
            inset = CornerCounterMetrics.cornerInset
            bottom = CornerCounterMetrics.cornerInset
        case .ring:
            inset = CornerCounterMetrics.cornerInset - CornerCounterMetrics.ringMargin
            bottom = CornerCounterMetrics.cornerInset - CornerCounterMetrics.ringMargin
        }
        let x = side == .left
            ? screenFrame.minX + inset
            : screenFrame.maxX - inset - size.width
        return NSRect(x: x, y: screenFrame.minY + bottom,
                      width: size.width, height: size.height).integral
    }
}

/// Окно счётчика: не берёт фокус и пропускает клики к окну под ним.
final class CornerCounterPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect) {
        super.init(contentRect: frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Над светом: иначе цветная волна по краю ложится на стекло счётчика.
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

/// Рисует счётчик целиком: стекло, волну, время, итог.
final class CornerCounterView: NSView {
    enum Content: Equatable {
        case recording
        case transcribing
        case inserted(words: Int)
        case failed
    }

    var style: CornerCounterStyle = .tab { didSet { needsDisplay = true } }
    var content: Content = .recording { didSet { needsDisplay = true } }
    var light = false { didSet { needsDisplay = true } }
    var voiceColor: NSColor = SD.C.voiceDark { didSet { needsDisplay = true } }
    var hasBackdrop = false { didSet { needsDisplay = true } }
    var interfaceLanguage: InterfaceLanguage = .russian { didSet { needsDisplay = true } }
    var level: CGFloat = 0
    var elapsedSeconds = 0
    /// Последние уровни голоса, новые в конце.
    var levels: [CGFloat] = []

    override var isFlipped: Bool { false }

    /// Рамка стекла внутри окна: у кольца вокруг круга запас под голос.
    var glassRect: NSRect {
        style == .ring
            ? bounds.insetBy(dx: CornerCounterMetrics.ringMargin, dy: CornerCounterMetrics.ringMargin)
            : bounds
    }

    static func shapePath(style: CornerCounterStyle, in rect: NSRect) -> NSBezierPath {
        switch style {
        case .tab, .off:
            // Скруглены только верхние углы: низ уходит за край экрана.
            let r = min(CornerCounterMetrics.tabRadius, rect.height, rect.width / 2)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.minX, y: rect.minY))
            path.line(to: NSPoint(x: rect.minX, y: rect.maxY - r))
            path.appendArc(withCenter: NSPoint(x: rect.minX + r, y: rect.maxY - r),
                           radius: r, startAngle: 180, endAngle: 90, clockwise: true)
            path.line(to: NSPoint(x: rect.maxX - r, y: rect.maxY))
            path.appendArc(withCenter: NSPoint(x: rect.maxX - r, y: rect.maxY - r),
                           radius: r, startAngle: 90, endAngle: 0, clockwise: true)
            path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            path.close()
            return path
        case .pill, .ring:
            let r = min(rect.width, rect.height) / 2
            return NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        }
    }

    static func timeText(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    static func insertedText(words: Int, language: InterfaceLanguage) -> String {
        localizedText("\(words) " + pluralizeRU(words, "слово", "слова", "слов"),
          "\(words) " + (words == 1 ? "word" : "words"), language: language)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = glassRect
        let path = Self.shapePath(style: style, in: rect)
        let base = light ? NSColor(hex: 0xFCFBF9) : NSColor(hex: 0x1E1D1B)
        let alpha = CapsuleGlass.fillAlpha(solidAlpha: 0.96, light: light, hasBackdrop: hasBackdrop)
        base.withAlphaComponent(alpha).setFill()
        path.fill()
        CapsuleGlass.drawRim(path, in: rect, light: light, alpha: 1, flipped: false)
        if style == .ring { drawRing(around: rect) }

        switch content {
        case .recording, .transcribing:
            if style == .ring {
                drawCentered(Self.timeText(elapsedSeconds), in: rect, font: Self.timeFont)
            } else {
                drawWaveAndTime(in: rect)
            }
        case .inserted(let words):
            drawMark("✓", tint: Self.okColor(light: light),
                     text: style == .ring ? nil : Self.insertedText(words: words, language: interfaceLanguage), in: rect)
        case .failed:
            drawMark("!", tint: NSColor(hex: 0xE0A21B),
                     text: style == .ring ? nil : localizedText("Не вышло", "Failed",
                                                                language: interfaceLanguage),
                     in: rect)
        }
    }

    private static let timeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    private static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    static func okColor(light: Bool) -> NSColor {
        light ? NSColor(hex: 0x3FA96A) : NSColor(hex: 0x54C083)
    }

    private func drawRing(around rect: NSRect) {
        let width: CGFloat
        let color: NSColor
        switch content {
        case .recording: width = 1.5 + 3.5 * level; color = voiceColor
        case .transcribing: width = 1.5; color = voiceColor.withAlphaComponent(0.55)
        case .inserted: width = 1.5; color = Self.okColor(light: light)
        case .failed: width = 1.5; color = NSColor(hex: 0xE0A21B)
        }
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -width / 2, dy: -width / 2))
        ring.lineWidth = width
        color.setStroke()
        ring.stroke()
    }

    private func drawWaveAndTime(in rect: NSRect) {
        let count = style == .pill ? CornerCounterMetrics.pillBars : CornerCounterMetrics.tabBars
        let maxHeight: CGFloat = style == .pill ? 16 : 18
        let padding: CGFloat = style == .pill ? 12 : 16
        let gap: CGFloat = style == .pill ? 8 : 10
        // Язычок упирается в край экрана: содержимое чуть выше середины.
        let midY = style == .tab ? rect.midY + 2 : rect.midY
        let step = CornerCounterMetrics.barWidth + CornerCounterMetrics.barGap
        let recent = Array(levels.suffix(count))
        let padded = Array(repeating: CGFloat(0), count: count - recent.count) + recent
        voiceColor.withAlphaComponent(content == .transcribing ? 0.5 : 1).setFill()
        for (index, value) in padded.enumerated() {
            let height = content == .transcribing
                ? 4
                : max(3, (3 + value * (maxHeight - 3)).rounded())
            let bar = NSRect(x: rect.minX + padding + CGFloat(index) * step,
                             y: midY - height / 2,
                             width: CornerCounterMetrics.barWidth, height: height)
            NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
        }
        let waveWidth = CGFloat(count) * step - CornerCounterMetrics.barGap
        let text = NSAttributedString(string: Self.timeText(elapsedSeconds), attributes: [
            .font: Self.timeFont,
            .foregroundColor: CapsuleGlass.primaryText(light: light),
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: rect.minX + padding + waveWidth + gap,
                              y: (midY - size.height / 2).rounded()))
    }

    private func drawCentered(_ string: String, in rect: NSRect, font: NSFont) {
        let text = NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: CapsuleGlass.primaryText(light: light),
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (rect.midX - size.width / 2).rounded(),
                              y: (rect.midY - size.height / 2).rounded()))
    }

    /// Кружок со знаком и, если есть место, подпись рядом.
    private func drawMark(_ mark: String, tint: NSColor, text: String?, in rect: NSRect) {
        let diameter: CGFloat = style == .ring ? 20 : 16
        let midY = style == .tab ? rect.midY + 2 : rect.midY
        let label = text.map {
            NSAttributedString(string: $0, attributes: [
                .font: Self.labelFont,
                .foregroundColor: CapsuleGlass.primaryText(light: light),
            ])
        }
        let labelWidth = label.map { $0.size().width + 6 } ?? 0
        let startX = (rect.midX - (diameter + labelWidth) / 2).rounded()
        let circle = NSRect(x: startX, y: midY - diameter / 2, width: diameter, height: diameter)
        tint.setFill()
        NSBezierPath(ovalIn: circle).fill()
        let glyph = NSAttributedString(string: mark, attributes: [
            .font: NSFont.systemFont(ofSize: diameter * 0.62, weight: .bold),
            .foregroundColor: NSColor.white,
        ])
        let glyphSize = glyph.size()
        glyph.draw(at: NSPoint(x: circle.midX - glyphSize.width / 2,
                               y: circle.midY - glyphSize.height / 2))
        if let label {
            let size = label.size()
            label.draw(at: NSPoint(x: circle.maxX + 6, y: (midY - size.height / 2).rounded()))
        }
    }
}

/// Показывает и убирает счётчик. Свет зовёт его на тех же шагах диктовки.
@MainActor
final class CornerCounterController {
    enum Phase: Equatable {
        case hidden
        case recording
        case transcribing
        case finishing
    }

    private(set) var phase: Phase = .hidden
    private(set) var panel: CornerCounterPanel?
    private(set) var view: CornerCounterView?
    private var backdrop: NSVisualEffectView?
    private var style: CornerCounterStyle = .tab
    private var finalFrame: NSRect = .zero
    private var token = 0
    private var lastBarAt: TimeInterval = 0
    /// Уход начат без итога (hide) — ошибка, пришедшая следом, ещё
    /// показывается: так бывает при выключенной капсуле.
    private var hidingWithoutResult = false

    var isVisible: Bool { panel?.isVisible == true && phase != .hidden }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func showRecording(style: CornerCounterStyle, screen: NSScreen, light: Bool,
                       voiceColor: NSColor, language: InterfaceLanguage) {
        tearDown()
        guard style != .off else { return }
        self.style = style
        build(on: screen, light: light, voiceColor: voiceColor)
        view?.interfaceLanguage = language
        guard let panel else { return }
        phase = .recording
        // Язычок выезжает из-под края экрана, пилюля и кольцо проявляются.
        let slides = style == .tab && !reduceMotion
        var start = finalFrame
        if slides { start.origin.y -= finalFrame.height }
        panel.setFrame(start, display: false)
        panel.alphaValue = slides ? 1 : 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = CornerCounterMetrics.slideSeconds
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(finalFrame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func update(level: Float, elapsed: TimeInterval, now: TimeInterval) {
        guard phase == .recording, let view else { return }
        let value = CGFloat(max(0, min(1, level)))
        view.level = value
        view.elapsedSeconds = Int(elapsed)
        if now - lastBarAt >= 1 / CornerCounterMetrics.barsPerSecond {
            lastBarAt = now
            view.levels.append(value)
            if view.levels.count > CornerCounterMetrics.tabBars {
                view.levels.removeFirst(view.levels.count - CornerCounterMetrics.tabBars)
            }
        }
        view.needsDisplay = true
    }

    func showTranscribing() {
        guard phase == .recording, let view else { return }
        phase = .transcribing
        view.content = .transcribing
        // Голоса больше нет — счётчик мягко дышит, как и свет.
        guard !reduceMotion, let layer = view.layer else { return }
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 1
        breathe.toValue = 0.55
        breathe.duration = 0.9
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(breathe, forKey: "breathe")
    }

    /// Итог диктовки: галочка с числом слов или знак ошибки, затем уход.
    /// Ошибку счётчик обязан показать сам: при свете без капсулы больше
    /// о ней на экране не скажет никто.
    /// Возвращает, показан ли итог.
    @discardableResult
    func finish(success: Bool, wordCount: Int?) -> Bool {
        let lateFailure = !success && phase == .finishing && hidingWithoutResult
        guard phase == .recording || phase == .transcribing || lateFailure,
              let view else { return false }
        phase = .finishing
        hidingWithoutResult = false
        view.layer?.removeAnimation(forKey: "breathe")
        if lateFailure, let panel {
            token += 1
            panel.alphaValue = 1
            panel.setFrame(finalFrame, display: true)
        }
        if success, let wordCount {
            view.content = .inserted(words: wordCount)
            fadeOut(after: SD.Anim.insertedHoldSeconds)
        } else if success {
            fadeOut(after: 0)
        } else {
            view.content = .failed
            fadeOut(after: CornerCounterMetrics.failedHoldSeconds)
        }
        return true
    }

    /// Запись кончилась без итога (отмена, сон, выключили свет). Итог,
    /// который уже показан, досматривается до конца.
    func hide() {
        guard phase == .recording || phase == .transcribing else { return }
        phase = .finishing
        hidingWithoutResult = true
        view?.layer?.removeAnimation(forKey: "breathe")
        fadeOut(after: 0)
    }

    private func fadeOut(after delay: TimeInterval) {
        token += 1
        let current = token
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.token == current, let panel = self.panel else { return }
            var end = self.finalFrame
            if self.style == .tab && !self.reduceMotion { end.origin.y -= self.finalFrame.height }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = CornerCounterMetrics.fadeOutSeconds
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().setFrame(end, display: true)
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.token == current else { return }
                    self.tearDown()
                }
            })
        }
    }

    /// Окно уничтожается целиком: в покое счётчик ничего не стоит.
    func tearDown() {
        token += 1
        phase = .hidden
        hidingWithoutResult = false
        view?.layer?.removeAllAnimations()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        view = nil
        backdrop = nil
        lastBarAt = 0
    }

    private func build(on screen: NSScreen, light: Bool, voiceColor: NSColor) {
        finalFrame = CornerCounterPlacement.frame(style: style,
                                                  screenFrame: screen.frame,
                                                  visibleFrame: screen.visibleFrame)
        let panel = CornerCounterPanel(frame: finalFrame)
        let host = NSView(frame: NSRect(origin: .zero, size: finalFrame.size))
        host.wantsLayer = true
        let view = CornerCounterView(frame: host.bounds)
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        view.style = style
        view.light = light
        view.voiceColor = voiceColor
        if CapsuleGlass.isEnabled {
            let effect = NSVisualEffectView(frame: view.glassRect)
            effect.blendingMode = .behindWindow
            effect.material = .hudWindow
            effect.state = .active
            effect.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
            // Размытие «за окном» рисует WindowServer, обрезку слоя он не
            // видит — форму задаёт только маска-картинка.
            effect.maskImage = Self.mask(style: style, size: view.glassRect.size)
            host.addSubview(effect)
            backdrop = effect
            view.hasBackdrop = true
        }
        host.addSubview(view)
        panel.contentView = host
        self.panel = panel
        self.view = view
    }

    private static func mask(style: CornerCounterStyle, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            CornerCounterView.shapePath(style: style, in: rect).fill()
            return true
        }
    }
}
