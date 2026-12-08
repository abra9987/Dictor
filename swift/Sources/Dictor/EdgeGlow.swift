import AppKit
import QuartzCore

// MARK: - Свет по краям экрана
//
// Второй индикатор записи вместо капсулы или вместе с ней: эмаль
// переливается по кромке экрана и дышит голосом (холст «Dictor — эмаль по
// краям и стекло», доска Edge). Рецепт из макета: девять мягких пятен идут по
// периметру двумя группами навстречу, разнесены поровну — иначе на краю
// провалы; маска оставляет тонкую яркую кромку и короткий свет внутрь.
//
// Окно никогда не становится активным и не ловит мышь: человек диктует в
// чужое окно, и свет не имеет права отнять у него фокус.

enum EdgeGlowPalette: String, CaseIterable {
    case enamel
    case pearl
    case sunset

    var colors: [UInt32] {
        switch self {
        case .enamel: return [0xFF6B47, 0xFFB066, 0x5CD08A, 0xFF5A36, 0xFFC2A6]
        case .pearl: return [0xF4B8D0, 0xB9D3FF, 0xBFF0DD, 0xDCC6FF, 0xFFD9B3]
        case .sunset: return [0xFF7A45, 0xFF4FA3, 0x8F5CFF, 0x3FA2FF, 0xFFB547]
        }
    }

    /// Сплошная подложка под пятнами. Пастельный перламутр без неё местами
    /// пропадал с кромки совсем (замечание владельца к макету).
    var rimFloorAlpha: CGFloat {
        self == .pearl ? 0.35 : 0.18
    }
}

enum EdgeGlowMetrics {
    static let cornerRadius: CGFloat = 12
    /// Глубина света внутрь экрана: в тишине и на полном голосе.
    static let washDepth: (quiet: CGFloat, loud: CGFloat) = (24, 58)
    /// Толщина яркой кромки.
    static let rimDepth: (quiet: CGFloat, loud: CGFloat) = (2.5, 4.5)
    /// Сколько кадров в секунду просим у Core Animation. 30 вместо 120:
    /// пятна идут медленно (круг за 41–57 с), а WindowServer платит за кадр.
    static let framesPerSecond: Float = 30
    static let fadeInSeconds: CFTimeInterval = 0.35
    static let fadeOutSeconds: CFTimeInterval = 0.5

    /// Пятна: размер, период круга, сдвиг по кругу (доля), направление, цвет.
    struct Blob {
        let size: CGFloat
        let period: CFTimeInterval
        let offset: Double
        let reversed: Bool
        let colorIndex: Int
    }

    static let blobs: [Blob] = {
        var result: [Blob] = []
        for i in 0..<5 {
            result.append(Blob(size: 760, period: 41, offset: Double(i) / 5,
                               reversed: false, colorIndex: i))
        }
        for i in 0..<4 {
            result.append(Blob(size: 640, period: 57, offset: (Double(i) + 0.5) / 4,
                               reversed: true, colorIndex: (i * 2 + 1) % 5))
        }
        return result
    }()
}

/// Окно, которое физически не может стать ключевым или главным.
final class EdgeGlowPanel: NSPanel {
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

/// Слой света на весь экран. Пятна двигает Core Animation сама, без таймера
/// приложения; громкость меняет только глубину маски и яркость.
final class EdgeGlowLayer: CALayer {
    private let wash = CALayer()
    private let rim = CALayer()
    private let rimFloor = CALayer()
    private var washSides: [CAGradientLayer] = []
    private var rimSides: [CAGradientLayer] = []
    private(set) var level: CGFloat = 0

    override init() {
        super.init()
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func build(size: CGSize, palette: EdgeGlowPalette, animated: Bool) {
        sublayers?.forEach { $0.removeFromSuperlayer() }
        frame = CGRect(origin: .zero, size: size)
        let washMask = CALayer()
        let rimMask = CALayer()
        for (band, mask) in [(wash, washMask), (rim, rimMask)] {
            band.sublayers?.forEach { $0.removeFromSuperlayer() }
            band.frame = bounds
            mask.frame = bounds
            band.mask = mask
            addSublayer(band)
        }
        washSides = Self.makeSides(in: washMask)
        rimSides = Self.makeSides(in: rimMask)

        // Сплошная тонкая кромка под пятнами — первым слоем полосы.
        rimFloor.frame = bounds
        rimFloor.backgroundColor = Self.color(palette.colors[0], palette.rimFloorAlpha)
        rim.addSublayer(rimFloor)

        let radius = EdgeGlowMetrics.cornerRadius
        let forward = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius,
                             transform: nil)
        var mirror = CGAffineTransform(translationX: bounds.width, y: 0).scaledBy(x: -1, y: 1)
        let backward = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius,
                              transform: &mirror)
        let perimeter = 2 * (bounds.width + bounds.height)

        for band in [wash, rim] {
            for blob in EdgeGlowMetrics.blobs {
                let spot = CAGradientLayer()
                spot.type = .radial
                let rgb = palette.colors[blob.colorIndex % palette.colors.count]
                spot.colors = [Self.color(rgb, 1), Self.color(rgb, 0)]
                spot.startPoint = CGPoint(x: 0.5, y: 0.5)
                spot.endPoint = CGPoint(x: 1, y: 1)
                spot.bounds = CGRect(x: 0, y: 0, width: blob.size, height: blob.size)
                let path = blob.reversed ? backward : forward
                if animated {
                    let along = CAKeyframeAnimation(keyPath: "position")
                    along.path = path
                    along.duration = blob.period
                    along.calculationMode = .paced
                    along.repeatCount = .infinity
                    along.timeOffset = blob.period * blob.offset
                    along.preferredFrameRateRange = CAFrameRateRange(
                        minimum: 10,
                        maximum: EdgeGlowMetrics.framesPerSecond,
                        preferred: EdgeGlowMetrics.framesPerSecond)
                    spot.add(along, forKey: "along")
                } else {
                    // «Уменьшить движение»: пятна стоят там же, где были бы
                    // в начале круга, — свет есть, движения нет.
                    spot.position = Self.point(on: bounds,
                                               distance: perimeter * CGFloat(blob.offset),
                                               reversed: blob.reversed)
                }
                band.addSublayer(spot)
            }
        }
        setLevel(0.3)
    }

    func setLevel(_ value: CGFloat) {
        let lvl = min(max(value, 0), 1)
        level = lvl
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let washDepth = EdgeGlowMetrics.washDepth.quiet
            + (EdgeGlowMetrics.washDepth.loud - EdgeGlowMetrics.washDepth.quiet) * lvl
        let rimDepth = EdgeGlowMetrics.rimDepth.quiet
            + (EdgeGlowMetrics.rimDepth.loud - EdgeGlowMetrics.rimDepth.quiet) * lvl
        for (index, side) in washSides.enumerated() {
            let span = index < 2 ? bounds.width : bounds.height
            guard span > 0 else { continue }
            side.colors = [Self.mask(1), Self.mask(0.55), Self.mask(0.16), Self.mask(0)]
            side.locations = [0, washDepth * 0.22 / span, washDepth * 0.6 / span, washDepth / span]
                .map { NSNumber(value: Double($0)) }
        }
        for (index, side) in rimSides.enumerated() {
            let span = index < 2 ? bounds.width : bounds.height
            guard span > 0 else { continue }
            side.colors = [Self.mask(1), Self.mask(1), Self.mask(0)]
            side.locations = [0, rimDepth / span, (rimDepth + 2) / span]
                .map { NSNumber(value: Double($0)) }
        }
        wash.opacity = Float(0.6 + 0.4 * lvl)
        CATransaction.commit()
    }

    /// Четыре градиента маски: слева, справа, снизу, сверху. Вместе дают
    /// рамку, которая ярче всего у самого края и гаснет внутрь.
    private static func makeSides(in host: CALayer) -> [CAGradientLayer] {
        let directions: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)),
            (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)),
            (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)),
            (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)),
        ]
        return directions.map { start, end in
            let side = CAGradientLayer()
            side.frame = host.bounds
            side.startPoint = start
            side.endPoint = end
            host.addSublayer(side)
            return side
        }
    }

    static func point(on rect: CGRect, distance: CGFloat, reversed: Bool) -> CGPoint {
        let perimeter = 2 * (rect.width + rect.height)
        guard perimeter > 0 else { return .zero }
        var d = distance.truncatingRemainder(dividingBy: perimeter)
        if d < 0 { d += perimeter }
        let p: CGPoint
        if d < rect.width {
            p = CGPoint(x: rect.minX + d, y: rect.minY)
        } else if d < rect.width + rect.height {
            p = CGPoint(x: rect.maxX, y: rect.minY + d - rect.width)
        } else if d < 2 * rect.width + rect.height {
            p = CGPoint(x: rect.maxX - (d - rect.width - rect.height), y: rect.maxY)
        } else {
            p = CGPoint(x: rect.minX, y: rect.maxY - (d - 2 * rect.width - rect.height))
        }
        return reversed ? CGPoint(x: rect.maxX - (p.x - rect.minX), y: p.y) : p
    }

    private static func mask(_ alpha: CGFloat) -> CGColor {
        CGColor(gray: 0, alpha: alpha)
    }

    static func color(_ rgb: UInt32, _ alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: alpha)
    }
}

/// Показывает и убирает свет. В покое окна нет вовсе: ни слоёв, ни анимаций.
@MainActor
final class EdgeGlowController {
    enum Phase: Equatable {
        case hidden
        case recording
        case transcribing
        case finishing
    }

    private(set) var phase: Phase = .hidden
    private(set) var panel: EdgeGlowPanel?
    private var glow: EdgeGlowLayer?
    private var hideToken = 0

    var isVisible: Bool { panel?.isVisible == true && phase != .hidden }

    /// Экран, где сейчас человек: тот, на котором стоит курсор мыши.
    private static func currentScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
    }

    func show(phase newPhase: Phase, palette: EdgeGlowPalette) {
        guard newPhase == .recording || newPhase == .transcribing else { return }
        hideToken += 1
        let wasHidden = !isVisible
        if wasHidden {
            guard let screen = Self.currentScreen() else { return }
            build(on: screen, palette: palette)
        }
        guard let glow, let panel else { return }
        phase = newPhase
        glow.removeAnimation(forKey: "breathe")
        glow.removeAnimation(forKey: "fade")
        glow.opacity = 1
        if wasHidden {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = EdgeGlowMetrics.fadeInSeconds
            glow.add(fade, forKey: "fade")
        }
        if newPhase == .transcribing {
            // Голоса больше нет — свет мягко дышит, пока идёт распознавание.
            glow.setLevel(0.25)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let breathe = CABasicAnimation(keyPath: "opacity")
                breathe.fromValue = 1
                breathe.toValue = 0.55
                breathe.duration = 0.9
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                glow.add(breathe, forKey: "breathe")
            }
        }
        panel.orderFrontRegardless()
    }

    func update(level: Float) {
        guard phase == .recording, let glow else { return }
        glow.setLevel(CGFloat(level))
    }

    /// Конец диктовки. Успех — короткая вспышка и затухание; ошибка — просто
    /// затухание (о ней говорит капсула).
    func finish(success: Bool) {
        guard phase != .hidden, phase != .finishing, let glow else { return }
        phase = .finishing
        glow.removeAnimation(forKey: "breathe")
        if success {
            glow.setLevel(1)
        }
        fadeOutAndTearDown(after: success ? 0.25 : 0)
    }

    func hide() {
        guard phase != .hidden else { return }
        phase = .finishing
        glow?.removeAnimation(forKey: "breathe")
        fadeOutAndTearDown(after: 0)
    }

    private func fadeOutAndTearDown(after delay: TimeInterval) {
        hideToken += 1
        let token = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.hideToken == token, let glow = self.glow else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = glow.presentation()?.opacity ?? glow.opacity
            fade.toValue = 0
            fade.duration = EdgeGlowMetrics.fadeOutSeconds
            glow.opacity = 0
            glow.add(fade, forKey: "fade")
            DispatchQueue.main.asyncAfter(deadline: .now() + EdgeGlowMetrics.fadeOutSeconds) {
                [weak self] in
                guard let self, self.hideToken == token else { return }
                self.tearDown()
            }
        }
    }

    /// Окно и слои уничтожаются целиком: в покое свет ничего не стоит.
    func tearDown() {
        hideToken += 1
        phase = .hidden
        glow?.removeAllAnimations()
        glow?.removeFromSuperlayer()
        glow = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func build(on screen: NSScreen, palette: EdgeGlowPalette) {
        tearDown()
        let frame = screen.frame
        let panel = EdgeGlowPanel(frame: frame)
        let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        let glow = EdgeGlowLayer()
        glow.contentsScale = screen.backingScaleFactor
        glow.build(size: frame.size,
                   palette: palette,
                   animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        host.layer?.addSublayer(glow)
        panel.contentView = host
        self.panel = panel
        self.glow = glow
    }
}
