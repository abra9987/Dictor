import AppKit

/// Выбранные языки и кнопка «Добавить язык» — один редактор на настройки и
/// первый запуск. Чипы переносятся по строкам; список всех языков открывается
/// меню, а не висит на экране двадцатью пятью кнопками.
@MainActor
final class LanguageChipsView: NSView {
    private(set) var selection: DictationLanguage
    var onChange: ((DictationLanguage) -> Void)?

    private let interfaceLanguage: InterfaceLanguage
    private let maxWidth: CGFloat
    private let trailing: Bool
    private let rows = NSStackView()
    let addButton = LanguageChipButton()

    init(selection: DictationLanguage, interfaceLanguage: InterfaceLanguage,
         maxWidth: CGFloat, trailing: Bool) {
        self.selection = selection
        self.interfaceLanguage = interfaceLanguage
        self.maxWidth = maxWidth
        self.trailing = trailing
        super.init(frame: .zero)
        rows.orientation = .vertical
        rows.alignment = trailing ? .trailing : .leading
        rows.spacing = 6
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: topAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addButton.target = self
        addButton.action = #selector(showMenu)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private func t(_ russian: String, _ english: String) -> String {
        localizedText(russian, english, language: interfaceLanguage)
    }

    func select(_ next: DictationLanguage) {
        guard next != selection else { return }
        selection = next
        rebuild()
        onChange?(next)
    }

    private func rebuild() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        addButton.configure(title: selection.isAuto ? t("Выбрать языки", "Choose languages")
                                                    : t("Добавить язык", "Add language"),
                            style: .outline)
        let chips = selection.languages.map { language -> NSView in
            let chip = LanguageChipButton()
            let name = language.name(interfaceLanguage)
            chip.configure(title: name, style: .filled)
            chip.toolTip = t("Убрать", "Remove")
            chip.setAccessibilityLabel(t("Убрать: \(name)", "Remove \(name)"))
            chip.identifier = NSUserInterfaceItemIdentifier(language.rawValue)
            chip.target = self
            chip.action = #selector(removeLanguage(_:))
            return chip
        }
        var row = makeRow()
        var used: CGFloat = 0
        for view in chips + [addButton] {
            let width = view.intrinsicContentSize.width
            if used > 0, used + 6 + width > maxWidth {
                rows.addArrangedSubview(row)
                row = makeRow()
                used = 0
            }
            row.addArrangedSubview(view)
            used += (used > 0 ? 6 : 0) + width
        }
        rows.addArrangedSubview(row)
    }

    private func makeRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        return row
    }

    /// Сначала языки этого Mac, потом остальные по алфавиту.
    func addableLanguages(preferred: DictationLanguage = .suggested())
        -> (first: [SpeechLanguage], rest: [SpeechLanguage]) {
        let free = SpeechLanguage.supported.filter { !selection.contains($0) }
        let locale = Locale(identifier: interfaceLanguage == .russian ? "ru" : "en")
        return (free.filter(preferred.contains),
                free.filter { !preferred.contains($0) }.sorted {
                    $0.name(interfaceLanguage).compare($1.name(interfaceLanguage), locale: locale)
                        == .orderedAscending
                })
    }

    @objc private func showMenu() {
        let menu = NSMenu()
        let addable = addableLanguages()
        for (index, group) in [addable.first, addable.rest].enumerated() where !group.isEmpty {
            if index > 0, !menu.items.isEmpty { menu.addItem(.separator()) }
            for language in group {
                let item = menu.addItem(withTitle: language.name(interfaceLanguage),
                                        action: #selector(addLanguage(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = language.rawValue
            }
        }
        if !selection.isAuto {
            menu.addItem(.separator())
            let auto = menu.addItem(withTitle: t("Определять язык автоматически", "Detect the language automatically"),
                                    action: #selector(chooseAuto), keyEquivalent: "")
            auto.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: addButton)
    }

    @objc private func addLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let language = SpeechLanguage(rawValue: raw) else { return }
        select(selection.adding(language))
    }

    @objc private func removeLanguage(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let language = SpeechLanguage(rawValue: raw) else { return }
        select(selection.removing(language))
    }

    @objc private func chooseAuto() { select(.auto) }
}

/// Чип языка с крестиком или контурная кнопка «Добавить язык».
@MainActor
final class LanguageChipButton: NSButton {
    enum Style { case filled, outline }
    private var style: Style = .outline

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
        font = .systemFont(ofSize: 12, weight: .medium)
        imagePosition = .noImage
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, style: Style) {
        self.style = style
        self.title = title
        if style == .filled {
            image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
            imagePosition = .imageTrailing
            imageHugsTitle = true
        }
        restyle()
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(super.intrinsicContentSize.width) + 22, height: 28)
    }

    private func restyle() {
        layer?.cornerRadius = 14
        let ink = style == .filled ? SD.C.pillSelectedText : SD.C.ink
        layer?.backgroundColor = style == .filled ? resolvedCGColor(SD.C.pillSelectedFill) : nil
        layer?.borderWidth = style == .filled ? 0 : 1
        layer?.borderColor = resolvedCGColor(SD.C.subtle)
        contentTintColor = ink
        // Пробел — зазор до крестика: imageHugsTitle кладёт его вплотную.
        attributedTitle = NSAttributedString(string: style == .filled ? title + " " : title, attributes: [
            .foregroundColor: ink, .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }
}
