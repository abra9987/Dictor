import AppKit

/// Что показывает редактор языков помимо самого выбора. Живёт снаружи:
/// окно настроек пересобирается целиком, и без этого отмеченный язык
/// перепрыгивал бы из общего списка наверх прямо под курсором.
struct LanguageEditorState: Equatable {
    /// Языки, которые видны сразу: языки этого Mac и уже выбранные.
    let pinned: [SpeechLanguage]
    var showsOthers = false

    init(selection: DictationLanguage, preferred: DictationLanguage = .suggested()) {
        let near = preferred.languages + selection.languages.filter { !preferred.contains($0) }
        pinned = near.isEmpty ? [.english] : near
    }

    /// Остальные языки модели по алфавиту языка интерфейса.
    func others(_ interfaceLanguage: InterfaceLanguage) -> [SpeechLanguage] {
        let locale = Locale(identifier: interfaceLanguage == .russian ? "ru" : "en")
        return SpeechLanguage.supported.filter { !pinned.contains($0) }.sorted {
            $0.name(interfaceLanguage).compare($1.name(interfaceLanguage), locale: locale)
                == .orderedAscending
        }
    }
}

/// Языки диктовки галочками или «Определять автоматически» — один редактор на
/// настройки и первый запуск. Кнопки «Готово» нет: выбор применяется сразу,
/// как и всё остальное в настройках.
@MainActor
final class LanguageEditorView: NSView {
    private(set) var selection: DictationLanguage
    private(set) var state: LanguageEditorState
    var onChange: ((DictationLanguage) -> Void)?
    var onStateChange: ((LanguageEditorState) -> Void)?

    private let interfaceLanguage: InterfaceLanguage
    private let stack = NSStackView()
    /// Куда вернуться из «Определять автоматически».
    private var manualSelection: DictationLanguage

    init(selection: DictationLanguage, state: LanguageEditorState,
         interfaceLanguage: InterfaceLanguage) {
        self.selection = selection
        self.state = state
        self.interfaceLanguage = interfaceLanguage
        manualSelection = selection.isAuto ? DictationLanguage(Set(state.pinned)) : selection
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private func t(_ russian: String, _ english: String) -> String {
        localizedText(russian, english, language: interfaceLanguage)
    }

    func select(_ next: DictationLanguage) {
        let changed = next != selection
        selection = next
        if !next.isAuto { manualSelection = next }
        rebuild()
        if changed { onChange?(next) }
    }

    /// Галочка языка. Снять последнюю нельзя: пустой набор молча стал бы
    /// автоопределением, а для него есть своя строка.
    func toggle(_ language: SpeechLanguage) {
        guard selection.contains(language) else { return select(selection.adding(language)) }
        let rest = selection.removing(language)
        select(rest.isAuto ? selection : rest)
    }

    func setShowsOthers(_ shown: Bool) {
        state.showsOthers = shown
        rebuild()
        onStateChange?(state)
    }

    private func rebuild() {
        let inside = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        let focusKey = inside ? SDFocusKey(window?.firstResponder) : nil
        defer { focusKey?.restore(in: self) }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.addArrangedSubview(radio(t("Выбрать языки", "Choose languages"),
                                       on: !selection.isAuto, action: #selector(chooseManual)))
        stack.addArrangedSubview(indented(grid(state.pinned)))
        let others = NSButton(title: t("Другие языки", "Other languages"),
                              target: self, action: #selector(othersClicked))
        others.isBordered = false
        others.font = .systemFont(ofSize: 12, weight: .medium)
        others.contentTintColor = SD.C.ink
        others.image = NSImage(systemSymbolName: state.showsOthers ? "chevron.up" : "chevron.down",
                               accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        others.imagePosition = .imageTrailing
        others.setAccessibilityExpanded(state.showsOthers)
        stack.addArrangedSubview(indented(others))
        if state.showsOthers {
            stack.addArrangedSubview(indented(grid(state.others(interfaceLanguage))))
        }
        let auto = radio(t("Определять автоматически из всех \(SpeechLanguage.supported.count)",
                           "Detect automatically among all \(SpeechLanguage.supported.count)"),
                         on: selection.isAuto, action: #selector(chooseAuto))
        stack.addArrangedSubview(auto)
        let effect = NSTextField(wrappingLabelWithString: selection.effectNote(interfaceLanguage))
        effect.font = .systemFont(ofSize: 11.5)
        effect.textColor = SD.C.graphite
        effect.preferredMaxLayoutWidth = 520
        stack.addArrangedSubview(effect)
        stack.setCustomSpacing(14, after: auto)
    }

    private func radio(_ title: String, on: Bool, action: Selector) -> NSButton {
        let button = NSButton(radioButtonWithTitle: title, target: self, action: action)
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.state = on ? .on : .off
        return button
    }

    private func indented(_ view: NSView) -> NSView {
        let wrapper = NSStackView(views: [view])
        wrapper.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        return wrapper
    }

    private func grid(_ languages: [SpeechLanguage]) -> NSView {
        let boxes = languages.map { language -> NSView in
            let box = NSButton(checkboxWithTitle: language.name(interfaceLanguage),
                               target: self, action: #selector(languageClicked(_:)))
            box.font = .systemFont(ofSize: 13)
            box.state = selection.contains(language) ? .on : .off
            box.identifier = NSUserInterfaceItemIdentifier(language.rawValue)
            box.widthAnchor.constraint(equalToConstant: 160).isActive = true
            return box
        }
        // Колонок всегда три: сетка из двух растягивалась вслед за раскрытым
        // списком, и второй язык уезжал из-под курсора в третью колонку.
        let rows = stride(from: 0, to: boxes.count, by: 3).map { start -> [NSView] in
            var row = Array(boxes[start..<min(start + 3, boxes.count)])
            while row.count < 3 {
                let empty = NSView()
                empty.widthAnchor.constraint(equalToConstant: 160).isActive = true
                row.append(empty)
            }
            return row
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        return grid
    }

    @objc private func languageClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let language = SpeechLanguage(rawValue: raw) else { return }
        toggle(language)
    }

    @objc private func othersClicked() { setShowsOthers(!state.showsOthers) }
    @objc private func chooseManual() { select(manualSelection) }
    @objc private func chooseAuto() { select(.auto) }
}
