import Foundation

#if DEBUG
extension DictorSelfTest {
    /// Где лежат настройки и что с ними делает запись истории.
    static func testSettingsStore() throws {
        try testScratchStoreIsUsedOnlyByToolsThatFakeData()
    }

    /// Снимок экрана и самотест не трогают настоящие настройки, а служба,
    /// окно и инструменты, которым нужны настоящие, их видят.
    private static func testScratchStoreIsUsedOnlyByToolsThatFakeData() throws {
        for argument in ["--self-test", "--export-settings-preview", "--export-history-preview",
                         "--export-onboarding-preview", "--export-popover-preview",
                         "--export-update-preview", "--export-status-preview",
                         "--export-capsule-preview", RECORDING_HUD_EXPORT_ARGUMENT] {
            try expect(Settings.usesScratchStore(arguments: [argument, "/tmp/x"]), equals: true,
                       "\(argument) fakes data and must not see the real settings")
        }
        for arguments in [[], [AGENT_ARGUMENT], ["--update-progress", "1.0"],
                          ["--transcribe-file", "auto"], ["--time-main-window"],
                          ["--early-transcription-check"], ["--correct-texts"],
                          ["--live-text-race"], ["--hotkey-stall-test"],
                          ["/tmp/x", "--self-test"]] {
            try expect(Settings.usesScratchStore(arguments: arguments), equals: false,
                       "\(arguments) works with the real settings")
        }

        // И сам этот запуск: запись через общие настройки не доходит до
        // хранилища программы.
        let key = Settings.keyRecentTranscriptEntries
        let settings = Settings.shared
        let saved = settings.recentTranscriptEntries
        defer { settings.recentTranscriptEntries = saved }
        let before = UserDefaults.standard.data(forKey: key)
        settings.recentTranscriptEntries = [TranscriptHistoryEntry(text: "образец самотеста")]
        try expect(settings.recentTranscriptEntries.map(\.text), equals: ["образец самотеста"],
                   "the scratch store must hold what was written")
        try expect(UserDefaults.standard.data(forKey: key) == before, equals: true,
                   "a self-test wrote into the app's own settings")
    }
}
#endif
