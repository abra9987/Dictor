import AppKit

// MARK: - Распознавание на паузе
//
// Пока клавиша зажата, а человек замолчал, чистовое распознавание начинается
// сразу. Если до отпускания он больше ничего не сказал, текст уже готов и
// вставляется без ожидания; сказал — результат выбрасывается, и всё идёт
// обычным путём. Включено по умолчанию, выключается в «Тонкой настройке».

/// Чем кончилось распознавание на паузе — строка `early=` в журнале.
enum EarlyTranscriptionOutcome: String {
    /// Паузу не искали: выключено в настройках.
    case off
    /// Паузы не было, или после неё ещё говорили: обычный путь.
    case miss
    /// Текст был готов к отпусканию.
    case hit
    /// Паузу угадали, но распознавание дождались уже после отпускания.
    case waited

    /// `searchRan` — искали ли паузу в этой записи: настройку могли
    /// переключить посреди диктовки.
    init(earlySampleCount: Int?, completedAt: TimeInterval, releasedAt: TimeInterval, searchRan: Bool) {
        if earlySampleCount != nil {
            self = completedAt <= releasedAt ? .hit : .waited
        } else {
            self = searchRan ? .miss : .off
        }
    }
}

struct EarlyTranscriptionAttempt {
    let snapshot: SpeechPause.Snapshot
    let language: DictationLanguage
    let task: Task<CompletedTranscriptionWorkerResult?, Never>

    /// Проход больше не нужен: заговорили снова или нашлась новая пауза.
    /// Второе бывает и без первого: порог падает вместе с шумом, и вздох,
    /// который прежний снимок речью не считал, начинает новую паузу.
    func isOutdated(newPause: SpeechPause.Snapshot?, samples: [Float]) -> Bool {
        newPause != nil || !snapshot.staysQuiet(in: samples)
    }
}

enum EarlyTranscriptionTiming {
    static let pollNanoseconds: UInt64 = 50_000_000
    /// Каждый проход распознаёт запись с начала, поэтому длинные диктовки
    /// стоили бы всё дороже. Дальше 30 с — обычный путь.
    static let maximumSeconds: Double = 30
    static let maximumSamples = Int(maximumSeconds * SAMPLE_RATE)
    #if DEBUG
    static let pollSamples = Int(Double(pollNanoseconds) * SAMPLE_RATE / 1e9)
    #endif
}

extension Settings {
    static let keyEarlyTranscriptionEnabled = "early_transcription_enabled_v1"

    /// Кто сам ничего не выбирал — с ускорением.
    static func earlyTranscriptionEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: keyEarlyTranscriptionEnabled) as? Bool ?? true
    }

    var earlyTranscriptionEnabled: Bool {
        get { Self.earlyTranscriptionEnabled(in: defaults) }
        set { defaults.set(newValue, forKey: Self.keyEarlyTranscriptionEnabled) }
    }
}

extension DictorApp {
    /// Работает и вместе с черновиками (живой текст, текст у курсора): они на
    /// той же модели, но проход на паузе ждёт начатый черновик, а следующие
    /// черновики пропускаются, пока он идёт.
    func startEarlyTranscription() {
        cancelEarlyTranscription()
        guard settings.earlyTranscriptionEnabled else { return }
        let audio = self.audio
        // Не на главном потоке: звук проверяется 20 раз в секунду.
        earlyTranscriptionTask = Task.detached(priority: .userInitiated) { [weak self] in
            var scanner = SpeechPause.Scanner()
            var active: EarlyTranscriptionAttempt?
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: EarlyTranscriptionTiming.pollNanoseconds)
                guard !Task.isCancelled,
                      let segments = audio.recordingSegments(after: scanner.segmentCount,
                                                              limit: EarlyTranscriptionTiming.maximumSamples)
                else { return }
                let snapshot = scanner.poll(segments)
                // Проход уже не пригодится — отменяем сразу: иначе он держал бы
                // модель, новой паузе она ответила бы отказом, а чистовик
                // после отпускания ждал бы его конца (до 0,9 с в журнале).
                if let stale = active, stale.isOutdated(newPause: snapshot, samples: scanner.samples) {
                    stale.task.cancel()
                    _ = await stale.task.value
                    active = nil
                }
                guard let snapshot else { continue }
                guard let attempt = await self?.beginEarlyTranscription(samples: scanner.samples,
                                                                       snapshot: snapshot) else { return }
                active = attempt
            }
        }
    }

    /// Останавливает только поиск пауз. Уже начатое распознавание остаётся:
    /// отпускание клавиши заберёт его через `claimEarlyTranscription`.
    func stopEarlyTranscription() {
        earlyTranscriptionTask?.cancel()
        earlyTranscriptionTask = nil
    }

    /// Запись кончилась не вставкой: начатый проход никто не заберёт, а он
    /// держал бы модель и задерживал восстановление.
    func cancelEarlyTranscription() {
        stopEarlyTranscription()
        earlyTranscriptionAttempt?.task.cancel()
        earlyTranscriptionAttempt = nil
    }

    private func beginEarlyTranscription(
        samples: [Float], snapshot: SpeechPause.Snapshot
    ) -> EarlyTranscriptionAttempt? {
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
                earlySampleCount: snapshot.sampleCount)
        }
        let attempt = EarlyTranscriptionAttempt(snapshot: snapshot, language: language, task: task)
        earlyTranscriptionAttempt = attempt
        return attempt
    }

    /// Распознавание, которое годится для законченной записи, — или nil.
    /// Решает звук, а не таймеры: после снимка в записи не должно быть речи.
    /// Негодный проход отменяется, чтобы чистовик не ждал его конца.
    func claimEarlyTranscription(samples: [Float],
                                 language: DictationLanguage) -> EarlyTranscriptionAttempt? {
        defer { earlyTranscriptionAttempt = nil }
        guard let attempt = earlyTranscriptionAttempt else { return nil }
        guard settings.earlyTranscriptionEnabled,
              attempt.language == language,
              attempt.snapshot.staysQuiet(in: samples) else {
            attempt.task.cancel()
            return nil
        }
        return attempt
    }

    /// Зажаты ли клавиши-модификаторы прямо сейчас. Готовый текст вставляется
    /// через десятки миллисекунд после нажатия, когда пальцы ещё на сочетании.
    /// Отпускания не ждём: ⌘V несёт собственные флаги (только Command), и
    /// среди 331 вставки через 110–200 мс после нажатия непрочитанных не было.
    /// Это косвенный довод: были ли клавиши тогда зажаты, журнал не знал, а
    /// раньше 110 мс вставок не случалось. Поэтому состояние пишется полем
    /// `keys_held=`. ⌘⌥V вместо ⌘V журнал не покажет — буфер прочтут и тогда.
    nonisolated static func modifiersAreHeld() -> Bool {
        let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        return !CGEventSource.flagsState(.hidSystemState).isDisjoint(with: modifiers)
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

        // По обе стороны от снимка звуки коротки, а вместе это уже слово.
        var crossing = quiet
        let frame = SpeechPause.frameSamples
        for index in (snapshot - 2 * frame)..<(snapshot + frame) { crossing[index] = 0.0015 }
        var crossingScanner = SpeechPause.Scanner()
        let boundary = crossingScanner.poll([Array(crossing[..<snapshot])])
        try expect(boundary?.staysQuiet(in: crossing), equals: false,
                   "speech spanning the snapshot must invalidate the early text")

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

        // Опрос не совпадает ни с границами буферов, ни с границами кадров.
        var capture = AudioSampleAccumulator()
        var scanner = SpeechPause.Scanner()
        var hits: [SpeechPause.Snapshot] = []
        let step = 793
        for start in stride(from: 0, to: resumed.count, by: step) {
            let end = min(start + step, resumed.count)
            let split = min(start + 237, end)
            capture.append(Array(resumed[start..<split]))
            capture.append(Array(resumed[split..<end]))
            guard let delta = capture.segments(after: scanner.segmentCount, limit: resumed.count) else {
                throw SelfTestFailure.failed("capture rejected an in-range prefix")
            }
            let found = scanner.poll(delta)
            let reference = SpeechPause.endsInPause(Array(resumed[..<end]),
                                                     previousSnapshot: hits.last?.sampleCount ?? 0)
            try expect(found != nil, equals: reference,
                       "incremental pause detection agrees with full recording")
            if let found {
                try expect(found.sampleCount, equals: end, "a partial frame belongs to the model input")
                try expect(found.staysQuiet(in: resumed),
                           equals: SpeechPause.staysQuiet(resumed, afterSnapshot: end),
                           "the saved threshold agrees with recomputing it at release")
                hits.append(found)
            }
            try expect(scanner.poll([]), equals: nil, "an empty poll cannot repeat a pause")
        }
        try expect(hits.count, equals: 2, "both pauses reach early recognition once")
        try expect(hits.map { $0.staysQuiet(in: resumed) }, equals: [false, true],
                   "only the last pause is still usable on release")
        try expect(hits[0].staysQuiet(in: Array(resumed.prefix(hits[0].sampleCount - 1))),
                   equals: false, "a snapshot past the end of the recording must be rejected")
        try expect(SpeechPause.snapshots(in: resumed, step: step), equals: hits,
                   "file replay reaches the same pauses as a live capture")
        try expect(SpeechPause.snapshots(in: resumed, step: step, limit: hits[0].sampleCount),
                   equals: [hits[0]], "the early replay includes the limit and stops there")
        try expect(scanner.samples == resumed, equals: true, "early recognition receives the entire prefix")
        try expect(capture.segments(after: 0, limit: resumed.count - 1) == nil, equals: true,
                   "long recordings stop polling")

        // Речь кончилась, стало тише, и человек вздохнул. Первая пауза ещё
        // годна по своему порогу, а порог уже упал: нашлась вторая.
        var sigh = recording(seconds: 6, noise: 0.0002, speech: 0.01, spoken: [0.5...4.0])
        for index in Int(4.0 * SAMPLE_RATE)..<sigh.count {
            let time = Double(index) / SAMPLE_RATE
            sigh[index] = ((4.5...4.6).contains(time) ? 0.0007 : 0.0001) * (index % 2 == 0 ? 1 : -1)
        }
        let pauses = SpeechPause.snapshots(in: sigh, step: EarlyTranscriptionTiming.pollSamples)
        try expect(pauses.count, equals: 2, "a sigh after the speech starts a second pause")
        try expect(pauses[0].staysQuiet(in: sigh), equals: true,
                   "the first pass is still valid by its own threshold")
        let running = EarlyTranscriptionAttempt(snapshot: pauses[0], language: .auto, task: Task { nil })
        try expect(running.isOutdated(newPause: pauses[1], samples: sigh), equals: true,
                   "a new pause must free the model from the pass still running")
        try expect(running.isOutdated(newPause: nil, samples: sigh), equals: false,
                   "silence alone must not cancel a pass")

        // Доходим до решения службы на отпускании, не меняя настройку
        // работающего агента: подмена видна только процессу самотеста.
        try MainActor.assumeIsolated {
            let app = DictorApp()
            let defaults = app.settings.defaults
            let domain = UserDefaults.argumentDomain
            let saved = defaults.volatileDomain(forName: domain)
            var enabled = saved
            enabled[Settings.keyEarlyTranscriptionEnabled] = true
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(enabled, forName: domain)
            defer {
                defaults.removeVolatileDomain(forName: domain)
                defaults.setVolatileDomain(saved, forName: domain)
            }

            @MainActor func claim(_ snapshot: SpeechPause.Snapshot,
                                  language: DictationLanguage) throws -> Bool {
                let task = Task<CompletedTranscriptionWorkerResult?, Never> { nil }
                app.earlyTranscriptionAttempt = EarlyTranscriptionAttempt(
                    snapshot: snapshot, language: .auto, task: task)
                let claimed = app.claimEarlyTranscription(samples: resumed, language: language) != nil
                // Иначе чистовик ждал бы конца прохода, который не нужен.
                try expect(task.isCancelled, equals: !claimed,
                           "only a rejected early pass is cancelled on release")
                return claimed
            }
            try expect(try claim(hits[0], language: .auto), equals: false,
                       "the agent discards early text when speech resumes")
            try expect(try claim(hits[1], language: .english), equals: false,
                       "changing the language still forces a full pass")
            try expect(try claim(hits[1], language: .auto), equals: true,
                       "a quiet tail reaches the early result on release")
            try expect(app.claimEarlyTranscription(samples: resumed, language: .auto) == nil,
                       equals: true, "an early result cannot be claimed twice")

            // Новая установка: включены и ускорение, и черновик у курсора.
            // Паузы ищутся вместе с черновиками.
            @MainActor func outcome() -> EarlyTranscriptionOutcome {
                app.startEarlyTranscription()
                defer { app.stopEarlyTranscription() }
                return EarlyTranscriptionOutcome(earlySampleCount: nil, completedAt: 2, releasedAt: 1,
                                                 searchRan: app.earlyTranscriptionTask != nil)
            }
            let drafts = Task<Void, Never> {}
            app.liveTextTask = drafts
            try expect(outcome(), equals: .miss, "drafts do not switch the pause search off")
            app.liveTextTask = nil
            try expect(outcome(), equals: .miss, "without drafts a missing pause is a miss")
            enabled[Settings.keyEarlyTranscriptionEnabled] = false
            defaults.setVolatileDomain(enabled, forName: domain)
            try expect(outcome(), equals: .off, "a disabled pause search is not a miss")
            enabled[Settings.keyEarlyTranscriptionEnabled] = true
            defaults.setVolatileDomain(enabled, forName: domain)
            try expect(EarlyTranscriptionOutcome(earlySampleCount: 9, completedAt: 1, releasedAt: 1,
                                                 searchRan: true), equals: .hit, "ready on release")
            try expect(EarlyTranscriptionOutcome(earlySampleCount: 9, completedAt: 2, releasedAt: 1,
                                                 searchRan: true), equals: .waited, "ready after release")

            let abandoned = Task<CompletedTranscriptionWorkerResult?, Never> { nil }
            app.earlyTranscriptionAttempt = EarlyTranscriptionAttempt(
                snapshot: hits[1], language: .auto, task: abandoned)
            app.cancelEarlyTranscription()
            try expect(abandoned.isCancelled && app.earlyTranscriptionAttempt == nil, equals: true,
                       "a cancelled recording must free the model")
        }

        let defaults = UserDefaults(suiteName: "com.raul.dictor.selftest.early")!
        defaults.removePersistentDomain(forName: "com.raul.dictor.selftest.early")
        defer { defaults.removePersistentDomain(forName: "com.raul.dictor.selftest.early") }
        try expect(Settings.earlyTranscriptionEnabled(in: defaults), equals: true,
                   "early transcription is on until switched off")
        defaults.set(false, forKey: Settings.keyEarlyTranscriptionEnabled)
        try expect(Settings.earlyTranscriptionEnabled(in: defaults), equals: false,
                   "the switch must turn early transcription off")
    }
}
#endif
