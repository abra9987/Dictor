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
                subtitle: t("Работает в любом приложении, пока служба включена",
                            "Works in any app while the service is running"),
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
        }
        rows.append(SDRowView(
            title: t("Режим клавиши", "Key behavior"),
            subtitle: t("Удерживать — запись, пока клавиша зажата. Переключать — "
                        + "нажатие включает, следующее выключает",
                        "Hold records while the key is down. Toggle starts on one "
                        + "press and stops on the next"),
            control: triggerPills,
            style: .card
        ))

        let languageChips = LanguageChipsView(selection: settings.dictationLanguage,
                                              interfaceLanguage: language,
                                              maxWidth: 330, trailing: true)
        languageChips.onChange = { [weak self] chosen in
            self?.settings.dictationLanguage = chosen
            // Подпись строки говорит, что меняет выбор, — её надо обновить.
            DispatchQueue.main.async { self?.refresh() }
        }
        rows.append(SDRowView(
            title: t("Языки диктовки", "Dictation languages"),
            subtitle: settings.dictationLanguage.effectNote(language),
            control: languageChips,
            style: .card
        ))

        let microphonePopup = NSPopUpButton()
        microphonePopup.addItem(withTitle: t("Системный по умолчанию", "System default"))
        microphonePopup.lastItem?.representedObject = ""
        let devices = availableAudioInputDevices()
        let saved = settings.inputDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        for device in devices {
            microphonePopup.addItem(withTitle: device.name)
            microphonePopup.lastItem?.representedObject = device.uid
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

        // Обновление и сбой его установки — новость, её не прячут в раздел.
        switch updateState {
        case .available, .preparing, .failed:
            root.addArrangedSubview(settingsGroup(nil, rows: [versionRow()]))
        case .notChecked, .checking, .upToDate:
            break
        }

        // Состояние службы вкладкой не является: переключать там нечего.
        // Дверь туда стоит рядом с «написать»: обе ищет человек, у которого
        // что-то сломалось.
        let help = NSStackView(views: [
            panelButton(t("Состояние…", "Status…"),
                        action: #selector(openServiceSectionFromPanel(_:))),
            panelButton(t("Написать…", "Write…"),
                        action: #selector(reportProblemFromPanel(_:))),
        ])
        help.orientation = .horizontal
        help.spacing = 8
        root.addArrangedSubview(settingsGroup(nil, rows: [SDRowView(
            title: t("Что-то не работает?", "Something not working?"),
            subtitle: t("Проверьте разрешения и модель или опишите проблему",
                        "Check permissions and the model, or describe the problem"),
            control: help,
            style: .card
        )]))
    }

    @objc private func selectMicrophoneFromPanel(_ sender: NSPopUpButton) {
        settings.inputDevice = (sender.selectedItem?.representedObject as? String) ?? ""
    }
}
