import Foundation

#if DEBUG
extension DictorSelfTest {
    /// Где лежат настройки и что с ними делает запись истории.
    static func testSettingsStore() throws {
        try testScratchStoreIsUsedOnlyByToolsThatFakeData()
        try testUnreadableHistoryIsNeverOverwritten()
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

    /// Чистое хранилище для истории: им пользуются сразу два `Settings` —
    /// служба и окно.
    static func withHistoryStore(_ body: (UserDefaults) throws -> Void) throws {
        let name = "com.raul.dictor.selftest.history"
        guard let defaults = UserDefaults(suiteName: name) else {
            throw SelfTestFailure.failed("no isolated store for history")
        }
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    /// Архив, который не разобрался, читается как пустой. Следующая диктовка
    /// записывала поверх него архив из одной записи.
    private static func testUnreadableHistoryIsNeverOverwritten() throws {
        try withHistoryStore { defaults in
            let key = Settings.keyRecentTranscriptEntries
            let settings = Settings(defaults: defaults)
            let entry = TranscriptHistoryEntry(text: "новая диктовка", createdAt: Date())
            settings.recentTranscriptEntries = [entry]
            guard let whole = defaults.data(forKey: key) else {
                throw SelfTestFailure.failed("the archive was not written")
            }
            try expect(settings.storedHistoryIsUnreadable(), equals: false, "a fresh archive is readable")

            let broken = whole.dropLast(3)
            defaults.set(Data(broken), forKey: key)
            try expect(settings.storedHistoryIsUnreadable(), equals: true, "a cut archive is noticed")
            try expect(settings.recentTranscriptEntries.isEmpty, equals: true,
                       "a cut archive reads as empty — that is the trap")
            settings.recentTranscriptEntries = [entry] + settings.recentTranscriptEntries
            try expect(defaults.data(forKey: key) == Data(broken), equals: true,
                       "a new dictation must not replace an archive that can't be read")

            defaults.set("not an archive", forKey: key)
            settings.recentTranscriptEntries = [entry]
            try expect(defaults.string(forKey: key), equals: "not an archive",
                       "a value of another type is left alone as well")

            settings.recentTranscriptEntries = []
            try expect(defaults.object(forKey: key) == nil, equals: true,
                       "an explicit erase still erases it")
            settings.recentTranscriptEntries = [entry]
            try expect(settings.recentTranscriptEntries, equals: [entry],
                       "after the erase the history works again")
        }
    }
}
#endif
