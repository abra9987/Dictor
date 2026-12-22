import AppKit

// MARK: - Свёрнутые разделы «Тонкой настройки»
//
// Владелец: «обилие кнопок — жесть», но «не делай деревянным». Поэтому
// редкие настройки не удаляются, а лежат по разделам, свёрнутым в одну
// строку. Какая строка в каком разделе, говорит реестр
// (SettingsExposure.settingsRow(..., fold:)), а самотест settings-reachable
// проверяет оба положения: закрытый раздел прячет, открытый показывает.

extension DictorControlPanelApp {
    /// Раскрытый раздел (не больше одного: два раскрытых прятали остальные
    /// названия за краем окна). Это положение экрана, а не предпочтение: в Settings
    /// не пишется и живёт, пока открыто окно.
    static var openFolds: Set<String> = []

    /// Группа разделов одной карточкой. Раскрытый раздел разрезает её: его
    /// строки стоят сразу под ним с отступом, остальные разделы — ниже.
    func addFolds(_ folds: [SettingsFold], title: String, to root: NSStackView,
                  build: (SettingsFold, NSStackView) -> Void) {
        var header: String? = title
        var rows: [NSView] = []
        func flush() {
            guard !rows.isEmpty else { return }
            root.addArrangedSubview(settingsGroup(header, rows: rows))
            header = nil
            rows = []
        }
        for fold in folds {
            let isOpen = Self.openFolds.contains(fold.id)
            let row = SDDisclosureRow(title: t(fold.ru, fold.en),
                                      summary: t(fold.summaryRu, fold.summaryEn), isOpen: isOpen)
            row.button.identifier = NSUserInterfaceItemIdentifier(fold.id)
            row.button.target = self
            row.button.action = #selector(foldClicked(_:))
            rows.append(row)
            guard isOpen else { continue }
            flush()
            let inner = NSStackView()
            inner.orientation = .vertical
            inner.alignment = .leading
            inner.spacing = 18
            inner.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
            build(fold, inner)
            for view in inner.arrangedSubviews {
                view.widthAnchor.constraint(equalTo: inner.widthAnchor, constant: -16).isActive = true
            }
            root.addArrangedSubview(inner)
        }
        flush()
    }

    @objc func foldClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let opening = !Self.openFolds.contains(id)
        if opening {
            Self.openFolds = [id]
        } else {
            Self.openFolds.remove(id)
        }
        // Прокрутку вкладки пересборка сохраняет: раскрытие внизу не
        // отбрасывает человека к первой строке.
        refresh(force: true)
        if opening { revealFold(id) }
    }

    /// Открытые строки нижнего раздела ложились под край окна: менялся
    /// только шеврон, и казалось, что клик не сработал. Поэтому после раскрытия вкладка доезжает до них сама —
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

/// Строка раздела: название, что внутри и шеврон. Подсказка нужна для поиска
/// глазами: человек, который ищет «размер капсулы», должен понять, что он
/// здесь, не раскрывая. Нажимается вся строка.
final class SDDisclosureRow: NSView {
    let button: NSButton

    init(title: String, summary: String, isOpen: Bool) {
        let button = SDRingButton(title: "", target: nil, action: nil)
        button.ringInset = 4
        button.ringRadius = 7
        self.button = button
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = SD.C.ink
        let caption = NSTextField(labelWithString: isOpen ? "" : summary)
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = SD.C.graphite
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let chevron = NSImageView()
        chevron.image = NSImage(systemSymbolName: isOpen ? "chevron.down" : "chevron.right",
                                accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        chevron.contentTintColor = SD.C.graphite

        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.setAccessibilityRole(.disclosureTriangle)
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(summary)
        button.setAccessibilityExpanded(isOpen)

        // Кнопка — последней: она лежит поверх и забирает клик всей строки.
        for view in [name, caption, chevron, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Подсказки стоят одной колонкой, а не за концом каждого названия.
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 200),
            caption.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -12),
            caption.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}
