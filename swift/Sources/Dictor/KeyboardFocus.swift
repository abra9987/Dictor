import AppKit

// Фокус клавиатуры в окне, которое пересобирается целиком.
//
// Каждый тумблер, вкладка и строка истории заменяют `contentView`. Вместе со
// старым видом AppKit терял и контрол под фокусом, и порядок обхода: после
// первого же нажатия Tab не вёл никуда, пока человек не щёлкнет мышью.

/// Приметы контрола, по которым он находится в новом виде. Самого контрола к
/// этому моменту уже нет.
struct SDFocusKey {
    private let kind: ObjectIdentifier
    /// Строка настроек или группа вариантов: тумблеров на странице много.
    private let place: String?
    private let identity: String?
    /// Номера (`tag`) среди примет нет: у «Удалить» это место записи в архиве,
    /// и после новой диктовки то же место занимает другая запись.
    private let action: Selector?
    /// Различает одинаковые кнопки соседних строк. Не обязателен: у
    /// «Закрепить» после нажатия другая подпись.
    private let label: String?

    @MainActor
    init?(_ responder: NSResponder?) {
        guard let view = responder as? NSView else { return nil }
        kind = ObjectIdentifier(type(of: view))
        place = Self.place(of: view)
        switch view {
        // Строка истории — это место в списке: выбранную найдёт сам список.
        case is SDHistoryResultRow: identity = nil
        case let item as SDSidebarItemView: identity = item.section.rawValue
        default: identity = view.identifier?.rawValue
        }
        action = (view as? NSControl)?.action
        label = [view.accessibilityLabel(), view.accessibilityHelp()].compactMap { $0 }.joined(separator: "|")
    }

    @MainActor
    private static func place(of view: NSView) -> String? {
        var ancestor = view.superview
        while let current = ancestor {
            if current is SDChoiceGroup, let identifier = current.identifier { return identifier.rawValue }
            if let row = current as? SettingsRowProviding { return row.rowTitle }
            ancestor = current.superview
        }
        return nil
    }

    /// Тот же контрол среди новых. Подходят несколько, и ни один не назван
    /// так же, — честнее не вернуть фокус, чем поставить его на чужую кнопку.
    @MainActor
    private func find(in root: NSView) -> NSView? {
        var found: [(view: NSView, label: String?)] = []
        func walk(_ view: NSView) {
            if ObjectIdentifier(type(of: view)) == kind, let key = SDFocusKey(view),
               key.place == place, key.identity == identity, key.action == action {
                found.append((view, key.label))
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found.first { $0.label == label }?.view ?? (found.count == 1 ? found[0].view : nil)
    }

    @MainActor
    func restore(in root: NSView) {
        guard let window = root.window else { return }
        root.layoutSubtreeIfNeeded()
        let target: NSView?
        if kind == ObjectIdentifier(SDHistoryResultRow.self) {
            target = SDWindowKeyboard.first(SDHistoryListView.self, in: root)?.tabStop
        } else {
            target = find(in: root)
        }
        // makeFirstResponder примет и выключенный контрол: проверяем сами.
        guard let target, target.canBecomeKeyView else { return }
        SDWindowKeyboard.withoutScrolling { window.makeFirstResponder(target) }
    }
}

@MainActor
enum SDWindowKeyboard {
    private static var keepsScroll = false

    /// После каждой замены `contentView`: обход начинается с нового вида, а
    /// строки, добавленные позже, входят в него сами.
    static func adopt(_ window: NSWindow) {
        window.autorecalculatesKeyViewLoop = true
        window.initialFirstResponder = window.contentView
        window.recalculateKeyViewLoop()
    }

    /// Tab переводит фокус и за край прокрутки, но сам её не двигает: кольцо
    /// уезжало туда, где его не видно.
    static func followFocus(in window: NSWindow) -> NSKeyValueObservation {
        window.observe(\.firstResponder) { window, _ in
            MainActor.assumeIsolated { reveal(window.firstResponder) }
        }
    }

    static func withoutScrolling(_ body: () -> Void) {
        keepsScroll = true
        defer { keepsScroll = false }
        body()
    }

    /// Человек сам удалил запись, и её кнопки больше нет: фокус получает такая
    /// же кнопка записи, вставшей на её место, — список чистят подряд.
    static func focusSuccessor(of action: Selector, at position: Int, in window: NSWindow) {
        var buttons: [NSControl] = []
        func walk(_ view: NSView) {
            if let control = view as? NSControl, control.action == action { buttons.append(control) }
            view.subviews.forEach(walk)
        }
        window.contentView.map(walk)
        guard let index = successorIndex(of: position, count: buttons.count),
              buttons[index].canBecomeKeyView else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        window.makeFirstResponder(buttons[index])
    }

    /// После последней записи следующей нет — берётся новая последняя.
    nonisolated static func successorIndex(of position: Int, count: Int) -> Int? {
        count > 0 ? min(max(position, 0), count - 1) : nil
    }

    static func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = first(type, in: child) { return match }
        }
        return nil
    }

    private static func reveal(_ responder: NSResponder?) {
        // По видимому и так щёлкнули — список под мышью прыгать не должен.
        guard !keepsScroll, NSApp?.currentEvent?.type != .leftMouseDown,
              let view = responder as? NSView, !(view is NSText) else { return }
        view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -16))
    }
}
