import AppKit

extension DictorQuickPanel {
    /// Выбранные языки строкой. Меняют их раз и надолго, поэтому клик ведёт в
    /// настройки, а не держит здесь ряд пилюль.
    func languageRow() -> NSView {
        let row = NSView()
        let caption = label(t("Языки", "Languages"), size: 12, color: SD.C.graphite)
        let value = NSButton(title: state.language.summary(state.interfaceLanguage),
                             target: self, action: #selector(languagesClicked))
        value.isBordered = false
        value.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        value.contentTintColor = SD.C.ink
        value.lineBreakMode = .byTruncatingTail
        value.toolTip = t("Изменить в настройках", "Change in settings")
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [caption, value] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 34),
            caption.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            caption.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            caption.widthAnchor.constraint(equalToConstant: 72),
            value.leadingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 10),
            value.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -16),
            value.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    func microphoneRow() -> NSView {
        let row = NSView()
        let caption = label(t("Микрофон", "Microphone"), size: 12, color: SD.C.graphite)
        let popup = NSPopUpButton()
        popup.isBordered = false
        popup.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        popup.addItem(withTitle: t("Системный по умолчанию", "System default"))
        popup.lastItem?.representedObject = ""
        for device in state.devices {
            popup.addItem(withTitle: device.name)
            popup.lastItem?.representedObject = device.uid
        }
        if let index = popup.itemArray.firstIndex(where: {
            ($0.representedObject as? String) == state.microphoneUID(popupTitles: popup.itemArray)
        }) {
            popup.selectItem(at: index)
        } else {
            popup.selectItem(at: 0)
        }
        popup.target = self
        popup.action = #selector(microphoneChanged(_:))

        for view in [caption, popup] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 34),
            caption.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            caption.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            caption.widthAnchor.constraint(equalToConstant: 72),
            popup.leadingAnchor.constraint(equalTo: caption.trailingAnchor, constant: 6),
            popup.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -12),
            popup.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    func recentHeader() -> NSView {
        // Подпись обычным регистром, как заголовки групп в настройках.
        // Ссылка «История» справа ушла: та же кнопка стоит в подвале панели,
        // и два пути в одно окно на 300 pt — это шум, а не удобство.
        let row = NSView()
        let caption = label(t("Недавнее", "Recent"), size: 11.5, weight: .semibold,
                            color: SD.C.graphite)
        caption.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(caption)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 28),
            caption.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            caption.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -2),
        ])
        return row
    }

    func recentRow(_ entry: TranscriptHistoryEntry) -> NSView {
        // Макет: ряд padding 7px 10px, радиус 8; текст 12 ink,
        // мета 10.5 subtle «14:02 · 34 слова»; hover-действия
        // «Скопировать» ink / «Вставить снова» акцент.
        let row = QuickPanelHoverRow()
        row.wantsLayer = true
        row.layer?.cornerRadius = 8
        let text = label(entry.text, size: 12, color: SD.C.ink)
        let words = entry.text.split(whereSeparator: { $0.isWhitespace }).count
        var parts: [String] = []
        if let createdAt = entry.createdAt {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: state.interfaceLanguage == .russian
                                          ? "ru_RU" : "en_US")
            formatter.timeStyle = .short
            formatter.dateStyle = .none
            parts.append(formatter.string(from: createdAt))
        }
        parts.append(dictatedWordsLabel(words, language: state.interfaceLanguage))
        let meta = label(parts.joined(separator: " · "), size: 10.5, color: SD.C.graphite)

        let copyButton = NSButton(title: t("Скопировать", "Copy"),
                                  target: self, action: #selector(copyRecentClicked(_:)))
        let pasteButton = NSButton(title: t("Вставить снова", "Paste again"),
                                   target: self, action: #selector(pasteRecentClicked(_:)))
        for button in [copyButton, pasteButton] {
            button.isBordered = false
            button.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        }
        copyButton.contentTintColor = SD.C.ink
        pasteButton.contentTintColor = SD.C.voice
        copyButton.cell?.representedObject = entry.text
        pasteButton.cell?.representedObject = entry.text
        row.hoverViews = [copyButton, pasteButton]

        for view in [text, meta, copyButton, pasteButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 44),
            text.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
            text.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
            text.topAnchor.constraint(equalTo: row.topAnchor, constant: 7),
            meta.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
            meta.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 2),
            pasteButton.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
            pasteButton.centerYAnchor.constraint(equalTo: meta.centerYAnchor),
            copyButton.trailingAnchor.constraint(equalTo: pasteButton.leadingAnchor, constant: -10),
            copyButton.centerYAnchor.constraint(equalTo: meta.centerYAnchor),
        ])
        return row
    }

    func emptyRecentRow() -> NSView {
        let row = NSView()
        let text = label(state.historyKeepingEnabled
                            ? t("Пока тихо — первая диктовка появится здесь.",
                                "Quiet so far — your first dictation will show up here.")
                            : t("История выключена: Настройки → Тонкая настройка.",
                                "History is off: Settings → Fine-tuning."),
                         size: 11.5, color: .secondaryLabelColor)
        text.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(text)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 34),
            text.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            text.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    func footerRow() -> NSView {
        // Макет: padding 9px 16px, лёгкая подложка (.02 чёрного / .03 белого),
        // «Выйти» — 12/400 graphite.
        let row = QuickPanelFooterView()
        let settingsButton = NSButton(title: t("Настройки…", "Settings…"),
                                      target: self, action: #selector(settingsClicked))
        let historyButton = NSButton(title: t("История", "History"),
                                     target: self, action: #selector(historyClicked))
        let quitButton = NSButton(title: t("Выйти", "Quit"),
                                  target: self, action: #selector(quitClicked))
        for button in [settingsButton, historyButton] {
            button.isBordered = false
            button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            button.contentTintColor = SD.C.ink
        }
        quitButton.isBordered = false
        quitButton.font = NSFont.systemFont(ofSize: 12)
        quitButton.contentTintColor = SD.C.graphite
        for button in [settingsButton, historyButton, quitButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(button)
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 34),
            settingsButton.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            settingsButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            historyButton.leadingAnchor.constraint(equalTo: settingsButton.trailingAnchor, constant: 14),
            historyButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            quitButton.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            quitButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }
}
