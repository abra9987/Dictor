import AppKit
import QuartzCore

/// Кнопка-таб окна настроек. Активная — пилюля rgba(0,0,0,.08) /
/// rgba(255,255,255,.1), текст ink 600; неактивная — graphite 400.
/// Restyle на смене темы, иначе слой остаётся с цветом старой appearance.
final class SDTabButton: SDChoiceButton {
    var isActiveTab = false {
        didSet {
            isChosen = isActiveTab
            restyle()
        }
    }

    /// Активная вкладка приподнята над полосой: белая карточка с мягкой
    /// тенью (в тёмной теме — светлее фона полосы). Прежняя заливка
    /// «чуть темнее фона» читалась как нажатая, а не как выбранная.
    static let activeFill = NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(hex: 0x403D39)
            : NSColor.white
    }

    func restyle() {
        wantsLayer = true
        ringRadius = 7
        layer?.cornerRadius = 7
        font = .systemFont(ofSize: 12.5, weight: isActiveTab ? .semibold : .medium)
        if isActiveTab {
            layer?.backgroundColor = resolvedCGColor(SDTabButton.activeFill)
            contentTintColor = SD.C.ink
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = effectiveAppearance.isDark ? 0.28 : 0.10
            layer?.shadowOffset = CGSize(width: 0, height: -1)
            layer?.shadowRadius = 1.5
        } else {
            layer?.backgroundColor = .clear
            contentTintColor = SD.C.graphite
            layer?.shadowOpacity = 0
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
}

/// Заливная коралловая кнопка действия (primary в языке дизайна).
final class SDSolidButton: SDRingButton {
    override var isEnabled: Bool {
        didSet { restyle() }
    }

    /// Красимся при создании, а не только при смене темы. Раньше `restyle()`
    /// звали лишь из `viewDidChangeEffectiveAppearance`, и только что созданная
    /// кнопка до первой смены темы выглядела системной — то есть не такой, как
    /// в макете.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        restyle()
    }

    required init?(coder: NSCoder) { nil }

    func restyle() {
        wantsLayer = true
        layer?.cornerRadius = 8
        font = .systemFont(ofSize: 12, weight: .semibold)
        layer?.backgroundColor = resolvedCGColor(SD.C.voice)
        contentTintColor = SD.C.onVoice
        alphaValue = isEnabled ? 1 : 0.4
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
}

/// Однопиксельная линия цвета hairline (граница под табами).
final class SDHairlineView: NSView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        SD.C.hairline.setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - Коралловый тумблер 36×22 (как в макете)

final class SDToggle: SDPressControl, SDRowLabelled {
    /// Программная установка (вкладка собирается заново, Settings вернул
    /// своё значение) рисует новое положение сразу: плавный ход нужен
    /// только руке человека, а не каждой перестройке окна.
    var isOn = false {
        didSet {
            guard oldValue != isOn else { return }
            if !settingFromClick {
                stopKnobAnimation()
                knobProgress = isOn ? 1 : 0
            }
            needsDisplay = true
        }
    }
    var onToggle: ((Bool) -> Void)?

    /// Положение ручки: 0 — выключен, 1 — включён. Отдельно от isOn, потому
    /// что во время хода ручка между положениями, а значение уже новое.
    private(set) var knobProgress: CGFloat = 0
    private var settingFromClick = false
    private var knobTimer: Timer?
    private var knobFrom: CGFloat = 0
    private var knobStartedAt: CFTimeInterval = 0
    /// Как у системного NSSwitch: короче — снова «щелчок», длиннее — тумблер
    /// не успевает за быстрыми кликами.
    static let knobDuration: CFTimeInterval = 0.18
    /// Сколько ручек сейчас в пути. Фоновая пересборка окна (таймер 0,75 с
    /// ловит изменённую настройку) ждёт, пока он не обнулится, — иначе она
    /// подменяла тумблер на полпути, и ход превращался обратно в щелчок.
    private(set) static var movingKnobs = 0

    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        let track = NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11)
        // Макет: off-трек rgba(0,0,0,.14) / rgba(255,255,255,.16). Цвет
        // включённого ложится поверх с прозрачностью хода — трек «наливается»
        // вместе с движением ручки, а не перескакивает.
        (dark ? NSColor.white.withAlphaComponent(0.16)
              : NSColor.black.withAlphaComponent(0.14)).setFill()
        track.fill()
        if knobProgress > 0 {
            SD.C.voice.withAlphaComponent(knobProgress).setFill()
            track.fill()
        }
        let offX = bounds.minX + 2
        let onX = bounds.maxX - 20
        let knob = NSRect(x: offX + (onX - offX) * knobProgress, y: bounds.minY + 2,
                          width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.3 : 0.2)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: knob).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
    }

    required init?(coder: NSCoder) { nil }

    override var focusRingRadius: CGFloat { 11 }

    override func accessibilityValue() -> Any? { NSNumber(value: isOn) }

    override func press() -> Bool {
        // Блёклый тумблер обязан быть и мёртвым: поповер выключает его на
        // время установки обновления (isEnabled = false, alpha 0.45), а
        // NSControl сам за этим не следит.
        guard isEnabled else { return false }
        settingFromClick = true
        isOn.toggle()
        settingFromClick = false
        animateKnob()
        NSAccessibility.post(element: self, notification: .valueChanged)
        onToggle?(isOn)
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { finishKnob() }
    }

    /// Ход ручки — таймером на 60 Гц и только пока он идёт: 0,18 с работы
    /// на клик, в покое тумблер ничего не тикает. «Уменьшить движение» и
    /// офскрин-рендер (нет окна — некому показывать кадры) получают новое
    /// положение сразу.
    private func animateKnob() {
        stopKnobAnimation()
        guard window != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishKnob()
            return
        }
        knobFrom = knobProgress
        knobStartedAt = CACurrentMediaTime()
        // Сильная ссылка нарочно: ход длится 0,18 с и всегда кончается
        // finishKnob (доехала, ушла из окна, новый клик), который гасит
        // таймер. Со слабой ссылкой тумблер, исчезнувший вместе со старым
        // видом, оставлял бы таймер тикать вхолостую, а счётчик ручек в
        // пути — больше нуля навсегда, и окно перестало бы обновляться.
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            MainActor.assumeIsolated { self.stepKnob() }
        }
        RunLoop.main.add(timer, forMode: .common)
        knobTimer = timer
        Self.movingKnobs += 1
    }

    private func stepKnob() {
        let target: CGFloat = isOn ? 1 : 0
        let t = min(1, (CACurrentMediaTime() - knobStartedAt) / Self.knobDuration)
        // ease-out: ручка стартует быстро и мягко садится на место.
        let eased = CGFloat(1 - pow(1 - t, 3))
        knobProgress = knobFrom + (target - knobFrom) * eased
        needsDisplay = true
        if t >= 1 { finishKnob() }
    }

    private func finishKnob() {
        stopKnobAnimation()
        knobProgress = isOn ? 1 : 0
        needsDisplay = true
    }

    private func stopKnobAnimation() {
        guard let timer = knobTimer else { return }
        timer.invalidate()
        knobTimer = nil
        Self.movingKnobs -= 1
    }
}

// MARK: - Пилюли-сегменты (RU / EN / Авто, Ничего / Нажать Enter…)

final class SDPills: SDChoiceGroup, SDRowLabelled {
    struct Option {
        let title: String
        let value: String
    }

    init(options: [Option], selected: String) {
        super.init(selected: selected)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // Макет: padding 4px 12px, радиус 999, шрифт 12 (выбранная — 600).
        for option in options {
            let button = makeChoice(title: option.title, value: option.value, ringRadius: 11.5)
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 11.5
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 23).isActive = true
            let textWidth = ceil(option.title.size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
            ]).width)
            button.widthAnchor.constraint(equalToConstant: textWidth + 24).isActive = true
            stack.addArrangedSubview(button)
        }
        restyle()
    }

    required init?(coder: NSCoder) { nil }

    override func restyle() {
        super.restyle()
        for button in buttons {
            let selected = button.isChosen
            button.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
            if selected {
                button.layer?.backgroundColor = resolvedCGColor(SD.C.pillSelectedFill)
                button.contentTintColor = SD.C.pillSelectedText
            } else {
                button.layer?.backgroundColor = .clear
                button.contentTintColor = SD.C.graphite
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
}

// MARK: - Кейкап хоткея (белая «клавиша» с тенью)

final class SDKeycaps: NSView {
    init(keys: [String]) {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // Макет: mono 600 12px, padding 5px 9px, радиус 7.
        for key in keys {
            // Рамку рисует контейнер, подпись внутри центрирована по высоте:
            // NSTextField сам текст не центрирует и прижимал его к верху кейкапа.
            let cap = NSView()
            cap.wantsLayer = true
            cap.layer?.cornerRadius = 7
            cap.layer?.borderWidth = 1
            cap.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(labelWithString: key)
            label.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
            label.textColor = SD.C.ink
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            cap.addSubview(label)
            let textWidth = ceil(key.size(withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            ]).width)
            NSLayoutConstraint.activate([
                cap.heightAnchor.constraint(equalToConstant: 25),
                cap.widthAnchor.constraint(equalToConstant: max(25, textWidth + 18)),
                label.centerXAnchor.constraint(equalTo: cap.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: cap.centerYAnchor),
            ])
            capViews.append(cap)
            stack.addArrangedSubview(cap)
        }
        restyle()
    }

    private var capViews: [NSView] = []

    required init?(coder: NSCoder) { nil }

    private func restyle() {
        let dark = effectiveAppearance.isDark
        for cap in capViews {
            cap.layer?.backgroundColor = dark
                ? NSColor.white.withAlphaComponent(0.09).cgColor
                : NSColor.white.cgColor
            cap.layer?.borderColor = dark
                ? NSColor.white.withAlphaComponent(0.14).cgColor
                : NSColor.black.withAlphaComponent(0.12).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
}

/// Раскладывает HotkeyChoice в подписи кейкапов: модификаторы
/// символами + имя клавиши («⌘ прав.», «⇧⌘», «L»).
func keycapLabels(for choice: HotkeyChoice, language: InterfaceLanguage) -> [String] {
    var labels: [String] = []
    let flags = choice.requiredModifiers
    if flags.contains(.maskControl) { labels.append("⌃") }
    if flags.contains(.maskAlternate) { labels.append("⌥") }
    if flags.contains(.maskShift) { labels.append("⇧") }
    if flags.contains(.maskCommand) { labels.append("⌘") }
    if choice.isModifier {
        let side: String
        // Not choice.name — that is the whole chord ("Command + Right
        // Option"), and scanning it for a modifier word finds the
        // *required* modifier before the key itself, so «Command +
        // правый Option» drew itself as «⌘ прав.». The keycode names
        // exactly one physical key, so ask it rather than parse prose.
        let lower = (MODIFIER_HOTKEY_CHOICES.first { $0.keycode == choice.keycode }?.name
            ?? choice.name.components(separatedBy: " + ").last
            ?? choice.name).lowercased()
        if lower.contains("right") {
            side = language == .russian ? " прав." : " R"
        } else if lower.contains("left") {
            side = language == .russian ? " лев." : " L"
        } else {
            side = ""
        }
        let symbol: String
        if lower.contains("command") { symbol = "⌘" }
        else if lower.contains("option") { symbol = "⌥" }
        else if lower.contains("shift") { symbol = "⇧" }
        else if lower.contains("control") { symbol = "⌃" }
        else { symbol = choice.name }
        labels.append(symbol + side)
    } else {
        labels.append(hotkeyKeyName(for: choice.keycode))
    }
    return labels
}

// MARK: - Кнопка-значение

/// Текущее значение и стрелка: вниз — раскроется под строкой, вправо —
/// откроется другая страница.
final class SDValueButton: SDRingButton {
    private let filled: Bool

    init(title: String, symbol: String, color: NSColor = SD.C.ink, filled: Bool,
         target: AnyObject?, action: Selector) {
        self.filled = filled
        super.init(frame: .zero)
        // Пробел — зазор до стрелки: imageHugsTitle кладёт её вплотную.
        self.title = title + " "
        setAccessibilityLabel(title)
        self.target = target
        self.action = action
        isBordered = false
        font = .systemFont(ofSize: 12, weight: .medium)
        contentTintColor = color
        lineBreakMode = .byTruncatingTail
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        imagePosition = .imageTrailing
        imageHugsTitle = true
        wantsLayer = true
        ringRadius = 7
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 27).isActive = true
        widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
        restyle()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + (filled ? 20 : 4), height: 27)
    }

    private func restyle() {
        guard filled else { return }
        layer?.backgroundColor = effectiveAppearance.isDark
            ? NSColor.white.withAlphaComponent(0.07).cgColor
            : NSColor.black.withAlphaComponent(0.05).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
}

/// Клавиши, которые меняются нажатием на них самих: отдельная кнопка
/// «Изменить» рядом была вторым элементом ради того же действия.
final class SDKeycapButton: NSView {
    let button: NSButton

    init(keys: [String], accessibilityLabel: String, toolTip: String,
         target: AnyObject?, action: Selector) {
        let button = SDRingButton(title: "", target: target, action: action)
        button.ringRadius = 7
        self.button = button
        super.init(frame: .zero)
        let caps = SDKeycaps(keys: keys)
        button.isBordered = false
        button.isTransparent = false
        button.toolTip = toolTip
        button.setAccessibilityLabel(accessibilityLabel)
        // Кнопка лежит поверх клавиш и забирает клик целиком.
        for view in [caps, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
