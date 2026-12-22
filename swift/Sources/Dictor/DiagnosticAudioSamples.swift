import AppKit
import FluidAudio

// Записи диктовок для разбора ошибок распознавания.
//
// Обычно звук не живёт дольше текста. Но «модель иногда выдаёт бред» нельзя
// разобрать по тексту: нужен тот самый звук, который можно прогнать через
// `--transcribe-file` на другой модели или другой обработке. Поэтому по
// явному включению (`defaults write com.raul.dictor
// diagnostic_audio_samples_v1 -int 100`) служба хранит последние N записей —
// ровно то, что получила модель (16 кГц, моно), — и рядом JSON: сырой текст
// модели, текст после правок, вставленный текст, режим микрофона.
// По умолчанию выключено. Пока записи есть — включены они или остались после
// выключения, — раздел «Что уходит с этого Mac» говорит об этом вместо
// «удаляется»: факт там не имеет права врать.
//
// Сами по себе файлы не стираются и после выключения: их собирали нарочно, и
// вернуть их нельзя. Убирает их только «Стереть историю…», предупредив.

enum DiagnosticAudioSamples {
    static let defaultsKey = "diagnostic_audio_samples_v1"
    static let directoryName = "AudioSamples"
    static let maximumCount = 1000

    /// Сколько записей хранить; 0 — выключено.
    static func keptCount(defaults: UserDefaults = Settings.shared.defaults) -> Int {
        min(max(defaults.integer(forKey: defaultsKey), 0), maximumCount)
    }

    static func directory() throws -> URL {
        let url = try dictorApplicationSupportDirectory()
            .appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Папка для окна: посмотреть, что в ней, и стереть. В отличие от
    /// `directory()`, не создаёт её. Самотестам и снимкам экранов настоящая
    /// папка не достаётся вовсе — в ней записи человека.
    static func storedFolder(
        arguments: [String] = Array(CommandLine.arguments.dropFirst())
    ) -> URL? {
        guard !Settings.usesScratchStore(arguments: arguments) else { return nil }
        return (try? dictorApplicationSupportDirectory())?
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// Имена записей без расширения. Текст лежит в JSON, поэтому запись без
    /// звука — тоже запись.
    private static func storedNames(in folder: URL) -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(files.filter { $0.hasSuffix(".wav") || $0.hasSuffix(".json") }
            .map { ($0 as NSString).deletingPathExtension })
    }

    static func storedCount(in folder: URL?) -> Int {
        folder.map { storedNames(in: $0).count } ?? 0
    }

    static func removeAll(in folder: URL?) {
        guard let folder else { return }
        prune(folder, keep: 0)
        let left = storedCount(in: folder)
        log(left == 0 ? "diagnostic audio samples erased"
                      : "diagnostic audio samples: \(left) could not be erased")
    }

    /// Строка «Аудио после распознавания»: подпись и ответ.
    static func retentionFact(keptCount: Int, storedCount: Int,
                              language: InterfaceLanguage) -> (subtitle: String, value: String) {
        func t(_ russian: String, _ english: String) -> String {
            localizedText(russian, english, language: language)
        }
        let kept = t("хранятся", "kept")
        if keptCount > 0 {
            return (t("Включены записи для диагностики: звук и текст последних \(keptCount) диктовок лежат в Application Support/Dictor/AudioSamples",
                      "Diagnostic recordings are on: the sound and text of the latest \(keptCount) dictations are kept in Application Support/Dictor/AudioSamples"),
                    kept)
        }
        if storedCount > 0 {
            // Глагол согласуется вместе со словом: «лежит 2 записи» — ошибка.
            let recordings = "\(pluralizeRU(storedCount, "лежит", "лежат", "лежит")) \(storedCount) \(pluralizeRU(storedCount, "прежняя запись", "прежние записи", "прежних записей"))"
            return (t("Записи для диагностики выключены, но в Application Support/Dictor/AudioSamples \(recordings) — звук и текст. Убрать: «Стереть историю…»",
                      "Diagnostic recordings are off, but \(storedCount == 1 ? "1 earlier one is" : "\(storedCount) earlier ones are") still in Application Support/Dictor/AudioSamples, sound and text. To remove: “Erase history…”"),
                    kept)
        }
        return (t("На время обработки на диске живёт страховочный журнал. При сбое он остаётся, чтобы вернуть диктовку",
                  "A crash-recovery journal lives on disk while a dictation is handled. After a failure it stays so the dictation can be recovered"),
                t("удаляется", "deleted"))
    }

    struct Metadata: Codable, Equatable {
        let createdAt: Date
        let audioSeconds: Double
        let inputChannels: Int?
        let language: String
        let rawText: String
        let processedText: String
        let insertedText: String
        /// Сколько отсчётов распознали на паузе: по этому числу случай
        /// повторяется на сохранённом звуке. nil — обычный проход.
        var earlySampleCount: Int? = nil
    }

    /// Вызов из пути диктовки: ничего не делает, пока не включено, и пишет
    /// на диск не на главном потоке.
    static func saveIfEnabled(samples: [Float], audioSeconds: Double, inputChannels: Int?,
                              language: DictationLanguage, rawText: String,
                              processedText: String, insertedText: String,
                              earlySampleCount: Int?) {
        let keep = keptCount()
        guard keep > 0 else { return }
        let metadata = Metadata(createdAt: Date(), audioSeconds: audioSeconds,
                                inputChannels: inputChannels, language: language.rawValue,
                                rawText: rawText, processedText: processedText,
                                insertedText: insertedText,
                                earlySampleCount: earlySampleCount)
        Task.detached(priority: .utility) {
            save(samples: samples, metadata: metadata, keep: keep)
        }
    }

    /// Пишет запись и убирает лишние старые. Ошибка не мешает диктовке:
    /// это диагностика, а не часть пути текста.
    static func save(samples: [Float], metadata: Metadata, keep: Int,
                     in directory: URL? = nil) {
        guard keep > 0, !samples.isEmpty else { return }
        do {
            let folder = try directory ?? self.directory()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
            let base = formatter.string(from: metadata.createdAt)
            try wavData(samples: samples, sampleRate: Int(SAMPLE_RATE))
                .write(to: folder.appendingPathComponent(base + ".wav"), options: .atomic)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(metadata)
                .write(to: folder.appendingPathComponent(base + ".json"), options: .atomic)
            prune(folder, keep: keep)
        } catch {
            log("diagnostic audio sample not saved: \(error.localizedDescription)")
        }
    }

    /// Имена начинаются с даты, поэтому порядок по имени — порядок по
    /// времени.
    static func prune(_ folder: URL, keep: Int) {
        for base in storedNames(in: folder).sorted().dropLast(keep) {
            for ext in ["wav", "json"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(base + "." + ext))
            }
        }
    }

    /// 16-битный PCM WAV: его читает и `--transcribe-file`, и любой плеер.
    static func wavData(samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1))
        append(UInt16(1)); append(UInt32(sampleRate)); append(UInt32(sampleRate * 2))
        append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(byteCount))
        data.reserveCapacity(data.count + byteCount)
        for sample in samples {
            let clamped = sample.isFinite ? max(-1, min(1, sample)) : 0
            append(Int16(clamped * Float(Int16.max)))
        }
        return data
    }
}

#if DEBUG
extension DictorSelfTest {
    static func testDiagnosticAudioSamples() throws {
        let defaults = UserDefaults(suiteName: "com.raul.dictor.selftest.samples")!
        defaults.removePersistentDomain(forName: "com.raul.dictor.selftest.samples")
        try expect(DiagnosticAudioSamples.keptCount(defaults: defaults), equals: 0,
                   "diagnostic audio samples must be off by default")
        defaults.set(5000, forKey: DiagnosticAudioSamples.defaultsKey)
        try expect(DiagnosticAudioSamples.keptCount(defaults: defaults),
                   equals: DiagnosticAudioSamples.maximumCount, "the kept count is capped")
        defaults.removePersistentDomain(forName: "com.raul.dictor.selftest.samples")

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictor-samples-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let samples = (0..<1600).map { Float(sin(Double($0) / 10)) * 0.5 }
        for second in 0..<4 {
            let metadata = DiagnosticAudioSamples.Metadata(
                createdAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(second)),
                audioSeconds: 0.1, inputChannels: 3, language: "auto",
                rawText: "Я нажал <unk>Сохранить<unk>.", processedText: "Я нажал «Сохранить».",
                insertedText: "Я нажал «Сохранить».")
            DiagnosticAudioSamples.save(samples: samples, metadata: metadata, keep: 3, in: folder)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        try expect(files.count, equals: 6, "only the newest three recordings (wav + json) are kept")
        guard let wav = files.first(where: { $0.hasSuffix(".wav") }) else {
            throw SelfTestFailure.failed("no wav file written")
        }
        // Запись должна читаться тем же путём, что и в --transcribe-file.
        let readBack = try AudioConverter().resampleAudioFile(folder.appendingPathComponent(wav))
        try expect(readBack.count, equals: samples.count,
                   "a saved sample must read back at 16 kHz with the same length")
        let json = try Data(contentsOf: folder.appendingPathComponent(
            (wav as NSString).deletingPathExtension + ".json"))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let metadata = try decoder.decode(DiagnosticAudioSamples.Metadata.self, from: json)
        try expect(metadata.inputChannels, equals: 3, "metadata keeps the microphone channel count")

        try testDiagnosticSamplesAreErasedOnlyAloud(in: folder, stored: 3)
    }

    /// Записи с текстами переживают выключение, и окно это признаёт; стирает
    /// их «Стереть историю», назвав в предупреждении.
    private static func testDiagnosticSamplesAreErasedOnlyAloud(in folder: URL, stored: Int) throws {
        let missing = folder.appendingPathComponent("no-such-folder", isDirectory: true)
        try expect(DiagnosticAudioSamples.storedCount(in: missing), equals: 0,
                   "a folder that was never created holds nothing")
        DiagnosticAudioSamples.removeAll(in: missing)
        try expect(FileManager.default.fileExists(atPath: missing.path), equals: false,
                   "looking at the recordings must not create the folder")
        try expect(DiagnosticAudioSamples.storedCount(in: folder), equals: stored,
                   "a recording and its text count once")
        // Настоящая папка человека не достаётся ни тесту, ни снимку экрана.
        try expect(DiagnosticAudioSamples.storedFolder(), equals: nil,
                   "a self-test must not see the person's own recordings")
        try expect(DiagnosticAudioSamples.storedFolder(arguments: [])?.lastPathComponent,
                   equals: DiagnosticAudioSamples.directoryName, "the window sees the real folder")

        for language in [InterfaceLanguage.russian, .english] {
            let gone = DiagnosticAudioSamples.retentionFact(keptCount: 0, storedCount: 0, language: language)
            let left = DiagnosticAudioSamples.retentionFact(keptCount: 0, storedCount: stored, language: language)
            let on = DiagnosticAudioSamples.retentionFact(keptCount: 5, storedCount: 0, language: language)
            try expect(left.value == gone.value, equals: false,
                       "switched off with files left, the window must not say «deleted»")
            try expect(left.value, equals: on.value, "what is on disk is «kept»")
            try expect(left.subtitle.contains("\(stored) ") && left.subtitle.contains("AudioSamples"), equals: true,
                       "the fact names how many recordings are left and where")
        }
        for (count, expected) in [(1, "лежит 1 прежняя запись"), (3, "лежат 3 прежние записи"),
                                  (5, "лежит 5 прежних записей"), (12, "лежит 12 прежних записей"),
                                  (22, "лежат 22 прежние записи")] {
            let subtitle = DiagnosticAudioSamples.retentionFact(
                keptCount: 0, storedCount: count, language: .russian).subtitle
            try expect(subtitle.contains("AudioSamples \(expected) —"), equals: true,
                       "the verb must agree with the number: \(subtitle)")
        }

        try MainActor.assumeIsolated {
            let settings = Settings.shared
            let savedEntries = settings.recentTranscriptEntries
            let savedPins = settings.pinnedTranscripts
            defer {
                settings.recentTranscriptEntries = savedEntries
                settings.pinnedTranscripts = savedPins
            }
            let panel = DictorControlPanelApp()
            @MainActor func announces(_ alert: NSAlert) -> Bool {
                alert.informativeText.contains(panel.t("записи для диагностики", "diagnostic recordings"))
            }
            @MainActor func fill() {
                settings.recentTranscriptEntries = [TranscriptHistoryEntry(text: "запись")]
                settings.pinnedTranscripts = ["запись"]
            }

            panel.diagnosticSamplesFolder = missing
            try expect(announces(panel.makeEraseHistoryAlert(recordings: 0)), equals: false,
                       "with no recordings the warning does not mention them")
            // О записях не предупредили — их не трогают.
            panel.diagnosticSamplesFolder = folder
            fill()
            panel.eraseHistory(withRecordings: false)
            try expect(DiagnosticAudioSamples.storedCount(in: folder), equals: stored,
                       "recordings the warning did not name must survive")
            try expect(settings.recentTranscriptEntries.isEmpty && settings.pinnedTranscripts.isEmpty,
                       equals: true, "the history itself is erased")

            try expect(announces(panel.makeEraseHistoryAlert(recordings: stored)), equals: true,
                       "the warning names the recordings it is about to erase")
            fill()
            panel.eraseHistory(withRecordings: true)
            try expect(try FileManager.default.contentsOfDirectory(atPath: folder.path), equals: [],
                       "the confirmed erase leaves neither sound nor text behind")
            try expect(settings.recentTranscriptEntries.isEmpty, equals: true,
                       "the history itself is erased")
        }
    }
}
#endif
