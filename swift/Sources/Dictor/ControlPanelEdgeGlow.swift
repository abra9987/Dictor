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

        root.addArrangedSubview(settingsGroup(t("Свет по краям", "Edge glow"),
                                              rows: [showRow, paletteRow]))
    }

    func localizedEdgeGlowPaletteName(_ palette: EdgeGlowPalette) -> String {
        switch palette {
        case .enamel: return t("Эмаль", "Enamel")
        case .pearl: return t("Перламутр", "Pearl")
        case .sunset: return t("Закат", "Sunset")
        }
    }
}
