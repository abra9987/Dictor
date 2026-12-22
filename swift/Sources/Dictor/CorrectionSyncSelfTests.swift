import Foundation

#if DEBUG
extension DictorSelfTest {
    /// Один Mac из пары: те же шаги, что делает служба в AppCorrectionSync, но
    /// словарь лежит в памяти, а не в настройках.
    private struct SyncMac {
        let url: URL
        var words: [TranscriptCorrection]
        var sync: CorrectionSyncState
        var overLimit = false

        init(url: URL, words: [TranscriptCorrection], stored: CorrectionSyncBaseline? = nil) {
            self.url = url
            self.words = words
            sync = CorrectionSyncState(path: url.path, stored: stored)
        }

        /// Служба перезапустилась: в памяти не осталось ничего, база — из
        /// настроек, то есть через JSON.
        mutating func restart() throws {
            let stored = try sync.storedBaseline.map {
                try JSONDecoder().decode(CorrectionSyncBaseline.self, from: JSONEncoder().encode($0))
            }
            sync = CorrectionSyncState(path: url.path, stored: stored)
        }

        /// Срабатывание таймера.
        mutating func scan() throws {
            guard let fingerprint = correctionSyncFingerprint(for: url) else { return }
            if fingerprint == sync.fingerprint {
                if sync.hasUnsentChanges(local: words) { try send() }
                return
            }
            let remote = try TranscriptCorrectionsTransfer.read(from: url)
            var stored = words
            let outcome = try sync.apply(loaded: remote, fingerprint: fingerprint,
                                         local: words, store: { stored = $0; return $0 })
            words = stored
            switch outcome {
            case .applied(let needsWriteBack, _): if needsWriteBack { try send() }
            case .overLimit: overLimit = true
            }
        }

        /// Тик наблюдателя настроек. `true` — служба увидела правку и пишет файл.
        mutating func tick() throws -> Bool {
            guard sync.noticesEdit(in: words) else { return false }
            try send()
            return true
        }

        @discardableResult
        mutating func send() throws -> CorrectionSyncState.WriteOutcome {
            var stored = words
            let outcome = try sync.write(local: words, to: url, store: { stored = $0; return $0 })
            words = stored
            return outcome
        }

        var sources: Set<String> { Set(words.map(\.source)) }
    }

    /// Словарь на двух Mac через общий файл. Каждый случай — потерянное слово:
    /// раньше файл или словарь целиком затирал другую сторону.
    static func testDictionarySync() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictor-dictionary-sync-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        var fileNumber = 0
        func word(_ source: String, _ replacement: String? = nil) -> TranscriptCorrection {
            TranscriptCorrection(source: source, replacement: replacement ?? source.uppercased())
        }
        /// Два Mac, у которых уже всё одинаково.
        func pair(_ words: [TranscriptCorrection]) throws -> (SyncMac, SyncMac, URL) {
            fileNumber += 1
            let url = directory.appendingPathComponent("pair-\(fileNumber).\(CORRECTIONS_FILE_EXTENSION)")
            try TranscriptCorrectionsTransfer.write(words, to: url)
            var a = SyncMac(url: url, words: words), b = SyncMac(url: url, words: words)
            try a.scan()
            try b.scan()
            return (a, b, url)
        }
        func file(_ url: URL) throws -> Set<String> {
            Set(try TranscriptCorrectionsTransfer.read(from: url).map(\.source))
        }

        // Запуск: слово добавили при выключенной службе, до файла оно не дошло.
        do {
            var (a, b, url) = try pair([word("a")])
            b.words.append(word("c"))
            try b.send()
            a.words.append(word("b"))
            try a.restart()
            try a.scan()
            try expect(a.sources, equals: ["a", "b", "c"], "startup keeps the word the file never got")
            try expect(try file(url), equals: ["a", "b", "c"], "and sends it to the file")
            try b.scan()
            try expect(b.sources, equals: ["a", "b", "c"], "the other Mac gets it")
        }

        // Первая правка раньше первого чтения файла.
        do {
            var (a, b, url) = try pair([word("a")])
            b.words.append(word("c"))
            try b.send()
            try a.restart()
            a.words.append(word("b"))
            try expect(try a.send(), equals: .reconcileFirst,
                       "an unread file must not be overwritten by the first edit")
            try expect(try file(url), equals: ["a", "c"], "the other Mac's word is still in the file")
            // Правка идёт с главного потока, а файл iCloud может быть ещё не
            // скачан: открыть его здесь — остановить клавиши и капсулу.
            var reads = 0
            let outcome = try a.sync.write(local: a.words, to: url,
                                           readFingerprint: { reads += 1; return correctionSyncFingerprint(for: $0) },
                                           store: { $0 })
            try expect(outcome, equals: .reconcileFirst, "the background scan reads the file first")
            try expect(reads, equals: 0, "the first edit must not open the unread file on the main thread")
            try a.scan()
            try expect(try file(url), equals: ["a", "b", "c"], "reading the file first joins both edits")
        }

        // Запись не удалась, а следом пришла чужая правка.
        do {
            var (a, b, url) = try pair([word("a")])
            a.words.append(word("b"))
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            var failures: [String] = []
            for _ in 0..<3 {
                do { try a.send() } catch { failures.append(correctionSyncErrorKey(error)) }
            }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try expect(failures.count, equals: 3, "the folder really refused the write")
            // Повтор идёт раз в 4 с: одна и та же ошибка — одна строка в логе.
            try expect(Set(failures).count, equals: 1, "a repeated failure must be recognised as the same one")
            var alone = a
            b.words.append(word("c"))
            try b.send()
            try a.scan()
            try expect(a.sources, equals: ["a", "b", "c"], "a failed write must not cost the word")
            try expect(try file(url), equals: ["a", "b", "c"], "the word goes out with the next change")
            // Чужих правок нет — повторяет сам.
            try TranscriptCorrectionsTransfer.write([word("a")], to: url)
            alone.sync = CorrectionSyncState(path: url.path, stored: .init(path: url.path, corrections: [word("a")]))
            alone.words = [word("a")]
            try alone.scan()
            alone.words.append(word("b"))
            try alone.scan()
            try expect(try file(url), equals: ["a", "b"], "the timer retries an unsent edit on its own")
        }

        // Обратная запись после чтения не удалась: слово остаётся неотправленным.
        do {
            var (a, b, url) = try pair([word("a")])
            a.words.append(word("b"))
            b.words.append(word("c"))
            try b.send()
            var stored = a.words
            let fingerprint = correctionSyncFingerprint(for: url)!
            _ = try a.sync.apply(loaded: b.words, fingerprint: fingerprint, local: a.words, store: { stored = $0; return $0 })
            a.words = stored
            try expect(a.sync.hasUnsentChanges(local: a.words), equals: true,
                       "until the write-back succeeds the word counts as unsent")
            try a.restart()
            try a.scan()
            try expect(try file(url), equals: ["a", "b", "c"], "even a restart does not lose it")
        }

        // Удалили на другом Mac — удаляется и здесь, в том числе после запуска.
        do {
            var (a, b, url) = try pair([word("a"), word("b")])
            b.words.removeAll { $0.source == "b" }
            try b.send()
            var restarted = a
            try a.scan()
            try expect(a.sources, equals: ["a"], "a word deleted elsewhere goes away here")
            try restarted.restart()
            try restarted.scan()
            try expect(restarted.sources, equals: ["a"], "the saved baseline honours it after a restart too")
            try expect(try file(url), equals: ["a"], "and the word is not written back")
            // Удалили здесь, пока служба стояла.
            a.words = []
            try a.restart()
            try a.scan()
            try expect(try file(url), equals: [], "a deletion made while the service was down reaches the file")
        }

        // Базы нет (первый запуск после обновления, другой файл): объединение.
        do {
            let url = directory.appendingPathComponent("no-base.\(CORRECTIONS_FILE_EXTENSION)")
            try TranscriptCorrectionsTransfer.write([word("c"), word("same", "file")], to: url)
            let foreign = CorrectionSyncBaseline(path: "/tmp/other", corrections: [word("b"), word("c")])
            var a = SyncMac(url: url, words: [word("b"), word("same", "mac")], stored: foreign)
            try expect(a.sync.baseline == nil, equals: true, "the baseline of another file is not used")
            try a.scan()
            try expect(a.sources, equals: ["b", "c", "same"], "without a baseline both sides are kept")
            try expect(a.words.first { $0.source == "same" }?.replacement, equals: "file",
                       "one word spelled two ways comes from the file")
            try expect(try file(url), equals: ["b", "c", "same"], "the file gets the union")
        }

        // Полученное не пишется обратно, даже если порядок слов другой:
        // иначе два Mac перекидывали бы файл друг другу без конца.
        do {
            var (a, b, url) = try pair([word("a"), word("b")])
            b.words = [word("c"), word("b"), word("a")]
            try b.send()
            a.words.reverse()
            let before = try Data(contentsOf: url)
            try a.scan()
            try a.scan()
            try expect(try Data(contentsOf: url) == before, equals: true, "a received change must not be echoed")
            try expect(a.sources, equals: ["a", "b", "c"], "and it did arrive")
        }

        // То же с тиком настроек, который и писал файл обратно: полученное —
        // не правка из окна, а настоящая правка в файл уходит.
        do {
            var (a, b, url) = try pair([word("a")])
            try expect(try a.tick(), equals: false, "the first tick only remembers the dictionary")
            b.words.append(word("b"))
            try b.send()
            try a.scan()
            try expect(a.sources, equals: ["a", "b"], "the other Mac's word arrived")
            try expect(try a.tick(), equals: false, "a word received from the file is not an edit made here")
            // Обе стороны сразу: запись сливает словарь с файлом и сохраняет
            // уже другой список — и он не правка.
            b.words.append(word("c"))
            try b.send()
            a.words.append(word("d"))
            try expect(try a.tick(), equals: true, "an edit made in the window goes out")
            try expect(a.sources, equals: ["a", "b", "c", "d"], "joined with the other Mac's word")
            try expect(try file(url), equals: a.sources, "the file has both")
            try expect(try a.tick(), equals: false, "the joined dictionary is not one more edit")
        }

        // Больше предела вместе: не трогаем ни словарь, ни файл.
        do {
            let full = (0..<MAX_TRANSCRIPT_CORRECTIONS).map { word("w\($0)") }
            var (a, b, url) = try pair(Array(full.dropLast()))
            b.words.append(word("theirs"))
            try b.send()
            a.words.append(word("mine"))
            var startup = a
            guard case .overLimit = try a.send() else {
                throw SelfTestFailure.failed("an edit over the limit must stop instead of trimming the file")
            }
            try startup.restart()
            try startup.scan()
            try expect(startup.overLimit, equals: true, "the same at startup")
            try expect(startup.sources.contains("mine") && a.sources.contains("mine"), equals: true,
                       "this Mac keeps its word")
            try expect(try file(url).contains("theirs"), equals: true, "the file keeps the other one")
        }

        // Одно слово изменили с двух сторон, удаление против правки.
        func reconcile(_ local: [TranscriptCorrection], _ remote: [TranscriptCorrection])
            -> CorrectionSyncReconciliation {
            reconciledCorrectionsForSync(base: [word("x", "old")], local: local, remote: remote)
        }
        try expect(reconcile([word("x", "mac")], [word("x", "file")]),
                   equals: .merged([word("x", "file")], needsWriteBack: false, conflicts: 1),
                   "a word edited on both sides stays, as the file has it")
        try expect(reconcile([], [word("x", "file")]),
                   equals: .merged([word("x", "file")], needsWriteBack: false, conflicts: 1),
                   "a word edited elsewhere survives a local deletion")
        try expect(reconcile([word("x", "mac")], []),
                   equals: .merged([word("x", "mac")], needsWriteBack: true, conflicts: 1),
                   "a word edited here survives a deletion elsewhere")

        // Словарь этого Mac не читается: файл его восстанавливает.
        do {
            var (a, _, url) = try pair([word("a"), word("b")])
            try a.restart()
            var stored: [TranscriptCorrection] = []
            let outcome = try a.sync.apply(loaded: a.words, fingerprint: correctionSyncFingerprint(for: url)!,
                                           local: nil, store: { stored = $0; return $0 })
            try expect(outcome, equals: .applied(needsWriteBack: false, conflicts: 0),
                       "an unreadable dictionary must not look like a deletion of every word")
            try expect(stored, equals: a.words, "it is restored from the file")
        }

        func refusal(_ code: Int) -> NSError {
            NSError(domain: NSCocoaErrorDomain, code: code,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: 13)])
        }
        // Обе живы одновременно — иначе второй могла бы достаться память первой.
        let first = refusal(513), second = refusal(513)
        try expect("\(first)" != "\(second)", equals: true,
                   "the full text differs every time, so it cannot be the key")
        try expect(correctionSyncErrorKey(first), equals: correctionSyncErrorKey(second),
                   "the same refusal is the same error whatever is nested in it")
        try expect(correctionSyncErrorKey(refusal(513)) != correctionSyncErrorKey(refusal(640)), equals: true,
                   "a full disk after a refusal is news")

        // Писать, не читая, можно только в файл, которого точно нет.
        let missing = directory.appendingPathComponent("missing.\(CORRECTIONS_FILE_EXTENSION)")
        try expect(correctionSyncFileMayExist(at: missing), equals: false, "a missing file is missing")
        try Data().write(to: directory.appendingPathComponent(".\(missing.lastPathComponent).icloud"))
        try expect(correctionSyncFileMayExist(at: missing), equals: true,
                   "a file iCloud has not downloaded yet does exist")
        let mark = CorrectionSyncFileFingerprint(modifiedAt: nil, size: 1, sha256: "a")
        try expect(correctionSyncWritePlan(fileMayExist: true, known: mark, current: nil),
                   equals: .reconcileFirst, "an unreadable file must not be overwritten")
        try expect(correctionSyncWritePlan(fileMayExist: false, known: mark, current: nil),
                   equals: .writeDirectly, "a deleted file is created again by the next edit")
        try testStopAlertKeepsMainQueueAlive()
    }

    /// Окно «синхронизация остановлена» приходит из фоновой проверки, то есть
    /// из задания главной очереди. Настоящего окна здесь нет — вместо него
    /// такой же вложенный цикл, а вместо нажатия клавиши — задание в очередь.
    private static func testStopAlertKeepsMainQueueAlive() throws {
        @MainActor final class Probe {
            var fromQueueJob: Bool?
            var fromHelper: Bool?
            func hotkeyArrivesDuringModalLoop() -> Bool {
                var arrived = false
                DispatchQueue.main.async { arrived = true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                return arrived
            }
        }
        try MainActor.assumeIsolated {
            let probe = Probe()
            Task { @MainActor in
                probe.fromQueueJob = probe.hotkeyArrivesDuringModalLoop()
                performOutsideMainQueue { probe.fromHelper = probe.hotkeyArrivesDuringModalLoop() }
            }
            let deadline = Date().addingTimeInterval(3)
            while probe.fromHelper == nil, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            try expect(probe.fromQueueJob, equals: false,
                       "a window opened right in the scan's job would hold the hotkeys")
            try expect(probe.fromHelper, equals: true, "outside the queue the hotkeys keep arriving")
        }
    }
}
#endif
