import AppKit

extension DictorControlPanelApp {
    // MARK: Вкладка «Тонкая настройка» — всё редкое, по свёрнутым разделам

    func addFineTuningRows(to root: NSStackView, draft: ControlPanelSettingsDraft) {
        // Сообщение о втором сочетании стоит под его строкой, а пока раздел
        // закрыт — наверху: иначе оно пропало бы совсем.
        if Self.hotkeyNoticeKind == .alternateCompletion, !Self.openFolds.contains("keys") {
            addHotkeyNotice(to: root)
        }
        for group in SettingsFold.Group.allCases {
            let title = group == .dictation ? t("Диктовка", "Dictation")
                                            : t("Данные и приложение", "Data and app")
            addFolds(SETTINGS_FOLDS.filter { $0.group == group }, title: title, to: root) { fold, root in
                switch fold.id {
                case "look": addIndicatorDetailRows(to: root)
                case "text": addTextDetailRows(to: root)
                case "dictionary": addTextDictionaryGroup(to: root)
                case "sound": addSoundRows(to: root)
                case "keys": addSecondShortcutRows(to: root, draft: draft)
                case "app": addAppRows(to: root)
                case "history": addHistoryRows(to: root)
                // Раздел без строк поймает самотест settings-reachable.
                default: break
                }
            }
        }
    }

    private func addSoundRows(to root: NSStackView) {
        var rows: [NSView] = []
        // Глушение жило только в старом меню («Mute system audio…»).
        let muteToggle = SDToggle()
        muteToggle.isOn = settings.muteWhileRecording
        muteToggle.onToggle = { [weak self] enabled in
            self?.settings.muteWhileRecording = enabled
        }
        rows.append(SDRowView(
            title: t("Глушить звук во время записи", "Mute audio while recording"),
            subtitle: t("Музыка и уведомления приглушаются, чтобы не попасть в диктовку",
                        "Music and alerts are ducked so they don't leak into the dictation"),
            control: muteToggle,
            style: .card
        ))

        let soundsToggle = SDToggle()
        soundsToggle.isOn = settings.playFeedbackSounds
        soundsToggle.onToggle = { [weak self] enabled in
            self?.settings.playFeedbackSounds = enabled
        }
        rows.append(SDRowView(
            title: t("Звуки диктовки", "Dictation sounds"),
            subtitle: t("Сигналы начала, конца и ошибки",
                        "Cues for start, finish and errors"),
            control: soundsToggle,
            style: .card
        ))
        root.addArrangedSubview(settingsGroup(nil, rows: rows))
    }

    private func addSecondShortcutRows(to root: NSStackView, draft: ControlPanelSettingsDraft) {
        var rows: [NSView] = []
        // Тумблер существовал только как ключ в настройках: выключить
        // альтернативное завершение из интерфейса было нельзя вовсе.
        let altToggle = SDToggle()
        altToggle.isOn = draft.alternateCompletionEnabled
        altToggle.onToggle = { [weak self] enabled in
            guard let self else { return }
            var draft = self.settingsDraft ?? ControlPanelSettingsDraft(settings: self.settings)
            draft.alternateCompletionEnabled = enabled
            self.settingsDraft = draft
            self.hotkeyNotice = self.settingsValidationMessage(draft)
            Self.hotkeyNoticeKind = .alternateCompletion
            self.scheduleSettingsApply(after: 0.15)
            self.refreshAfterToggle()
        }
        rows.append(SDRowView(
            title: t("Отдельное сочетание для завершения", "Separate finish shortcut"),
            subtitle: t("Второе сочетание завершает диктовку противоположным действием",
                        "A second shortcut finishes dictation with the opposite action"),
            control: altToggle,
            style: .card
        ))
        // Сочетание — условие тумблера над ним, а не самостоятельная строка:
        // вложенность видна отступом, и объяснять её словами не приходится.
        if draft.alternateCompletionEnabled {
            rows.append(SDRowView(
                title: t("Сочетание завершения", "Finish shortcut"),
                subtitle: t("Чтобы изменить, нажмите на клавиши", "Click the keys to change them"),
                control: hotkeyControl(shortcut: draft.alternateCompletionHotkey,
                                       kind: .alternateCompletion),
                style: .cardNested
            ))
        }
        root.addArrangedSubview(settingsGroup(nil, rows: rows))
        if Self.hotkeyNoticeKind == .alternateCompletion { addHotkeyNotice(to: root) }
    }
}
