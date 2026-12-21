import AppKit

extension DictorControlPanelApp {
    // MARK: Свет по краям экрана (раздел «Капсула и свет»)

    /// Своя группа под капсулой записи: свет — независимый индикатор, его
    /// можно включить вместо капсулы или вместе с ней.
    func addEdgeGlowRows(to root: NSStackView) {
        let toggle = SDToggle()
        toggle.isOn = settings.edgeGlowEnabled
        toggle.onToggle = { [weak self] enabled in
            self?.settings.edgeGlowEnabled = enabled
            self?.refreshAfterToggle()
        }
        let showRow = SDRowView(
            title: t("Свет по краям экрана", "Glow around the screen edges"),
            subtitle: t("Пока идёт диктовка, края экрана светятся и дышат голосом. "
                        + "Можно вместо капсулы или вместе с ней",
                        "While you dictate, the screen edges glow and breathe with "
                        + "your voice. Use it instead of the capsule or alongside it"),
            control: toggle,
            style: .card
        )

        let counterPills = SDPills(options: CornerCounterStyle.allCases.map {
            .init(title: localizedCornerCounterStyleName($0), value: $0.rawValue)
        }, selected: settings.cornerCounterStyle.rawValue)
        counterPills.onSelect = { [weak self] raw in
            guard let style = CornerCounterStyle(rawValue: raw) else { return }
            self?.settings.cornerCounterStyle = style
        }
        let counterRow = SDRowView(
            title: t("Счётчик в углу", "Corner counter"),
            subtitle: t("Время записи и волна голоса в углу без Dock. Виден со светом, "
                        + "когда капсула выключена, а тексту у курсора встать некуда",
                        "Recording time and a voice wave in the corner without the Dock. "
                        + "Shown with the glow when the capsule is off and the draft has "
                        + "nowhere to go"),
            control: counterPills,
            style: .card
        )

        let ghostToggle = SDToggle()
        ghostToggle.isOn = settings.ghostTextEnabled
        ghostToggle.onToggle = { [weak self] enabled in
            self?.settings.ghostTextEnabled = enabled
            self?.refreshAfterToggle()
        }
        let ghostRow = SDRowView(
            title: t("Текст у курсора", "Text at the cursor"),
            subtitle: t("Пока вы говорите, черновик курсивом виден прямо в поле, куда "
                        + "встанет текст. В само поле ничего не печатается, Esc убирает всё",
                        "While you speak, an italic draft shows right in the field where the "
                        + "text will go. Nothing is typed into the field; Esc clears it all"),
            control: ghostToggle,
            style: .card
        )

        root.addArrangedSubview(settingsGroup(t("Свет по краям", "Edge glow"),
                                              rows: [showRow, edgeGlowPaletteRow(), ghostRow, counterRow]))
    }

    func localizedEdgeGlowPaletteName(_ palette: EdgeGlowPalette) -> String {
        switch palette {
        case .enamel: return t("Эмаль", "Enamel")
        case .pearl: return t("Перламутр", "Pearl")
        case .sunset: return t("Закат", "Sunset")
        }
    }

    func edgeGlowPaletteRow() -> NSView {
        let pills = SDPills(options: EdgeGlowPalette.allCases.map {
            .init(title: localizedEdgeGlowPaletteName($0), value: $0.rawValue)
        }, selected: settings.edgeGlowPalette.rawValue)
        pills.onSelect = { [weak self] raw in
            guard let palette = EdgeGlowPalette(rawValue: raw) else { return }
            self?.settings.edgeGlowPalette = palette
        }
        // Без света цвет ни на что не влияет — строка приглушена и говорит
        // об этом, как «Задержка перед Enter» без Enter. Выбрать цвет заранее
        // можно: включённый потом свет возьмёт его.
        let glowOn = settings.edgeGlowEnabled
        let paletteRow = SDRowView(title: t("Цвет света", "Glow color"),
                                   subtitle: glowOn ? nil
                                       : t("Сейчас свет выключен — цвет пригодится, когда он появится",
                                           "The glow is off now — the color applies once it is on"),
                                   control: pills,
                                   style: .card)
        paletteRow.alphaValue = glowOn ? 1 : 0.55
        return paletteRow
    }

    /// «Как показывать запись»: готовые сочетания одним меню. Выбор пишет
    /// тумблеры раздела «Капсула и свет», а тумблеры — выбор.
    func recordingIndicatorRow() -> NSView {
        let mode = settings.recordingIndicatorMode
        let popup = NSPopUpButton()
        // «Свой набор» есть в списке, только пока он и выбран: сам по себе он
        // ничего не включает.
        for option in RecordingIndicatorMode.presets + (mode == .custom ? [.custom] : []) {
            popup.addItem(withTitle: localizedRecordingIndicatorModeName(option))
            popup.lastItem?.representedObject = option.rawValue
            if option == mode { popup.select(popup.lastItem) }
        }
        popup.target = self
        popup.action = #selector(recordingIndicatorModeChanged(_:))
        let subtitle: String
        switch mode {
        case .glowAndText:
            subtitle = t("Края экрана светятся, черновик курсивом — прямо в поле, куда встанет текст",
                         "The screen edges glow, an italic draft shows right in the field")
        case .glowAndTab:
            subtitle = t("Края экрана светятся, время записи — в язычке внизу экрана",
                         "The screen edges glow, recording time sits in a tab at the bottom")
        case .capsuleAndGlow:
            subtitle = t("Края экрана светятся, у поля — капсула с волной и таймером",
                         "The screen edges glow, a capsule with wave and timer sits by the field")
        case .capsule:
            subtitle = t("Капсула с волной и таймером у поля, без света",
                         "A capsule with wave and timer by the field, no glow")
        case .custom:
            subtitle = t("Свой набор: собран в разделе «Капсула и свет»",
                         "Your own mix, set under Capsule and glow")
        }
        return SDRowView(title: t("Как показывать запись", "How recording shows"),
                         subtitle: subtitle,
                         control: SDFieldButton(popup: popup),
                         style: .card)
    }

    @objc private func recordingIndicatorModeChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = RecordingIndicatorMode(rawValue: raw), mode != .custom else { return }
        settings.recordingIndicatorMode = mode
        refresh(force: true)
    }

    func localizedRecordingIndicatorModeName(_ mode: RecordingIndicatorMode) -> String {
        switch mode {
        case .glowAndText: return t("Свет и текст", "Glow and text")
        case .glowAndTab: return t("Свет и язычок", "Glow and tab")
        case .capsuleAndGlow: return t("Капсула и свет", "Capsule and glow")
        case .capsule: return t("Капсула", "Capsule")
        case .custom: return t("Свой набор", "Custom")
        }
    }

    func localizedCornerCounterStyleName(_ style: CornerCounterStyle) -> String {
        switch style {
        case .tab: return t("Язычок", "Tab")
        case .pill: return t("Пилюля", "Pill")
        case .ring: return t("Кольцо", "Ring")
        case .off: return t("Нет", "None")
        }
    }
}
