import AppKit

// MARK: - Свёрнутые разделы «Тонкой настройки»
//
// Владелец: «обилие кнопок — жесть», но «не делай деревянным». Поэтому
// редкие настройки не удаляются, а лежат по разделам, свёрнутым в одну
// строку. Какая строка в каком разделе, говорит реестр
// (SettingsExposure.settingsRow(..., fold:)), а самотест settings-reachable
// проверяет оба положения: закрытый раздел прячет, открытый показывает.

extension DictorControlPanelApp {
    /// Раскрытые разделы. Это положение экрана, а не предпочтение: в Settings
    /// не пишется и живёт, пока открыто окно.
    static var openFolds: Set<String> = []

    /// Строка раздела и, если он раскрыт, его группы под ней.
    func addFold(_ fold: SettingsFold, to root: NSStackView, build: () -> Void) {
        let isOpen = Self.openFolds.contains(fold.id)
        let row = SDDisclosureRow(title: t(fold.ru, fold.en),
                                  summary: t(fold.summaryRu, fold.summaryEn), isOpen: isOpen)
        row.button.identifier = NSUserInterfaceItemIdentifier(fold.id)
        row.button.target = self
        row.button.action = #selector(foldClicked(_:))
        root.addArrangedSubview(row)
        if isOpen { build() }
    }

    @objc func foldClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let opening = !Self.openFolds.contains(id)
        if opening {
            Self.openFolds.insert(id)
        } else {
            Self.openFolds.remove(id)
        }
        // Прокрутку вкладки пересборка сохраняет: раскрытие внизу не
        // отбрасывает человека к первой строке.
        refresh(force: true)
        if opening { revealFold(id) }
    }

    /// Открытые строки нижнего раздела ложились под край окна: менялся только шеврон, и казалось, что клик не
    /// сработал. Поэтому после раскрытия вкладка доезжает до них сама —
    /// ровно настолько, чтобы раскрывашка и строки под ней были на экране.
    func revealFold(_ id: String) {
        guard let window, let scroll = settingsScrollView(in: window),
              let document = scroll.documentView else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        func disclosure(in view: NSView) -> SDDisclosureRow? {
            if let row = view as? SDDisclosureRow, row.button.identifier?.rawValue == id { return row }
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

/// Строка-раскрывашка: шеврон и название раздела, справа — что внутри, пока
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
