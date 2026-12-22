import AppKit

// Клавиатура и VoiceOver для контролов, нарисованных вручную. Системные
// кнопки умеют это сами, а вид с одним mouseDown для них не существует:
// Tab проходит мимо, VoiceOver молчит.

@MainActor
enum SDKeyboardAccess {
    /// Только для самотестов: системную настройку они не меняют.
    static var testOverride: Bool?

    /// Tab останавливается на кнопках, когда об этом просит система
    /// («Навигация с клавиатуры»), — как у её собственных кнопок. С VoiceOver
    /// тоже: он возвращается к контролу, который держит фокус.
    static var isOn: Bool {
        testOverride ?? ((NSApp?.isFullKeyboardAccessEnabled ?? false)
            || NSWorkspace.shared.isVoiceOverEnabled)
    }
}

/// Клавиши, на которые отвечают свои контролы. Сочетания с ⌘, ⌥ и ⌃ — чужие.
enum SDControlKey {
    case press, up, down, left, right

    init?(_ event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return nil }
        switch event.keyCode {
        case 49, 36, 76: self = .press
        case 126: self = .up
        case 125: self = .down
        case 123: self = .left
        case 124: self = .right
        default: return nil
        }
    }

    /// Куда ведёт стрелка в ряду или столбце вариантов.
    var step: Int? {
        switch self {
        case .press: return nil
        case .up, .left: return -1
        case .down, .right: return 1
        }
    }
}

/// Свой контрол целиком: мышь, пробел с Return и VoiceOver приходят в один
/// `press()`. NSControl не забирает фокус по клику, поэтому кольцо видно
/// только тому, кто пришёл с клавиатуры.
class SDPressControl: NSControl {
    private(set) var isFocused = false {
        didSet { onFocusChange?() }
    }
    var onFocusChange: (() -> Void)?
    var focusRingRadius: CGFloat { 8 }
    /// Насколько кольцо уходит внутрь: там, где контрол занимает карточку или
    /// строку целиком, наружное срезал бы их край.
    var focusRingInset: CGFloat { 0 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        // Подписи и значок внутри — вид кнопки, а не отдельные элементы.
        setAccessibilityChildren([])
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func press() -> Bool {
        guard isEnabled, let action, let target else { return false }
        return sendAction(action, to: target)
    }

    /// Стрелка; false — контролу она не нужна.
    func move(_ key: SDControlKey) -> Bool { false }

    override func mouseDown(with event: NSEvent) { press() }

    override var acceptsFirstResponder: Bool { isEnabled && SDKeyboardAccess.isOn }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        isFocused = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        isFocused = false
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch SDControlKey(event) {
        case .press:
            // Удержанный пробел не щёлкает тумблером без остановки.
            if !event.isARepeat, !press() { super.keyDown(with: event) }
        case let key? where move(key):
            break
        default:
            super.keyDown(with: event)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: focusRingInset, dy: focusRingInset) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: focusRingRadius, yRadius: focusRingRadius).fill()
    }

    override func isAccessibilityEnabled() -> Bool { isEnabled }

    override func accessibilityPerformPress() -> Bool {
        // Нажатие может пересобрать окно, а место в нём возвращает фокус.
        // Не canBecomeKeyView: закрытый раздел Tab обходит, а после нажатия
        // он открыт и фокус удержит.
        if acceptsFirstResponder, !isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(self) }
        return press()
    }
}

/// Системная кнопка со своей формой: без рамки её кольцо — прямоугольник,
/// поперёк пилюли и мимо закруглений.
class SDRingButton: NSButton {
    var ringRadius: CGFloat = 8
    /// То же, что `focusRingInset` у `SDPressControl`.
    var ringInset: CGFloat = 0
    private var isClicked = false

    override var canBecomeKeyView: Bool {
        isEnabled && SDKeyboardAccess.isOn && !isHiddenOrHasHiddenAncestor
    }

    // Клик фокус не забирает, а нажатие VoiceOver — забирает, как у
    // `SDPressControl`. Оно приходит ячейке, минуя кнопку, и видно только здесь.
    override func mouseDown(with event: NSEvent) {
        isClicked = true
        defer { isClicked = false }
        super.mouseDown(with: event)
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        if !isClicked, SDKeyboardAccess.isOn, !isHiddenOrHasHiddenAncestor, window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        return super.sendAction(action, to: target)
    }

    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: ringInset, dy: ringInset) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: ringRadius, yRadius: ringRadius).fill()
    }

    override func keyDown(with event: NSEvent) {
        // Return NSButton не понимает, а на удержанный пробел нажимает снова
        // и снова: «✕» стирал бы слово за словом.
        if SDControlKey(event) == .press {
            if !event.isARepeat { performClick(nil) }
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Один вариант из ряда. Выбранный отличался только цветом и весом шрифта —
/// VoiceOver этого не слышит. Роль и значение читаются с ячейки кнопки.
class SDChoiceButton: SDRingButton {
    var onStep: ((Int) -> Void)?
    var isChosen = false {
        didSet {
            cell?.setAccessibilityRole(.radioButton)
            cell?.setAccessibilityValue(NSNumber(value: isChosen))
        }
    }

    override func keyDown(with event: NSEvent) {
        if let onStep, let step = SDControlKey(event)?.step {
            onStep(step)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Ряд вариантов, из которых выбран один: Tab заходит в него один раз, на
/// выбранный, а стрелки выбирают соседа — как у системных переключателей.
class SDChoiceGroup: NSView {
    private(set) var selectedValue: String
    var onSelect: ((String) -> Void)?
    private(set) var buttons: [SDChoiceButton] = []

    init(selected: String) {
        selectedValue = selected
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
    }

    required init?(coder: NSCoder) { nil }

    func makeChoice(title: String, value: String, ringRadius: CGFloat) -> SDChoiceButton {
        let button = SDGroupedChoiceButton(title: title, target: self, action: #selector(choiceClicked(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(value)
        button.ringRadius = ringRadius
        button.onStep = { [weak self, weak button] step in
            guard let self, let button else { return }
            self.step(from: button, by: step)
        }
        buttons.append(button)
        return button
    }

    /// Вид вариантов — у наследников; здесь то, что слышит VoiceOver.
    func restyle() {
        for button in buttons { button.isChosen = button.identifier?.rawValue == selectedValue }
    }

    /// Куда попадает Tab. Если выбранного среди вариантов нет — на первый.
    var tabStop: SDChoiceButton? { buttons.first(where: \.isChosen) ?? buttons.first }

    @objc private func choiceClicked(_ sender: NSButton) { choose(sender) }

    private func choose(_ button: NSButton) {
        guard let value = button.identifier?.rawValue else { return }
        selectedValue = value
        restyle()
        onSelect?(value)
    }

    private func step(from button: SDChoiceButton, by offset: Int) {
        guard let index = buttons.firstIndex(of: button),
              buttons.indices.contains(index + offset) else { return }
        let next = buttons[index + offset]
        window?.makeFirstResponder(next)
        choose(next)
    }
}

private final class SDGroupedChoiceButton: SDChoiceButton {
    override var canBecomeKeyView: Bool {
        var group = superview
        while let view = group, !(view is SDChoiceGroup) { group = view.superview }
        return super.canBecomeKeyView && (group as? SDChoiceGroup)?.tabStop === self
    }
}

/// Контрол, у которого нет своих слов: без названия строки VoiceOver сказал
/// бы «переключатель, включён» — и ни слова, что именно.
@MainActor
protocol SDRowLabelled: NSView {
    func adoptRowLabel(_ title: String, help: String?)
}

extension SDRowLabelled {
    func adoptRowLabel(_ title: String, help: String?) {
        setAccessibilityLabel(title)
        setAccessibilityHelp(help)
    }
}
