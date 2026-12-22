import Foundation

#if DEBUG
extension DictorSelfTest {
    /// Где лежат настройки и что с ними делает запись истории.
    static func testSettingsStore() throws {
        try testScratchStoreIsUsedOnlyByToolsThatFakeData()
        try testUnreadableHistoryIsNeverOverwritten()
        try testNothingPromisesHistoryThatKeptNothing()
        try testNewDictationIsPrependedWithoutReencoding()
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
            try expect(settings.prependTranscriptEntry(entry), equals: nil,
                       "the dictation path must report that nothing was kept")
            try expect(defaults.data(forKey: key) == Data(broken), equals: true,
                       "the dictation path leaves the unreadable archive alone")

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

    /// «История» включена, но архив не читается: автостоп, потеря разрешения и
    /// Esc обещали текст в «Истории», где его нет, и стирали журнал звука.
    /// Идёт через службу, а не через одни настройки: дыра была между ними.
    private static func testNothingPromisesHistoryThatKeptNothing() throws {
        try MainActor.assumeIsolated {
            let app = DictorApp()
            let settings = app.settings, defaults = app.settings.defaults
            let key = Settings.keyRecentTranscriptEntries
            let savedArchive = defaults.object(forKey: key)
            let savedLimit = settings.recentTranscriptLimit
            // Не через `recentTranscriptEntries`: поверх битого архива он не пишет.
            defer {
                defaults.set(savedArchive, forKey: key)
                settings.recentTranscriptLimit = savedLimit
            }
            // Буфер обмена здесь поддельный: настоящий — человека.
            @MainActor func outcome(clipboardWorks: Bool) -> (DictationRecoveryOutcome, copies: Int) {
                var copies = 0
                let stored = app.addToHistory("прерванная диктовка", transcriptionDurationSeconds: nil,
                                              rebuildMenuAfterPersisting: false)
                let result = recoveredTextOutcome(stored: stored, copy: {
                    copies += 1
                    return settings.historyKeepsNothing() && clipboardWorks
                })
                return (result, copies)
            }

            settings.recentTranscriptLimit = DEFAULT_RECENT_TRANSCRIPT_LIMIT
            defaults.removeObject(forKey: key)
            let kept = outcome(clipboardWorks: true)
            try expect(kept.0, equals: .savedToHistory, "a readable history keeps the text")
            try expect(kept.copies, equals: 0, "a stored text must not touch the clipboard")
            try expect(settings.recentTranscriptEntries.map(\.text), equals: ["прерванная диктовка"],
                       "«saved» means it is really there")
            try expect(settings.historyKeepsNothing(), equals: false, "and messages may point at History")

            // Спасённая после сбоя — на место по времени, обычная — всегда
            // первой, даже если часы перевели назад.
            let now = Date()
            func aged(_ text: String, hours: Double) -> TranscriptHistoryEntry {
                TranscriptHistoryEntry(text: text, transcriptionDurationSeconds: nil,
                                       createdAt: now.addingTimeInterval(-hours * 3600))
            }
            settings.recentTranscriptEntries = [aged("18:00", hours: -5), aged("17:00", hours: 1)]
            app.addToHistory("10:00", transcriptionDurationSeconds: nil, rebuildMenuAfterPersisting: false,
                             recoveredFrom: now.addingTimeInterval(-8 * 3600))
            app.addToHistory("новая", transcriptionDurationSeconds: nil, rebuildMenuAfterPersisting: false)
            app.addToHistory("17:30", transcriptionDurationSeconds: nil, rebuildMenuAfterPersisting: false,
                             recoveredFrom: now.addingTimeInterval(-1800))
            try expect(settings.recentTranscriptEntries.map(\.text),
                       equals: ["новая", "18:00", "17:30", "17:00", "10:00"],
                       "history stays newest first")

            let broken = Data("[{\"text\":\"старая\"".utf8)
            for limit in [DEFAULT_RECENT_TRANSCRIPT_LIMIT, .off] {
                settings.recentTranscriptLimit = limit
                defaults.set(broken, forKey: key)
                try expect(outcome(clipboardWorks: true).0, equals: .copiedToClipboard,
                           "history \(limit), unreadable: the text goes to the clipboard")
                try expect(outcome(clipboardWorks: false).0, equals: .failed,
                           "history \(limit), unreadable, no clipboard: nobody may call it saved")
                try expect(defaults.data(forKey: key) == broken, equals: true,
                           "the unreadable archive stays as it is")
                let message = pasteNeverReadMessage(keptInClipboard: true,
                                                    historyOff: settings.historyKeepsNothing(),
                                                    language: .russian)
                try expect(message.contains("Истори"), equals: false,
                           "history \(limit), unreadable: «\(message)» promises a text that is not there")
            }
        }
    }

    /// Быстрая запись обязана давать архив, который читается ровно так же, как
    /// записанный целиком, — и не возвращать того, что стёрто в окне.
    private static func testNewDictationIsPrependedWithoutReencoding() throws {
        let key = Settings.keyRecentTranscriptEntries
        let base = Date(timeIntervalSince1970: 1_800_000_000.123)
        let timing = ASRTimingBreakdown(totalSeconds: 0.295, workerQueueSeconds: 0.001,
                                        decoderPreparationSeconds: 0.002, fluidCallSeconds: 0.29,
                                        fluidProcessingSeconds: 1.0 / 3)
        let texts = ["Он сказал: «\"да\"» — и всё\\", "строка\nещё строка\tс табом", "🙂 e\u{301} й\u{306}",
                     "a/b \u{2028} \u{7f} \u{1}", "}]", "[{", "обычная диктовка"]
        let old = (0..<300).map { index -> TranscriptHistoryEntry in
            let seconds: Double? = index % 3 == 0 ? nil : Double(index) / 7
            let createdAt: Date? = index % 5 == 0 ? nil : base.addingTimeInterval(Double(-index) / 3)
            return TranscriptHistoryEntry(text: "\(texts[index % texts.count]) \(index)",
                                          transcriptionDurationSeconds: seconds,
                                          asrTiming: index % 2 == 0 ? timing : nil,
                                          createdAt: createdAt)
        }

        // Читает другой процесс: своего кэша у него нет.
        func stored(_ defaults: UserDefaults) -> [TranscriptHistoryEntry] {
            Settings(defaults: defaults).recentTranscriptEntries
        }

        for (index, text) in (texts + ["  края\n"]).enumerated() {
            let entry = TranscriptHistoryEntry(text: text,
                                               transcriptionDurationSeconds: index % 2 == 0 ? 0.1 : nil,
                                               asrTiming: index % 2 == 0 ? nil : timing,
                                               createdAt: base.addingTimeInterval(Double(index)))
            var slow: [TranscriptHistoryEntry] = []
            try withHistoryStore { defaults in
                Settings(defaults: defaults).recentTranscriptEntries = [entry] + old
                slow = stored(defaults)
            }
            try withHistoryStore { defaults in
                let agent = Settings(defaults: defaults)
                agent.recentTranscriptEntries = old
                guard let before = defaults.data(forKey: key) else {
                    throw SelfTestFailure.failed("the archive was not written")
                }
                let returned = agent.prependTranscriptEntry(entry)
                let after = defaults.data(forKey: key) ?? Data()
                try expect(after.suffix(before.count - 1) == before.dropFirst(), equals: true,
                           "the old entries must stay byte for byte — otherwise this is the slow path")
                try expect(stored(defaults) == slow, equals: true,
                           "both ways of writing «\(text)» must read back the same")
                try expect(returned == slow, equals: true,
                           "the service must hold exactly what is stored")
                // И чистым JSONDecoder — так архив читает выпущенная 1.15.2.
                try expect(try JSONDecoder().decode([TranscriptHistoryEntry].self, from: after) == slow,
                           equals: true, "the format of the archive has not changed")
            }
        }

        // Байты, к которым дописывать нельзя.
        for bytes in ["", "[]", " [{\"text\":\"a\"}]", "[ {\"text\":\"a\"}]", "[{\"text\":\"a\"}",
                      "[{\"text\":\"a\"}]\n", "{\"text\":\"a\"}", "[{"] {
            try expect(historyArchiveData(prepending: old[0], to: Data(bytes.utf8)) == nil, equals: true,
                       "«\(bytes)» must go through the full rewrite")
        }

        let fresh = TranscriptHistoryEntry(text: "новая", createdAt: base.addingTimeInterval(60))
        // Непривычно записанный, но читаемый архив: записи на месте.
        try withHistoryStore { defaults in
            defaults.set(Data(" [ {\"text\":\"старая\"} ]".utf8), forKey: key)
            _ = Settings(defaults: defaults).prependTranscriptEntry(fresh)
            try expect(stored(defaults).map(\.text), equals: ["новая", "старая"],
                       "a spaced-out archive is kept and rewritten in full")
        }
        // Пустое хранилище и строковый архив прежних версий.
        try withHistoryStore { defaults in
            let agent = Settings(defaults: defaults)
            _ = agent.prependTranscriptEntry(fresh)
            try expect(stored(defaults), equals: [fresh], "the first dictation starts the archive")
            try expect(agent.prependTranscriptEntry(TranscriptHistoryEntry(text: " \n")), equals: nil,
                       "a blank text is not a dictation")
        }
        try withHistoryStore { defaults in
            defaults.set(["вторая", "первая"], forKey: Settings.keyRecentTranscriptHistory)
            _ = Settings(defaults: defaults).prependTranscriptEntry(fresh)
            try expect(stored(defaults).map(\.text), equals: ["новая", "вторая", "первая"],
                       "the archive of an old version survives the first write")
            try expect(defaults.object(forKey: Settings.keyRecentTranscriptHistory) == nil, equals: true,
                       "its string copy is removed as before")
        }

        // Окно — другой процесс: удалило, закрепило, стёрло.
        try withHistoryStore { defaults in
            let agent = Settings(defaults: defaults), window = Settings(defaults: defaults)
            agent.recentTranscriptEntries = Array(old.prefix(3))
            _ = agent.recentTranscriptEntries
            window.recentTranscriptEntries = transcriptHistoryArchive(window.recentTranscriptEntries,
                                                                      removing: 1)
            _ = agent.prependTranscriptEntry(fresh)
            try expect(stored(defaults), equals: [fresh, old[0], old[2]],
                       "an entry deleted in the window must not come back with the next dictation")
            window.pinnedTranscripts = [old[2].text]
            _ = agent.prependTranscriptEntry(fresh)
            try expect(window.pinnedTranscripts, equals: [old[2].text], "a pin is not the service's to touch")
            window.recentTranscriptEntries = []
            window.pinnedTranscripts = []
            _ = agent.prependTranscriptEntry(fresh)
            try expect(stored(defaults), equals: [fresh],
                       "an erased history must not come back with the next dictation")
        }

        // Предел: хвост вытесняется, закреплённое остаётся.
        try withHistoryStore { defaults in
            let agent = Settings(defaults: defaults)
            let limit = TRANSCRIPT_HISTORY_ARCHIVE_MAX_ENTRIES
            agent.pinnedTranscripts = ["запись \(limit - 1)"]
            agent.recentTranscriptEntries = (0..<limit).map { TranscriptHistoryEntry(text: "запись \($0)") }
            _ = agent.prependTranscriptEntry(fresh)
            _ = agent.prependTranscriptEntry(fresh)
            let next = stored(defaults)
            try expect(next.first?.text, equals: Optional("новая"), "the new dictation is on top")
            try expect(next.count, equals: limit + 1, "the limit holds, plus the pinned entry")
            try expect(next.last?.text, equals: Optional("запись \(limit - 1)"),
                       "a pinned entry survives the limit")
            try expect(next.contains { $0.text == "запись \(limit - 2)" }, equals: false,
                       "the oldest entry that is not pinned makes room")
        }
    }
}
#endif
