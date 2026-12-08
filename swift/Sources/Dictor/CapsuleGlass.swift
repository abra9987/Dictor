import AppKit

// MARK: - Стекло капсулы записи
//
// Капсула рисуется сама (RecordingHUDView, NSBezierPath), а размыть то, что
// лежит под окном, умеет только WindowServer — через NSVisualEffectView.
// Поэтому под капсулой лежит подложка-размытие, у которой маска каждый кадр
// повторяет форму капсулы: и при появлении (масштаб 0.85→1), и при смене
// ширины. Поверх размытия капсула кладёт полупрозрачную заливку и блик по
// кромке — это и есть «стекло». Системное стекло macOS 26 не используем:
// на 14–15 его нет, а ветку, которую нельзя проверить, выпускать нельзя.
//
// «Уменьшить прозрачность» возвращает прежнюю плотную заливку: размытие
// система в этом режиме и сама делает непрозрачным, а текст должен читаться.

enum CapsuleGlass {
    /// Стекло включено, если человек не просил убрать прозрачность.
    static var isEnabled: Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// Плотность заливки поверх размытия. Ниже — сквозь капсулу читается
    /// чужой текст и спорит с таймером; выше — стекла не видно.
    static func fillAlpha(solidAlpha: CGFloat, light: Bool, hasBackdrop: Bool) -> CGFloat {
        guard hasBackdrop, isEnabled else { return solidAlpha }
        return light ? 0.62 : 0.58
    }

    static func primaryText(light: Bool) -> NSColor {
        light ? NSColor(hex: 0x1C1B19) : SD.C.capsuleText
    }

    static func secondaryText(light: Bool) -> NSColor {
        light ? NSColor(hex: 0x6E6B66) : SD.C.capsuleSecondaryText
    }

    static func divider(light: Bool) -> NSColor {
        light ? NSColor.black.withAlphaComponent(0.14) : SD.C.capsuleDivider
    }

    /// Кромка стекла: свет сверху, тень снизу. Одна ровная линия делала
    /// капсулу плоской наклейкой, у стекла край ловит свет неравномерно.
    static func drawRim(_ path: NSBezierPath, in rect: NSRect, light: Bool, alpha: CGFloat,
                        flipped: Bool) {
        guard alpha > 0.001, let context = NSGraphicsContext.current?.cgContext else { return }
        let top = light
            ? NSColor.white.withAlphaComponent(0.9 * alpha)
            : NSColor.white.withAlphaComponent(0.28 * alpha)
        let bottom = light
            ? NSColor.black.withAlphaComponent(0.14 * alpha)
            : NSColor.white.withAlphaComponent(0.06 * alpha)
        guard let gradient = NSGradient(starting: top, ending: bottom) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(path.cgPath)
        context.setLineWidth(1)
        context.replacePathWithStrokedPath()
        context.clip()
        gradient.draw(in: rect, angle: flipped ? 90 : -90)
    }
}

/// Подложка-размытие под капсулой. Размытие «за окном» рисует WindowServer,
/// и маску слоя он не видит, поэтому форма задаётся так, как велит AppKit:
/// рамкой вида по капсуле и `maskImage` — растягиваемой пилюлей.
final class CapsuleGlassBackdrop: NSVisualEffectView {
    private var maskRadius: CGFloat = -1

    init(blending: NSVisualEffectView.BlendingMode) {
        super.init(frame: .zero)
        blendingMode = blending
        material = .hudWindow
        state = .active
        isEmphasized = false
        alphaValue = 0
    }

    required init?(coder: NSCoder) { nil }

    /// `rect` — в координатах капсулы. Капсула центрирована по вертикали,
    /// поэтому перевёрнутая и обычная система координат дают ту же рамку.
    func apply(rect: NSRect, cornerRadius: CGFloat, alpha: CGFloat, light: Bool) {
        let wanted = NSAppearance(named: light ? .aqua : .darkAqua)
        if appearance?.name != wanted?.name { appearance = wanted }
        let radius = (min(cornerRadius, rect.height / 2, rect.width / 2) * 2).rounded() / 2
        if radius != maskRadius {
            maskRadius = radius
            maskImage = Self.pill(radius: max(radius, 1))
        }
        let shown = CapsuleGlass.isEnabled && alpha > 0.001 && rect.width > 1
        let target = shown ? rect.integral : .zero
        if frame != target { frame = target }
        let wantedAlpha = shown ? alpha : 0
        if abs(alphaValue - wantedAlpha) > 0.001 { alphaValue = wantedAlpha }
    }

    private static func pill(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Капсула записи вместе со своей подложкой — одно и то же в окне HUD и в
/// превью настроек, чтобы превью не врало про стекло.
final class GlassCapsuleHost: NSView {
    let backdrop: CapsuleGlassBackdrop
    let hud: RecordingHUDView

    init(frame: NSRect, blending: NSVisualEffectView.BlendingMode) {
        backdrop = CapsuleGlassBackdrop(blending: blending)
        hud = RecordingHUDView(frame: NSRect(origin: .zero, size: frame.size))
        super.init(frame: frame)
        // Рамку подложки задаёт капсула при каждой отрисовке.
        addSubview(backdrop)
        hud.frame = bounds
        hud.autoresizingMask = [.width, .height]
        addSubview(hud)
        hud.glassBackdrop = backdrop
    }

    required init?(coder: NSCoder) { nil }
}

// MARK: - Стекло поповера меню-бара

/// Фон панели меню-бара: размытие того, что под окном, и поверх — бумага
/// Dictor с прозрачностью. Без стекла (Reduce Transparency) бумага плотная,
/// как была. Скругление 16: у системных поповеров macOS 15 оно крупнее
/// прежних 12, а контент панели отступает от края на 16 — углы его не режут.
final class GlassPanelBackground: NSView {
    static let cornerRadius: CGFloat = 16

    private let effect = NSVisualEffectView()
    private let paper = PaperBackgroundView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        effect.blendingMode = .behindWindow
        effect.material = .popover
        effect.state = .active
        // Маска-картинка, а не только скругление слоя: размытие «за окном»
        // рисует WindowServer, и обрезку слоя он не видит — углы вылезали бы.
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        paper.cornerRadius = Self.cornerRadius
        paper.fill = Self.paperFill()
        for view in [effect, paper] as [NSView] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        effect.isHidden = !CapsuleGlass.isEnabled
    }

    required init?(coder: NSCoder) { nil }

    static func paperFill() -> NSColor {
        guard CapsuleGlass.isEnabled else { return SD.C.popoverPaper }
        return NSColor(name: nil) { appearance in
            appearance.isDark
                ? NSColor(hex: 0x262523, alpha: 0.72)
                : NSColor(hex: 0xF8F7F4, alpha: 0.74)
        }
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
