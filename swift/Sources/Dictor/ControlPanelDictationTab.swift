import AppKit

extension DictorControlPanelApp {
    // MARK: Вкладка «Основное» — шесть строк, без которых диктовку не настроить

    /// К какому сочетанию относится hotkeyNotice. Сообщение стоит под своей
    /// строкой: главное сочетание — в «Основном», второе — в своём разделе
    /// «Тонкой настройки».
    static var hotkeyNoticeKind: ControlPanelShortcutKind = .dictation

    func addHotkeyNotice(to root: NSStackView) {
        guard let notice = hotkeyNotice else { return }
        let noticeLabel = panelLabel(notice, size: 11.5, weight: .medium, color: SD.C.voice)
        noticeLabel.preferredMaxLayoutWidth = MAIN_WINDOW_SIZE.width
            - MAIN_WINDOW_SIDEBAR_WIDTH - 100
        noticeLabel.identifier = NSUserInterfaceItemIdentifier("dictor.settings.hotkey-notice")
        root.addArrangedSubview(noticeLabel)
    }

    func addDictationTabRows(to root: NSStackView, draft: ControlPanelSettingsDraft) {
        // Карточки разрешений здесь больше нет: о недостающем разрешении
        // говорит подвал сайдбара на любом экране окна и ведёт на страницу
        // «Состояние и диагностика», где у каждого разрешения своя кнопка.
        // Две двери к одному ответу только делили внимание.

        var rows: [NSView] = [
            SDRowView(
                title: t("Начать и остановить диктовку", "Start and stop dictation"),
                subtitle: t("Работает в любом приложении. Чтобы изменить, нажмите на клавишу справа",
                            "Works in any app. Click the key on the right to change it"),
                control: hotkeyControl(shortcut: draft.dictationHotkey, kind: .dictation),
                style: .card
            ),
        ]

        // Режим клавиши жил только в старом меню («Trigger») — по-английски и
        // не там, где настраивают саму клавишу.
        let triggerPills = SDPills(options: [
            .init(title: t("Удерживать", "Hold"), value: TriggerMode.hold.rawValue),
            .init(title: t("Переключать", "Toggle"), value: TriggerMode.toggle.rawValue),
        ], selected: settings.triggerMode.rawValue)
        triggerPills.onSelect = { [weak self] raw in
            guard let mode = TriggerMode(rawValue: raw) else { return }
            self?.settings.triggerMode = mode
            self?.refreshAfterToggle()
        }
        rows.append(SDRowView(
            title: t("Режим клавиши", "Key behavior"),
            // Только про выбранный режим: два объяснения сразу не читали.
            subtitle: settings.triggerMode == .hold
                ? t("Запись идёт, пока клавиша зажата", "Records while the key is down")
                : t("Нажатие начинает запись, следующее заканчивает", "One press starts recording, the next one stops it"),
            control: triggerPills,
            style: .card
        ))

        rows += languageRows()

        let microphonePopup = NSPopUpButton()
        microphonePopup.addItem(withTitle: t("Системный по умолчанию", "System default"))
        microphonePopup.lastItem?.representedObject = ""
        let devices = availableAudioInputDevices()
        let saved = settings.inputDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        for device in devices {
            // Напрямую в меню: addItem(withTitle:) выбрасывает строку с тем же
            // названием, и из двух одинаковых микрофонов оставался один.
            let item = NSMenuItem(title: device.name, action: nil, keyEquivalent: "")
            item.representedObject = device.uid
            microphonePopup.menu?.addItem(item)
        }
        if let index = microphonePopup.itemArray.firstIndex(where: {
            ($0.representedObject as? String) == saved
        }) {
            microphonePopup.selectItem(at: index)
        }
        microphonePopup.target = self
        microphonePopup.action = #selector(selectMicrophoneFromPanel(_:))
        // Служба сообщает, если выбранное устройство отказало и запись идёт
        // с системного входа: без этого выбранное имя в попапе — молчаливая
        // ложь о том, откуда берётся звук.
        let microphoneSubtitle: String
        if let failed = AgentRuntimeStateStore.read()?.inputFallbackDeviceName {
            microphoneSubtitle = t("\(failed) отказал — запись идёт с системного входа",
                                   "\(failed) failed — recording from the system default input")
        } else {
            microphoneSubtitle = t("Если этот пропадёт — вернёмся ко встроенному",
                                   "Falls back to the built-in mic if this one disappears")
        }
        rows.append(SDRowView(
            title: t("Микрофон", "Microphone"),
            subtitle: microphoneSubtitle,
            control: SDFieldButton(popup: microphonePopup),
            style: .card
        ))

        rows.append(recordingIndicatorRow())
        rows.append(completionRow())
        root.addArrangedSubview(settingsGroup(nil, rows: rows))
        if Self.hotkeyNoticeKind == .dictation { addHotkeyNotice(to: root) }

        root.addArrangedSubview(settingsGroup(nil, rows: [statusDoorRow()]))
    }

    /// Дверь на страницу состояния. Справа — ответ, ради которого туда
    /// обычно идут, теми же словами, что в подвале сайдбара.
    private func statusDoorRow() -> NSView {
        let status = serviceStatusPresentation(currentServiceStatus(), language: language)
        return SDRowView(
            title: t("Состояние и диагностика", "Status and diagnostics"),
            subtitle: t("Разрешения macOS, модель, письмо автору", "macOS permissions, the model, a message to the author"),
            control: SDValueButton(title: status.title, symbol: "chevron.right",
                                   color: status.wantsAttention ? SD.C.danger : SD.C.graphite,
                                   filled: false, target: self,
                                   action: #selector(openServiceSectionFromPanel(_:))),
            style: .card
        )
    }

    // MARK: Языки

    /// Раскрытый редактор языков; nil — видна одна строка с итогом. Положение
    /// экрана, как openFolds: в Settings не пишется.
    static var languageEditor: LanguageEditorState?

    private func languageRows() -> [NSView] {
        let editing = Self.languageEditor
        let summary = SDValueButton(title: settings.dictationLanguage.summary(language),
                                    symbol: editing == nil ? "chevron.down" : "chevron.up",
                                    filled: true, target: self,
                                    action: #selector(languageSummaryClicked(_:)))
        summary.setAccessibilityExpanded(editing != nil)
        let row = SDRowView(
            title: t("Языки диктовки", "Dictation languages"),
            // Раскрытый редактор говорит то же самое внизу.
            subtitle: editing == nil ? settings.dictationLanguage.effectNote(language) : nil,
            control: summary,
            style: .card
        )
        guard let editing else { return [row] }

        let editor = LanguageEditorView(selection: settings.dictationLanguage, state: editing,
                                        interfaceLanguage: language)
        editor.onChange = { [weak self] chosen in
            self?.settings.dictationLanguage = chosen
            // Итог в строке выше меняется вместе с галочкой.
            DispatchQueue.main.async { self?.refresh() }
        }
        editor.onStateChange = { [weak self] state in
            Self.languageEditor = state
            DispatchQueue.main.async { self?.refresh(force: true) }
        }
        let holder = NSView()
        editor.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(editor)
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 14),
            editor.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -14),
            editor.topAnchor.constraint(equalTo: holder.topAnchor, constant: 14),
            editor.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -14),
        ])
        return [row, holder]
    }

    @objc func languageSummaryClicked(_ sender: NSButton) {
        Self.languageEditor = Self.languageEditor == nil
            ? LanguageEditorState(selection: settings.dictationLanguage) : nil
        refresh(force: true)
    }

    @objc private func selectMicrophoneFromPanel(_ sender: NSPopUpButton) {
        settings.inputDevice = (sender.selectedItem?.representedObject as? String) ?? ""
    }
}
