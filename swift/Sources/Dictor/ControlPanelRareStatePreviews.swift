import AppKit

// Состояния окна, которые в обычной жизни встречаются редко: увидеть их
// картинкой иначе можно, только нарочно доведя до них свою же программу.
// Снимаются вместе с остальными разделами (`--export-history-preview`).

@MainActor
func exportRareWindowStates(panel: DictorControlPanelApp, window: NSWindow,
                            to directory: URL) throws -> Int {
    let settings = panel.settings
    let english = settings.interfaceLanguage == .english
    let savedCorrections = settings.transcriptCorrections
    let savedEntries = settings.recentTranscriptEntries
    let savedLimit = settings.recentTranscriptLimit
    let savedPinned = settings.pinnedTranscripts
    defer {
        settings.transcriptCorrections = savedCorrections
        settings.recentTranscriptEntries = savedEntries
        settings.recentTranscriptLimit = savedLimit
        settings.pinnedTranscripts = savedPinned
        panel.mainHistorySearch = ""
        panel.historyShowsPinnedOnly = false
    }
    var exported = 0

    /// Кадр в обеих темах.
    func shoot(_ name: String) throws {
        for (suffix, appearanceName) in [("light", NSAppearance.Name.aqua),
                                         ("dark", NSAppearance.Name.darkAqua)] {
            window.appearance = NSAppearance(named: appearanceName)
            let view = panel.makeMainWindowView()
            view.frame = NSRect(origin: .zero, size: MAIN_WINDOW_SIZE)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            window.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw SettingsPreviewExportError(message: "no bitmap rep for \(name)-\(suffix)")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw SettingsPreviewExportError(message: "PNG encode failed for \(name)-\(suffix)")
            }
            try png.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"),
                          options: .atomic)
            exported += 1
        }
    }

    // Адрес и подпись вместо одного слова — строка обязана перенестись.
    panel.mainSection = .dictionary
    settings.transcriptCorrections = [
        TranscriptCorrection(source: english ? "my address" : "мой адрес",
                             replacement: english
                                ? "Unit 1204, 1500 West Example Street, Sampleville, Sample Province, A1A 1A1, Canada — ring twice, the front desk will let you in"
                                : "Город Пример, улица Образцовая, дом 15, корпус 2, подъезд 3, этаж 12, квартира 1204 — звоните два раза, консьерж откроет"),
        TranscriptCorrection(source: english
                                ? "a rather long phrase the model hears every single time instead of one short word"
                                : "довольно длинная фраза, которую модель каждый раз слышит вместо одного короткого слова",
                             replacement: "Dictor"),
    ]
    try shoot("dictionary-long")

    // Пусто по разным причинам — и слова разные.
    panel.mainSection = .history
    panel.mainHistorySearch = "zzz"
    try shoot("history-no-match")
    panel.mainHistorySearch = ""
    panel.historyShowsPinnedOnly = true
    settings.pinnedTranscripts = []
    try shoot("history-no-pinned")
    panel.historyShowsPinnedOnly = false
    settings.recentTranscriptEntries = []
    settings.recentTranscriptLimit = .off
    try shoot("history-off")
    panel.mainSection = .today
    try shoot("today-history-off")
    return exported
}
