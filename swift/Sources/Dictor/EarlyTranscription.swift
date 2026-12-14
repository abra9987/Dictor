import AppKit

// MARK: - Распознавание на паузе
//
// Пока клавиша зажата, а человек замолчал, чистовое распознавание начинается
// сразу. Если до отпускания он больше ничего не сказал, текст уже готов и
// вставляется без ожидания; сказал — результат выбрасывается, и всё идёт
// обычным путём. Проба, по умолчанию выключена:
// `defaults write com.raul.dictor early_transcription_enabled_v1 -bool true`.

/// Чем кончилось распознавание на паузе — строка `early=` в журнале.
enum EarlyTranscriptionOutcome: String {
    case off
    /// Паузы не было, или после неё ещё говорили: обычный путь.
    case miss
    /// Текст был готов к отпусканию.
    case hit
    /// Паузу угадали, но распознавание дождались уже после отпускания.
    case waited
}

struct EarlyTranscriptionAttempt {
    /// Сколько отсчётов записи ушло в модель.
    let sampleCount: Int
    let language: DictationLanguage
    let task: Task<CompletedTranscriptionWorkerResult?, Never>
}

enum EarlyTranscriptionTiming {
    static let pollNanoseconds: UInt64 = 50_000_000
    /// Каждый проход распознаёт запись с начала, поэтому длинные диктовки
    /// стоили бы всё дороже. Дальше 30 с — обычный путь.
    static let maximumSeconds: Double = 30
    /// Сколько ждать, пока отпустят остальные клавиши сочетания.
    static let modifierReleaseTimeout: TimeInterval = 0.2
}

extension Settings {
    static let keyEarlyTranscriptionEnabled = "early_transcription_enabled_v1"

    var earlyTranscriptionEnabled: Bool {
        defaults.bool(forKey: Self.keyEarlyTranscriptionEnabled)
    }
}

extension DictorApp {
    /// Черновики живого текста занимают ту же модель, поэтому вместе с ними
    /// распознавание на паузе не работает.
    func startEarlyTranscription() {
        stopEarlyTranscription()
        earlyTranscriptionAttempt = nil
        guard settings.earlyTranscriptionEnabled, liveTextTask == nil else { return }
        let audio = self.audio
        // Не на главном потоке: запись до 30 с просматривается 20 раз в секунду.
        earlyTranscriptionTask = Task.detached(priority: .userInitiated) { [weak self] in
            var previousSnapshot = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: EarlyTranscriptionTiming.pollNanoseconds)
                let limit = Int(EarlyTranscriptionTiming.maximumSeconds * SAMPLE_RATE)
                guard audio.capturedSampleCount <= limit else { return }
                let samples = audio.recordingSnapshot(
                    maxSeconds: EarlyTranscriptionTiming.maximumSeconds + 1)
                // Между двумя чтениями запись могла перерасти предел, и
                // снимок был бы уже хвостом, а не записью с начала.
                guard samples.count <= limit else { return }
                guard SpeechPause.endsInPause(samples, previousSnapshot: previousSnapshot) else { continue }
                guard let task = await self?.beginEarlyTranscription(samples: samples) else { return }
                previousSnapshot = samples.count
                _ = await task.value
            }
        }
    }

    /// Останавливает только поиск пауз. Уже начатое распознавание остаётся:
    /// отпускание клавиши заберёт его через `claimEarlyTranscription`.
    func stopEarlyTranscription() {
        earlyTranscriptionTask?.cancel()
        earlyTranscriptionTask = nil
    }

    private func beginEarlyTranscription(
        samples: [Float]
    ) -> Task<CompletedTranscriptionWorkerResult?, Never>? {
        guard !Task.isCancelled, isRecording, !isTerminating else { return nil }
        let worker = asr
        let language = settings.dictationLanguage
        let task = Task.detached(priority: .userInitiated) { () -> CompletedTranscriptionWorkerResult? in
            let requestedAt = ProcessInfo.processInfo.systemUptime
            guard let transcription = await worker.transcribeEarly(
                samples: samples, language: language, requestedAt: requestedAt),
                // Пустой текст — повод распознать запись целиком, а не отказ.
                !transcription.text.isEmpty else { return nil }
            return CompletedTranscriptionWorkerResult(
                transcription: transcription,
                requestedAt: requestedAt,
                completedAt: ProcessInfo.processInfo.systemUptime,
                earlySampleCount: samples.count)
        }
        earlyTranscriptionAttempt = EarlyTranscriptionAttempt(
            sampleCount: samples.count, language: language, task: task)
        return task
    }

    /// Распознавание, которое годится для законченной записи, — или nil.
    /// Решает звук, а не таймеры: после снимка в записи не должно быть речи.
    func claimEarlyTranscription(samples: [Float],
                                 language: DictationLanguage) -> EarlyTranscriptionAttempt? {
        defer { earlyTranscriptionAttempt = nil }
        guard settings.earlyTranscriptionEnabled,
              let attempt = earlyTranscriptionAttempt,
              attempt.language == language,
              SpeechPause.staysQuiet(samples, afterSnapshot: attempt.sampleCount) else { return nil }
        return attempt
    }

    /// Готовый текст вставлялся бы через несколько миллисекунд после
    /// отпускания одной клавиши сочетания, когда вторая ещё нажата. Раньше
    /// это время закрывало само распознавание. ⌘V при зажатом Option часть
    /// программ поняла бы как другое сочетание.
    /// Возвращает, сколько пришлось ждать: это время видно человеку и
    /// пишется в журнал полем `modifier_wait=`.
    func waitForModifierRelease() async -> TimeInterval {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let deadline = startedAt + EarlyTranscriptionTiming.modifierReleaseTimeout
        let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        while !CGEventSource.flagsState(.hidSystemState).isDisjoint(with: modifiers),
              ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return ProcessInfo.processInfo.systemUptime - startedAt
    }
}

#if DEBUG
extension DictorSelfTest {
    static func testSpeechPause() throws {
        /// Шум ±`noise` и тон `speech` на отрезках в секундах.
        func recording(seconds: Double, noise: Float, speech: Float,
                       spoken: [ClosedRange<Double>]) -> [Float] {
            (0..<Int(seconds * SAMPLE_RATE)).map { index in
                let time = Double(index) / SAMPLE_RATE
                let hiss = (index % 2 == 0 ? noise : -noise)
                guard spoken.contains(where: { $0.contains(time) }) else { return hiss }
                return hiss + speech * Float(sin(Double(index) / 5))
            }
        }
        // Тихий микрофон: речь 0,0015 — ниже прежнего постоянного порога 0,003.
        let quiet = recording(seconds: 3, noise: 0.00003, speech: 0.0015, spoken: [0.5...2.0])
        try expect(SpeechPause.endsInPause(quiet, previousSnapshot: 0), equals: true,
                   "silence after quiet speech is a pause")
        try expect(SpeechPause.endsInPause(quiet, previousSnapshot: quiet.count), equals: false,
                   "the same pause must not start a second pass")
        let snapshot = Int(2.4 * SAMPLE_RATE)
        try expect(SpeechPause.staysQuiet(quiet, afterSnapshot: snapshot), equals: true,
                   "nothing was said after the snapshot")

        let resumed = recording(seconds: 4, noise: 0.00003, speech: 0.0015,
                                spoken: [0.5...2.0, 3.0...3.4])
        try expect(SpeechPause.staysQuiet(resumed, afterSnapshot: snapshot), equals: false,
                   "quiet words after the snapshot must discard the early text")
        let click = recording(seconds: 3, noise: 0.00003, speech: 0.01,
                              spoken: [0.5...2.0, 2.90...2.93])
        try expect(SpeechPause.staysQuiet(click, afterSnapshot: snapshot), equals: true,
                   "the click of the released key is not speech")

        let nonstop = recording(seconds: 3, noise: 0.00003, speech: 0.01, spoken: [0.0...3.0])
        try expect(SpeechPause.endsInPause(nonstop, previousSnapshot: 0), equals: false,
                   "speech without a pause must not look like silence")
        let silence = recording(seconds: 3, noise: 0, speech: 0, spoken: [])
        try expect(SpeechPause.endsInPause(silence, previousSnapshot: 0), equals: false,
                   "a recording without speech has nothing to transcribe early")
        var broken = quiet
        for index in (broken.count - 4_000)..<broken.count { broken[index] = .nan }
        try expect(SpeechPause.staysQuiet(broken, afterSnapshot: snapshot), equals: false,
                   "broken samples are not silence")
        try expect(SpeechPause.staysQuiet(quiet, afterSnapshot: quiet.count + 1), equals: false,
                   "a snapshot longer than the recording belongs to another recording")

        let defaults = UserDefaults(suiteName: "com.raul.dictor.selftest.early")!
        defaults.removePersistentDomain(forName: "com.raul.dictor.selftest.early")
        try expect(defaults.bool(forKey: Settings.keyEarlyTranscriptionEnabled), equals: false,
                   "early transcription is off until asked for")
    }
}
#endif
