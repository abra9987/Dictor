import AppKit

// MARK: - «Дополнительно» во вкладке настроек
//
// Владелец: «обилие кнопок — жесть», но «не делай деревянным». Поэтому
// редкие настройки не удаляются, а уходят под одну строку-раскрывашку в
// конце вкладки: на виду то, что трогают каждую неделю, а всё остальное
// в одном клике и на своём месте. Какие строки там живут, говорит реестр
// (SettingsExposure.settingsRow(..., advanced: true)), а самотест
// settings-reachable проверяет оба положения: свёрнутая вкладка их прячет,
// раскрытая — показывает и даёт до них дотянуться.

extension DictorControlPanelApp {
    /// Вкладки, где «Дополнительно» раскрыто. Это положение экрана, а не
    /// предпочтение: в Settings не пишется (иначе — лишняя запись реестра и
    /// миграция), живёт, пока открыто окно, и каждая вкладка помнит своё.
    static var openAdvancedTabs: Set<String> = []

    /// Строка «Дополнительно» и, если она раскрыта, группы под ней. `build`
    /// добавляет группы в тот же стек вкладки, что и основные.
    func addAdvancedSection(to root: NSStackView, summary: String, build: () -> Void) {
        let isOpen = Self.openAdvancedTabs.contains(settingsTab)
        let row = SDDisclosureRow(title: t("Дополнительно", "More options"),
                                  summary: summary, isOpen: isOpen)
        row.button.target = self
        row.button.action = #selector(advancedDisclosureClicked(_:))
        root.addArrangedSubview(row)
        if isOpen { build() }
    }

    @objc func advancedDisclosureClicked(_ sender: NSButton) {
        let opening = !Self.openAdvancedTabs.contains(settingsTab)
        if opening {
            Self.openAdvancedTabs.insert(settingsTab)
        } else {
            Self.openAdvancedTabs.remove(settingsTab)
        }
        // Прокрутку вкладки пересборка сохраняет: раскрытие внизу не
        // отбрасывает человека к первой строке.
        refresh(force: true)
        if opening { revealAdvancedSection() }
    }

    /// Раскрывашка стоит в самом низу вкладки, и открытые строки ложились
    /// под край окна: менялся только шеврон, и казалось, что клик не
    /// сработал. Поэтому после раскрытия вкладка доезжает до них сама —
    /// ровно настолько, чтобы раскрывашка и строки под ней были на экране.
    func revealAdvancedSection() {
        guard let window, let scroll = settingsScrollView(in: window),
              let document = scroll.documentView else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        func disclosure(in view: NSView) -> SDDisclosureRow? {
            if let row = view as? SDDisclosureRow { return row }
            for child in view.subviews {
                if let found = disclosure(in: child) { return found }
            }
            return nil
        }
        guard let row = disclosure(in: document) else { return }
        let top = row.convert(row.bounds, to: document).minY - 12
        let visible = scroll.contentView.bounds.height
        let target = NSRect(x: 0, y: max(0, top),
                            width: document.bounds.width,
                            height: min(visible, document.bounds.height - max(0, top)))
        document.scrollToVisible(target)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// Строка-раскрывашка: шеврон и «Дополнительно», справа — что внутри, пока
/// закрыто. Подпись — подсказка для поиска глазами: человек, который ищет
/// «размер капсулы», должен понять, что он здесь, не раскрывая.
final class SDDisclosureRow: NSView {
    let button: NSButton

    init(title: String, summary: String, isOpen: Bool) {
        button = NSButton(title: "", target: nil, action: nil)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        let symbol = isOpen ? "chevron.down" : "chevron.right"
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        button.contentTintColor = SD.C.ink
        // Пробел — зазор между шевроном и словом: imageHugsTitle кладёт их
        // вплотную, а отдельный NSImageView отнял бы у шеврона клик.
        button.attributedTitle = NSAttributedString(string: " " + title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: SD.C.ink,
        ])
        button.setAccessibilityRole(.disclosureTriangle)
        button.setAccessibilityLabel(title)
        button.setAccessibilityExpanded(isOpen)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)

        let caption = NSTextField(labelWithString: isOpen ? "" : summary)
        caption.font = NSFont.systemFont(ofSize: 12)
        caption.textColor = SD.C.graphite
        caption.lineBreakMode = .byTruncatingTail
        caption.maximumNumberOfLines = 1
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        caption.translatesAutoresizingMaskIntoConstraints = false
        addSubview(caption)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            caption.leadingAnchor.constraint(equalTo: button.trailingAnchor, constant: 12),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            caption.firstBaselineAnchor.constraint(equalTo: button.firstBaselineAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}
