import AppKit

// MARK: - Живой текст в капсуле
//
// Пока клавиша зажата, та же модель раз за разом распознаёт хвост записи, и
// черновик растёт в капсуле. По отпусканию вставляется обычный чистовик —
// черновик ничего не вставляет и в историю не идёт. Замеры и выбор схемы —
// asr-замеры/README.md рядом с репозиторием.

enum LiveTextTiming {
    /// Первые полторы секунды модель часто слышит чужой язык («Sure.»,
    /// «Thank you.» в 12 записях из 98) — их не показываем.
    static let hiddenLeadSeconds: Double = 1.5
    /// Окно черновика: проход по 30 с стоит ~0,27 с на Neural Engine и не
    /// растёт с длиной диктовки. В капсуле всё равно виден только хвост.
    static let windowSeconds: Double = 30
    static let minimumInterval: Double = 0.5

    /// Пауза до следующего прохода: не чаще чем раз в 0,5 с и не чаще, чем
    /// два прошлых прохода. Иначе отпускание клавиши чаще упиралось бы в
    /// недоделанный черновик (замер: p90 +270 мс против +160 мс).
    static func interval(afterPassSeconds pass: Double) -> Double {
        max(minimumInterval, 2 * pass)
    }
}

extension DictorApp {
    func startLiveText() {
        stopLiveText()
        // Черновик показывает только капсула записи. Выключена она («только
        // свет») или на экране постоянная капсула — модель зря не гоняем:
        // каждый проход ещё и задерживает отпускание клавиши.
        // Текст у курсора — второй, кому нужен черновик.
        let capsuleShowsDraft = settings.liveTextEnabled
            && settings.showRecordingWaveform
            && !floatingCapsule.isVisible
        guard capsuleShowsDraft || settings.ghostTextEnabled else { return }
        liveTextTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(LiveTextTiming.hiddenLeadSeconds * 1e9))
            var pause = LiveTextTiming.minimumInterval
            while !Task.isCancelled {
                guard let self, self.isRecording else { return }
                let samples = self.audio.recordingSnapshot(maxSeconds: LiveTextTiming.windowSeconds)
                if samples.count >= Int(SAMPLE_RATE) / 2 {
                    let worker = self.asr
                    let startedAt = ProcessInfo.processInfo.systemUptime
                    let raw = await worker.transcribeDraft(samples: samples)
                    let pass = ProcessInfo.processInfo.systemUptime - startedAt
                    guard !Task.isCancelled, self.isRecording else { return }
                    if let raw { self.showLiveDraft(raw) }
                    pause = LiveTextTiming.interval(afterPassSeconds: pass)
                }
                try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
            }
        }
    }

    func stopLiveText() {
        liveTextTask?.cancel()
        liveTextTask = nil
        recordingHUDView?.liveText = nil
    }

    private func showLiveDraft(_ raw: String) {
        let text = SpeechModelTextRepair.apply(
            to: raw.trimmingCharacters(in: .whitespacesAndNewlines),
            language: settings.dictationLanguage)
        // Чужой язык — тот самый мусор, который чистовик
        // переделывает вторым проходом. Черновик его просто не показывает.
        guard !text.isEmpty, !ForeignLanguageGuard.needsCyrillicRetry(
            text, policy: ForeignLanguageGuard.policy(for: settings.dictationLanguage)) else { return }
        recordingHUDView?.liveText = text
        ghostText.update(text: text)
    }
}
