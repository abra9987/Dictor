import AppKit

extension DictorControlPanelApp {
    // MARK: Вкладка «Вид» — свет по краям экрана

    /// Своя группа под капсулой записи: свет — независимый индикатор, его
    /// можно включить вместо капсулы или вместе с ней.
    func addEdgeGlowRows(to root: NSStackView) {
        let toggle = SDToggle()
        toggle.isOn = settings.edgeGlowEnabled
        toggle.onToggle = { [weak self] enabled in
            self?.settings.edgeGlowEnabled = enabled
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

        let pills = SDPills(options: EdgeGlowPalette.allCases.map {
            .init(title: localizedEdgeGlowPaletteName($0), value: $0.rawValue)
        }, selected: settings.edgeGlowPalette.rawValue)
        pills.onSelect = { [weak self] raw in
            guard let palette = EdgeGlowPalette(rawValue: raw) else { return }
            self?.settings.edgeGlowPalette = palette
        }
        let paletteRow = SDRowView(title: t("Цвет света", "Glow color"),
                                   control: pills,
                                   style: .card)

        let counterPills = SDPills(options: CornerCounterStyle.allCases.map {
            .init(title: localizedCornerCounterStyleName($0), value: $0.rawValue)
        }, selected: settings.cornerCounterStyle.rawValue)
        counterPills.onSelect = { [weak self] raw in
            guard let style = CornerCounterStyle(rawValue: raw) else { return }
            self?.settings.cornerCounterStyle = style
        }
        let counterRow = SDRowView(
            title: t("Счётчик в углу", "Corner counter"),
            subtitle: t("Время записи и волна голоса внизу экрана, в углу без Dock. "
                        + "Виден только вместе со светом",
                        "Recording time and a voice wave at the bottom of the screen, "
                        + "in the corner without the Dock. Shown only with the glow"),
            control: counterPills,
            style: .card
        )

        let ghostToggle = SDToggle()
        ghostToggle.isOn = settings.ghostTextEnabled
        ghostToggle.onToggle = { [weak self] enabled in
            self?.settings.ghostTextEnabled = enabled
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
                                              rows: [showRow, paletteRow, ghostRow, counterRow]))
    }

    func localizedEdgeGlowPaletteName(_ palette: EdgeGlowPalette) -> String {
        switch palette {
        case .enamel: return t("Эмаль", "Enamel")
        case .pearl: return t("Перламутр", "Pearl")
        case .sunset: return t("Закат", "Sunset")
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
