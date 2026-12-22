import AppKit

// Плавающая капсула (макет 6c) — та же капсула записи, только всегда под
// рукой. Три состояния одного объекта, а не три окна:
//
//   покой (30)     — маленькая, полупрозрачная, показывает только хоткей;
//   наведение (40) — открываются действия: диктовать, история, меню;
//   запись (44)    — растёт под голос, таймер и чем кончить: клик по капсуле
//                    вставляет текст, Esc отменяет.
//
// В макете это сказано прямо: «Один и тот же объект меняет размер — не
// появляется новое окно». Поэтому переход между состояниями — анимация
// размера за 180 мс, без всплывающих уведомлений и подмены окна.
//
// Чего здесь нет: пилюли «Чат» из макета. За ней стоят режимы и голосовые
// команды из тёрна 5, то есть LLM, которого в приложении нет. Нарисованная
// кнопка, за которой ничего не происходит, — обещание, которое программа не
// сдержит.

enum FloatingCapsuleState: Equatable {
    case idle
    case hover
    case recording
}

/// Куда капсула отправляет нажатия. Действия живут в агенте: он владеет и
/// записью, и окном, и меню.
@MainActor
protocol FloatingCapsuleDelegate: AnyObject {
    func floatingCapsuleDidRequestDictation()
    func floatingCapsuleDidRequestHistory()
    func floatingCapsuleDidRequestMenu(at point: NSPoint)
}

/// Метрики трёх состояний — числом в число из макета 6c.
/// Геометрия постоянной капсулы по размеру из настроек — тому же, что у
/// капсулы у курсора. Large — макет 6c число в число (30 / 40 / 44 pt).
/// Standard и Compact в состоянии записи повторяют капсулу у курсора
/// (высота 36 / 26, волна, кегль таймера — см. RecordingHUDView), покой и
/// наведение уменьшены в той же пропорции, но шрифт не мельче 10 pt:
/// пилюля в 18 pt с подписью в 7 pt была бы верна арифметически и
/// нечитаема на деле.
///
/// До 1.9.2 размер был один: человек ставил «Compact», капсула у курсора
/// уменьшалась, а постоянная — нет, хотя это одна и та же капсула.
struct FloatingCapsuleGeometry: Equatable {
    let size: RecordingHUDSize

    init(size: RecordingHUDSize) {
        self.size = size
    }

    private func pick(_ compact: CGFloat, _ standard: CGFloat, _ large: CGFloat) -> CGFloat {
        switch size {
        case .compact: return compact
        case .standard: return standard
        case .large: return large
        }
    }

    // Запись — число в число с капсулой у курсора.
    var recordingHeight: CGFloat { size.capsuleHeight }
    var recordingWaveHeight: CGFloat { pick(12, 18, 20) }
    var recordingPadding: CGFloat { pick(10, 14, 16) }
    var recordingGap: CGFloat { pick(8, 10, 12) }
    var timerFontSize: CGFloat { pick(10, 12, 13) }
    var hintFontSize: CGFloat { pick(10, 11, 11.5) }

    // Покой. Compact упирается в 26 pt записи сверху: покой и наведение
    // обязаны остаться ниже, иначе капсула при старте записи сжималась бы.
    var idleHeight: CGFloat { pick(20, 26, 30) }
    var idleWaveHeight: CGFloat { pick(8, 11, 13) }
    var idlePadding: CGFloat { pick(9, 11, 13) }
    var idleGap: CGFloat { pick(7, 8, 9) }
    var hotkeyFontSize: CGFloat { pick(10, 10.5, 11.5) }

    // Наведение.
    var hoverHeight: CGFloat { pick(24, 34, 40) }
    var hoverWaveHeight: CGFloat { pick(10, 12, 14) }
    var hoverLeadingPadding: CGFloat { pick(10, 12, 14) }
    var hoverTrailingPadding: CGFloat { pick(6, 7, 8) }
    var hoverGap: CGFloat { pick(7, 8, 10) }
    var dictateFontSize: CGFloat { pick(10.5, 11.5, 12.5) }
    var historyFontSize: CGFloat { pick(10, 11, 12) }
    var ellipsisFontSize: CGFloat { pick(11, 12, 13) }

    func height(for state: FloatingCapsuleState) -> CGFloat {
        switch state {
        case .idle: return idleHeight
        case .hover: return hoverHeight
        case .recording: return recordingHeight
        }
    }
}

enum FloatingCapsuleMetrics {
    /// Запас вокруг капсулы внутри окна: тень рисуется своей, а не системной,
    /// иначе её радиус и смещение из макета задать нечем.
    static let shadowInset: CGFloat = 26
    /// Переход между состояниями — 180 мс из макета.
    static let transitionSeconds: TimeInterval = 0.18
    /// Ближе этого к краю экрана капсула прилипает…
    static let snapDistance: CGFloat = 48
    /// …и встаёт на таком отступе от него.
    static let snapMargin: CGFloat = 16
    /// Сдвиг мыши с зажатой кнопкой, с которого начинается перетаскивание.
    static let dragThreshold: CGFloat = 4

    /// Рука на кнопке почти всегда чуть сдвигается: меньше порога — это
    /// нажатие, а не перетаскивание.
    static func isDrag(from start: NSPoint, to point: NSPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= dragThreshold
    }

    /// Держим капсулу в пределах видимой области экрана. Упираться в край
    /// должна сама капсула, а не прозрачное поле под тень вокруг неё, —
    /// иначе она встаёт с зазором в 26 pt и выглядит криво поставленной.
    static func clampedOrigin(_ origin: NSPoint,
                              windowSize: NSSize,
                              visibleFrame: NSRect) -> NSPoint {
        let minX = visibleFrame.minX - shadowInset
        let maxX = visibleFrame.maxX - windowSize.width + shadowInset
        let minY = visibleFrame.minY - shadowInset
        let maxY = visibleFrame.maxY - windowSize.height + shadowInset
        return NSPoint(x: min(max(origin.x, minX), max(minX, maxX)),
                       y: min(max(origin.y, minY), max(minY, maxY)))
    }

    /// Угол по умолчанию — правый нижний, чуть выше полосы Дока.
    static func defaultOrigin(restSize: NSSize, visibleFrame: NSRect) -> NSPoint {
        NSPoint(x: visibleFrame.maxX - snapMargin - restSize.width + shadowInset,
                y: visibleFrame.minY + snapMargin + 40 - shadowInset)
    }

    /// Прилипание к краям: капсула, отпущенная рядом с краем, встаёт ровно
    /// вдоль него. Иначе она навсегда остаётся «почти у края».
    ///
    /// Близость к краю меряется по тому, что человек отпустил, — а тащит он
    /// всегда раскрытую капсулу. Ответ — место для неё же в покое
    /// (`restSize`): покой уже, и сам по себе он до края не доставал бы.
    static func snappedOrigin(windowFrame: NSRect, restSize: NSSize,
                              visibleFrame: NSRect) -> NSPoint {
        let capsule = windowFrame.insetBy(dx: shadowInset, dy: shadowInset)
        let origin = NSPoint(
            x: snapped(center: capsule.midX, dropped: capsule.minX...capsule.maxX,
                       rest: restSize.width - shadowInset * 2,
                       limits: visibleFrame.minX...visibleFrame.maxX) - shadowInset,
            y: snapped(center: capsule.midY, dropped: capsule.minY...capsule.maxY,
                       rest: restSize.height - shadowInset * 2,
                       limits: visibleFrame.minY...visibleFrame.maxY) - shadowInset)
        return clampedOrigin(origin, windowSize: restSize, visibleFrame: visibleFrame)
    }

    /// Начало капсулы в покое по одной оси.
    private static func snapped(center: CGFloat, dropped: ClosedRange<CGFloat>, rest: CGFloat,
                                limits: ClosedRange<CGFloat>) -> CGFloat {
        if abs(dropped.lowerBound - limits.lowerBound) < snapDistance {
            return limits.lowerBound + snapMargin
        }
        if abs(limits.upperBound - dropped.upperBound) < snapDistance {
            return limits.upperBound - snapMargin - rest
        }
        return center - rest / 2
    }

    /// Окно состояния, которое растёт из капсулы в покое с центром `center`.
    ///
    /// У края капсула растёт внутрь экрана: по центру она выходила за него
    /// на 45 pt, и «⋯» с «Историей» было не нажать. Место в покое всегда
    /// остаётся внутри раскрытой капсулы — иначе курсор на нём оказывался бы
    /// снаружи, и капсула мигала бы между состояниями.
    ///
    /// `mirrored`: у правого края капсула раскрывается влево, и под курсором
    /// вместо «Диктовать» оказывались «История» и «⋯». Поэтому там ряд
    /// зеркальный — первый клик по капсуле всегда диктовка.
    static func placement(growingFrom center: NSPoint, restSize: NSSize, size: NSSize,
                          visibleFrame: NSRect) -> (frame: NSRect, mirrored: Bool) {
        func centered(_ size: NSSize, on center: NSPoint) -> NSPoint {
            NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        }
        let rest = NSRect(origin: clampedOrigin(centered(restSize, on: center), windowSize: restSize,
                                                visibleFrame: visibleFrame),
                          size: restSize)
        let limits = visibleFrame.insetBy(dx: snapMargin, dy: snapMargin)
            .union(rest.insetBy(dx: shadowInset, dy: shadowInset))
        let origin = centered(size, on: NSPoint(x: rest.midX, y: rest.midY))
        let frame = NSRect(origin: clampedOrigin(origin, windowSize: size, visibleFrame: limits),
                           size: size)
        // Полпункта — на округление: посреди экрана ряд обычный.
        return (frame, rest.midX > frame.midX + 0.5)
    }

    /// Раскрыта капсула или в покое, если судить по курсору, а не по памяти.
    /// `hoverFrame` — окно, каким оно станет с открытыми действиями.
    static func settledState(cursor: NSPoint, hoverFrame: NSRect) -> FloatingCapsuleState {
        hoverFrame.insetBy(dx: shadowInset, dy: shadowInset).contains(cursor) ? .hover : .idle
    }
}

/// Рисованная капсула. Всё внутри — свои прямоугольники, потому что от
/// состояния меняются и высота, и набор элементов; стек-вью на такой переход
/// отвечает скачками раскладки.
final class FloatingCapsuleView: NSView {
    weak var delegate: FloatingCapsuleDelegate?

    var state: FloatingCapsuleState = .idle {
        didSet { if state != oldValue { needsDisplay = true } }
    }
    /// Подпись хоткея в покое: «⌘ ⌥» — то, что человек и нажимает.
    var hotkeyTitle = "" { didSet { needsDisplay = true } }
    var language: InterfaceLanguage = .russian { didSet { needsDisplay = true } }
    /// Уровень звука 0…1 и фаза дыхания волны — как у капсулы записи.
    var level: Float = 0 { didSet { if state == .recording { needsDisplay = true } } }
    var phase: CGFloat = 0 { didSet { if state == .recording { needsDisplay = true } } }
    var elapsedSeconds: Int = 0 { didSet { if state == .recording { needsDisplay = true } } }

    /// Ряд действий справа налево — см. `FloatingCapsuleMetrics.placement`.
    var actionsMirrored = false { didSet { if actionsMirrored != oldValue { needsDisplay = true } } }

    /// Прямоугольники действий, посчитанные при отрисовке: клик проверяется
    /// по ним же, поэтому нарисованное и нажимаемое не могут разъехаться.
    private var dictateRect: NSRect = .zero
    private var historyRect: NSRect = .zero
    private var menuRect: NSRect = .zero

    private var trackingArea: NSTrackingArea?

    // MARK: - Геометрия

    /// Ширина капсулы для состояния — считается по содержимому, как в макете
    /// («width: max-content»).
    /// Размер — из той же настройки, что у капсулы у курсора. По умолчанию
    /// Large: это макет 6c как есть, и таким его видят экспорт и тесты, пока
    /// контроллер не подставит выбранное человеком.
    var geometry = FloatingCapsuleGeometry(size: .large) {
        didSet { if geometry != oldValue { needsDisplay = true } }
    }

    private var hotkeyFont: NSFont { .systemFont(ofSize: geometry.hotkeyFontSize) }
    private var dictateFont: NSFont { .systemFont(ofSize: geometry.dictateFontSize, weight: .medium) }
    private var historyFont: NSFont { .systemFont(ofSize: geometry.historyFontSize) }
    private var ellipsisFont: NSFont { .systemFont(ofSize: geometry.ellipsisFontSize) }
    private var hintFont: NSFont { .systemFont(ofSize: geometry.hintFontSize) }
    private var timerFont: NSFont { SD.timerFont(size: geometry.timerFontSize) }

    func capsuleWidth(for state: FloatingCapsuleState) -> CGFloat {
        let g = geometry
        switch state {
        case .idle:
            let wave = waveWidth(bars: 5, height: g.idleWaveHeight)
            let text = measure(hotkeyTitle, font: hotkeyFont)
            return g.idlePadding * 2 + wave + g.idleGap + text
        case .hover:
            let wave = waveWidth(bars: 5, height: g.hoverWaveHeight)
            let dictate = measure(dictateTitle, font: dictateFont)
            let history = measure(historyTitle, font: historyFont)
            let ellipsis = measure("⋯", font: ellipsisFont)
            return g.hoverLeadingPadding + wave + g.hoverGap + dictate + g.hoverGap
                + 1 + g.hoverGap + history + g.hoverGap + ellipsis + 6 + g.hoverTrailingPadding
        case .recording:
            let wave = waveWidth(bars: 7, height: g.recordingWaveHeight)
            let timer = measure(timerText, font: timerFont)
            let hint = measure(finishHint, font: hintFont)
            return g.recordingPadding * 2 + wave + g.recordingGap + timer
                + g.recordingGap + 1 + g.recordingGap + hint
        }
    }

    func windowSize(for state: FloatingCapsuleState) -> NSSize {
        let inset = FloatingCapsuleMetrics.shadowInset * 2
        return NSSize(width: capsuleWidth(for: state) + inset,
                      height: geometry.height(for: state) + inset)
    }

    private var dictateTitle: String { localizedText("Диктовать", "Dictate", language: language) }
    private var historyTitle: String { localizedText("История", "History", language: language) }
    /// Оба выхода из записи. Раньше здесь был один Esc, и начавший мышью
    /// нажимал его — а он текст не вставляет.
    private var finishHint: String {
        localizedText("Клик — готово · Esc — отменить", "Click to finish · Esc to cancel",
                      language: language)
    }
    private var timerText: String {
        String(format: "%d:%02d", elapsedSeconds / 60, elapsedSeconds % 60)
    }

    /// CoreText отверг текст капсулы: один раз в лог, дальше — системный
    /// шрифт. Та же страховка, что у RecordingHUDView: необработанное
    /// исключение из вёрстки роняло службу посреди записи (macOS 26.3.1).
    private var textLayoutFallbackActive = false

    private func resolvedFont(_ font: NSFont) -> NSFont {
        textLayoutFallbackActive
            ? NSFont.systemFont(ofSize: font.pointSize, weight: .medium)
            : font
    }

    private func noteTextLayoutFailure(_ error: Error, font: NSFont) {
        guard !textLayoutFallbackActive else { return }
        textLayoutFallbackActive = true
        log("floating capsule text layout failed: \(error.localizedDescription); \(SD.describe(font)); switching to the system font")
        needsDisplay = true
    }

    private func measure(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        var width: CGFloat = 0
        do {
            try withObjCExceptionsAsErrors {
                width = (text as NSString).size(withAttributes: [.font: resolvedFont(font)]).width
            }
        } catch {
            noteTextLayoutFailure(error, font: font)
            width = CGFloat(text.count) * font.pointSize * 0.62
        }
        return ceil(width)
    }

    private func waveWidth(bars: Int, height: CGFloat) -> CGFloat {
        let barWidth: CGFloat = 2
        let gap: CGFloat = 2
        return CGFloat(bars) * barWidth + CGFloat(bars - 1) * gap
    }

    /// Прямоугольник самой капсулы внутри окна — окно шире на тень.
    private var capsuleRect: NSRect {
        bounds.insetBy(dx: FloatingCapsuleMetrics.shadowInset,
                       dy: FloatingCapsuleMetrics.shadowInset)
    }

    // MARK: - Отрисовка

    override func draw(_ dirtyRect: NSRect) {
        let rect = capsuleRect
        guard rect.width > 0, rect.height > 0 else { return }
        let radius = rect.height / 2

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(shadowAlpha)
        shadow.shadowBlurRadius = shadowBlur
        shadow.shadowOffset = NSSize(width: 0, height: -shadowOffset)
        shadow.set()
        backgroundColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()

        dictateRect = .zero
        historyRect = .zero
        menuRect = .zero

        switch state {
        case .idle: drawIdle(in: rect)
        case .hover: drawHover(in: rect)
        case .recording: drawRecording(in: rect)
        }
    }

    /// Фон: полупрозрачный в покое, почти плотный под действиями и записью.
    private var backgroundColor: NSColor {
        switch state {
        case .idle: return NSColor(hex: 0x1C1B19, alpha: 0.5)
        case .hover: return NSColor(hex: 0x1C1B19, alpha: 0.94)
        case .recording: return NSColor(hex: 0x1C1B19, alpha: 0.96)
        }
    }

    private var shadowAlpha: CGFloat {
        switch state {
        case .idle: return 0.16
        case .hover: return 0.26
        case .recording: return 0.30
        }
    }

    private var shadowBlur: CGFloat {
        switch state {
        case .idle: return 18
        case .hover: return 30
        case .recording: return 34
        }
    }

    private var shadowOffset: CGFloat {
        switch state {
        case .idle: return 6
        case .hover: return 12
        case .recording: return 14
        }
    }

    private func drawIdle(in rect: NSRect) {
        let g = geometry
        var x = rect.minX + g.idlePadding
        x += drawWave(at: x, in: rect, bars: 5, height: g.idleWaveHeight,
                      color: NSColor(hex: 0xF2F1EE, alpha: 0.55), live: false)
        x += g.idleGap
        draw(hotkeyTitle, at: x, in: rect,
             font: hotkeyFont,
             color: NSColor(hex: 0xF2F1EE, alpha: 0.75))
    }

    /// Ряд действий. Зеркальный отсчитывается от правого края: он у капсулы
    /// неподвижен, и «Диктовать» стоит под курсором, пока она раскрывается.
    private func drawHover(in rect: NSRect) {
        let g = geometry
        let dictateWidth = waveWidth(bars: 5, height: g.hoverWaveHeight) + g.hoverGap
            + measure(dictateTitle, font: dictateFont)
        let historyWidth = measure(historyTitle, font: historyFont)
        let ellipsisWidth = measure("⋯", font: ellipsisFont)

        let dictateX, dividerX, historyX, ellipsisX: CGFloat
        if actionsMirrored {
            dictateX = rect.maxX - g.hoverLeadingPadding - dictateWidth
            dividerX = dictateX - g.hoverGap - 1
            historyX = dividerX - g.hoverGap - historyWidth
            ellipsisX = historyX - g.hoverGap - ellipsisWidth
        } else {
            dictateX = rect.minX + g.hoverLeadingPadding
            dividerX = dictateX + dictateWidth + g.hoverGap
            historyX = dividerX + 1 + g.hoverGap
            ellipsisX = historyX + historyWidth + g.hoverGap
        }

        let waveEnd = dictateX + drawWave(at: dictateX, in: rect, bars: 5, height: g.hoverWaveHeight,
                                          color: SD.C.voiceDark, live: false)
        draw(dictateTitle, at: waveEnd + g.hoverGap, in: rect, font: dictateFont,
             color: NSColor(hex: 0xF2F1EE))
        drawDivider(at: dividerX, in: rect)
        draw(historyTitle, at: historyX, in: rect, font: historyFont,
             color: NSColor(hex: 0xA3A09A))
        draw("⋯", at: ellipsisX, in: rect, font: ellipsisFont, color: NSColor(hex: 0xA3A09A))

        // «Диктовать» — от своего края капсулы до разделителя.
        dictateRect = actionsMirrored
            ? NSRect(x: dividerX + 1, y: rect.minY, width: rect.maxX - dividerX - 1, height: rect.height)
            : NSRect(x: rect.minX, y: rect.minY, width: dividerX - rect.minX, height: rect.height)
        historyRect = NSRect(x: historyX - g.hoverGap / 2, y: rect.minY,
                             width: historyWidth + g.hoverGap, height: rect.height)
        // «⋯» узкая: лишние 6 pt — к своему краю капсулы.
        menuRect = NSRect(x: ellipsisX - g.hoverGap / 2 - (actionsMirrored ? 6 : 0), y: rect.minY,
                          width: ellipsisWidth + g.hoverGap + 6, height: rect.height)
    }

    private func drawRecording(in rect: NSRect) {
        let g = geometry
        var x = rect.minX + g.recordingPadding
        x += drawWave(at: x, in: rect, bars: 7, height: g.recordingWaveHeight,
                      color: SD.C.voiceDark, live: true)
        x += g.recordingGap
        x += draw(timerText, at: x, in: rect, font: timerFont,
                  color: NSColor(hex: 0xF2F1EE))
        x += g.recordingGap
        drawDivider(at: x, in: rect)
        x += 1 + g.recordingGap
        draw(finishHint, at: x, in: rect, font: hintFont,
             color: NSColor(hex: 0xA3A09A))
    }

    @discardableResult
    private func draw(_ text: String, at x: CGFloat, in rect: NSRect,
                      font: NSFont, color: NSColor) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let attributes: [NSAttributedString.Key: Any] = [.font: resolvedFont(font),
                                                         .foregroundColor: color]
        var width: CGFloat = 0
        do {
            try withObjCExceptionsAsErrors {
                let size = (text as NSString).size(withAttributes: attributes)
                let origin = NSPoint(x: x, y: rect.midY - size.height / 2)
                (text as NSString).draw(at: origin, withAttributes: attributes)
                width = size.width
            }
        } catch {
            noteTextLayoutFailure(error, font: font)
            width = CGFloat(text.count) * font.pointSize * 0.62
        }
        return ceil(width)
    }

    private func drawDivider(at x: CGFloat, in rect: NSRect) {
        NSColor(hex: 0xFFFFFF, alpha: 0.16).setFill()
        NSBezierPath(rect: NSRect(x: x, y: rect.midY - 8, width: 1, height: 16)).fill()
    }

    /// Волна. В покое и под действиями — застывший глиф, при записи дышит по
    /// уровню звука: та же волна, что в капсуле записи, чтобы человек узнавал
    /// один и тот же объект.
    @discardableResult
    private func drawWave(at x: CGFloat, in rect: NSRect, bars: Int,
                          height: CGFloat, color: NSColor, live: Bool) -> CGFloat {
        let barWidth: CGFloat = 2
        let gap: CGFloat = 2
        color.setFill()
        for index in 0..<bars {
            let ratio: CGFloat
            if live {
                let wave = sin(phase * 2 + CGFloat(index) * 0.9)
                let loudness = CGFloat(max(0, min(1, level)))
                ratio = 0.28 + 0.72 * loudness * (0.55 + 0.45 * (wave + 1) / 2)
            } else {
                // Застывший глиф: средний столбик выше, края ниже — тот же
                // рисунок, что у иконки в строке меню.
                let distance = abs(CGFloat(index) - CGFloat(bars - 1) / 2)
                ratio = max(0.3, 1 - distance * 0.3)
            }
            let barHeight = max(2, height * ratio)
            let barRect = NSRect(x: x + CGFloat(index) * (barWidth + gap),
                                 y: rect.midY - barHeight / 2,
                                 width: barWidth, height: barHeight)
            NSBezierPath(roundedRect: barRect, xRadius: 1, yRadius: 1).fill()
        }
        return waveWidth(bars: bars, height: height)
    }

    // MARK: - Мышь

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // Следим только за самой капсулой: окно шире на тень, и наведение на
        // пустой угол не должно раскрывать действия.
        let area = NSTrackingArea(rect: capsuleRect,
                                  options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    var onHoverChange: ((Bool) -> Void)?
    var onDragStarted: (() -> Void)?
    var onDragMoved: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onAction: ((FloatingCapsuleAction) -> Void)?

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }

    /// Где курсор на экране. Не `locationInWindow`: окно под неподвижной
    /// мышью само едет, пока капсула раскрывается, и клик в эти 180 мс
    /// выглядел перетаскиванием. Подменяется в самотесте.
    var cursorOnScreen: () -> NSPoint = { NSEvent.mouseLocation }
    /// Где нажали — в координатах экрана.
    private var pressedAt: NSPoint?
    /// За какое место окна держат капсулу; есть только во время перетаскивания.
    private var grabOffset: NSPoint?

    override func mouseDown(with event: NSEvent) {
        pressedAt = cursorOnScreen()
        grabOffset = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt, let window else { return }
        let cursor = cursorOnScreen()
        if grabOffset == nil {
            // Порог — только для начала: дальше капсула идёт за мышью и
            // назад, к точке, где её взяли.
            guard FloatingCapsuleMetrics.isDrag(from: pressedAt, to: cursor) else { return }
            onDragStarted?()
            // За что держат, известно только теперь: начало перетаскивания
            // доигрывает анимацию, и окно уже не там, где его нажали.
            grabOffset = NSPoint(x: pressedAt.x - window.frame.minX,
                                 y: pressedAt.y - window.frame.minY)
        }
        guard let grabOffset else { return }
        // Тащим за любую точку капсулы: положение окна = где сейчас курсор
        // минус то, за какое место его взяли.
        window.setFrameOrigin(NSPoint(x: cursor.x - grabOffset.x, y: cursor.y - grabOffset.y))
        onDragMoved?()
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressedAt = nil
            grabOffset = nil
        }
        if grabOffset != nil {
            onDragEnded?()
            return
        }
        // Второй щелчок двойного — не команда: по «Диктовать» он тут же
        // закончил бы запись, которую начал первый.
        guard event.clickCount <= 1 else { return }
        // Нажатие без перетаскивания — это нажатие.
        if let action = action(at: convert(event.locationInWindow, from: nil)) {
            onAction?(action)
        }
    }

    override func resetCursorRects() {
        discardCursorRects()
        guard state == .hover else { return }
        for rect in [dictateRect, historyRect, menuRect] where !rect.isEmpty {
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    /// Клик в прозрачный угол окна не должен ни таскать капсулу, ни нажимать:
    /// для системы этого места как будто нет.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let radius = capsuleRect.height / 2
        let path = NSBezierPath(roundedRect: capsuleRect, xRadius: radius, yRadius: radius)
        return path.contains(local) ? self : nil
    }

    func action(at point: NSPoint) -> FloatingCapsuleAction? {
        // Во время записи вся капсула — одна кнопка «Готово».
        if state == .recording { return capsuleRect.contains(point) ? .dictate : nil }
        guard state == .hover else { return nil }
        if menuRect.contains(point) { return .menu }
        if historyRect.contains(point) { return .history }
        if dictateRect.contains(point) { return .dictate }
        return nil
    }
}

enum FloatingCapsuleAction {
    case dictate
    case history
    case menu
}

/// Рендер трёх состояний капсулы. Живьём два из них видно только под мышью
/// и во время диктовки, а сверять с макетом надо все.
@MainActor
func exportFloatingCapsulePreviews(to directory: URL,
                                   language: InterfaceLanguage = .russian,
                                   size: RecordingHUDSize = .large) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let states: [(String, FloatingCapsuleState, mirrored: Bool)] = [
        ("1-idle", .idle, false), ("2-hover", .hover, false),
        ("2-hover-right-edge", .hover, true), ("3-recording", .recording, false),
    ]
    var exported = 0
    for (name, state, mirrored) in states {
        let view = FloatingCapsuleView(frame: .zero)
        view.language = language
        view.geometry = FloatingCapsuleGeometry(size: size)
        view.hotkeyTitle = language == .english ? "⌘ ⌥" : "⌘ ⌥"
        view.state = state
        view.actionsMirrored = mirrored
        view.level = 0.72
        view.phase = 1.1
        view.elapsedSeconds = 14
        view.frame = NSRect(origin: .zero, size: view.windowSize(for: state))

        // Капсула прозрачная и тёмная: на прозрачном фоне её не разглядеть,
        // поэтому подкладываем светлую бумагу — как окно под ней.
        let host = PaperBackgroundView(frame: view.frame)
        host.fill = SD.C.paper
        host.addSubview(view)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { continue }
        // Large — имена как прежде: на них ссылаются документация и гифка.
        let prefix = size == .large ? "capsule-" : "capsule-\(size.rawValue)-"
        try png.write(to: directory.appendingPathComponent("\(prefix)\(name).png"))
        exported += 1
    }
    print("FLOATING_CAPSULE_PREVIEW exported \(exported) files to \(directory.path)")
}
