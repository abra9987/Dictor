import Foundation

// Страж захвата на время записи. Сразу после подключения или отключения
// наушников CoreAudio несколько секунд отдаёт устаревшее состояние
// устройств, и в логах отчёта (macOS 26.3, проводные EarPods) это давало
// три разных отказа:
//   — движок не открывается с -10868, а через 5–7 секунд открывается;
//     немедленный повтор на свежем движке не помогает — лечит только пауза;
//   — движок «запустился», но не отдаёт ни одного буфера: человек говорил
//     13 секунд, а узнавал об этом только по ошибке после отпускания;
//   — смена входа отвечает 'nope', после чего захват тоже молчит.
// Поэтому запись не отменяется при первом отказе: капсула уже показывает
// запись, а страж повторяет запуск с паузами, пока клавиша нажата, и
// перезапускает молчащий захват. Если звук так и не пошёл, отпускание
// проходит обычным путём «захват молчал» и показывает ошибку.

enum CaptureKeeperAction: Equatable {
    /// Звук идёт — стражу больше нечего делать.
    case done
    case wait
    case restart
    case giveUp
}

enum CaptureKeeperTiming {
    /// Паузы перед повторными запусками, когда движок не открылся.
    /// В сумме около 6,5 с — столько в отчёте занимало восстановление.
    static let failedStartDelays: [Double] = [0.5, 1.0, 2.0, 3.0]
    /// Сколько ждать первого буфера от запущенного движка. Bluetooth-
    /// гарнитура включает микрофон дольше проводной, а перезапуск живого,
    /// но медленного входа хуже ожидания: молчавшие записи в отчёте шли
    /// по 13 секунд, так что две секунды ничего не теряют.
    static let silentCaptureSeconds: Double = 2.0
    static let pollSeconds: Double = 0.25
    static var maxRestarts: Int { failedStartDelays.count }
}

/// Чистое решение стража; живое железо для проверки не нужно.
func captureKeeperAction(engineStarted: Bool,
                         capturedSampleCount: Int,
                         secondsSinceAttempt: Double,
                         restartsUsed: Int) -> CaptureKeeperAction {
    if engineStarted && capturedSampleCount > 0 { return .done }
    let threshold = engineStarted
        ? CaptureKeeperTiming.silentCaptureSeconds
        : CaptureKeeperTiming.failedStartDelays[min(restartsUsed, CaptureKeeperTiming.maxRestarts - 1)]
    guard secondsSinceAttempt >= threshold else { return .wait }
    return restartsUsed < CaptureKeeperTiming.maxRestarts ? .restart : .giveUp
}

extension DictorApp {
    func startCaptureKeeper() {
        stopCaptureKeeper()
        captureKeeperTask = Task { @MainActor [weak self] in
            var attemptStartedAt = ProcessInfo.processInfo.systemUptime
            var restartsUsed = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(CaptureKeeperTiming.pollSeconds * 1_000_000_000))
                guard let self, !Task.isCancelled, self.isRecording, !self.isTerminating else { return }
                let engineStarted = self.audio.isEngineStarted
                let action = captureKeeperAction(
                    engineStarted: engineStarted,
                    capturedSampleCount: self.audio.capturedSampleCount,
                    secondsSinceAttempt: ProcessInfo.processInfo.systemUptime - attemptStartedAt,
                    restartsUsed: restartsUsed)
                switch action {
                case .done:
                    if restartsUsed > 0 {
                        log("capture keeper: audio flowing after \(restartsUsed) restart(s)")
                    }
                    return
                case .wait:
                    continue
                case .giveUp:
                    log("capture keeper: still no audio after \(restartsUsed) restart(s), giving up")
                    return
                case .restart:
                    restartsUsed += 1
                    log("capture keeper: \(engineStarted ? "input started but delivers no audio" : "input not open"), restarting (\(restartsUsed)/\(CaptureKeeperTiming.maxRestarts))")
                    self.restartCaptureDuringRecording()
                    attemptStartedAt = ProcessInfo.processInfo.systemUptime
                }
            }
        }
    }

    func stopCaptureKeeper() {
        captureKeeperTask?.cancel()
        captureKeeperTask = nil
    }

    /// Свежий движок посреди записи. Звука в ней ещё нет — страж зовёт это
    /// только тогда, — поэтому старый журнал восстановления пуст и уходит.
    private func restartCaptureDuringRecording() {
        let staleJournalURL = audio.stopEngineForCaptureRestart()
        PendingDictationRecovery.remove(staleJournalURL)
        let journal = try? PendingDictationRecovery.createJournal()
        suppressAudioConfigurationChangesFromAppEngineUpdate()
        do {
            try audio.startRecording(inputDevicePreference: settings.inputDevice,
                                     recoveryJournal: journal)
        } catch {
            journal?.finish()
            PendingDictationRecovery.remove(journal?.url)
            log("capture keeper: restart failed: \(singleLineLogDetail(audioStartupErrorDescription(error)))")
        }
    }
}

#if DEBUG
extension DictorSelfTest {
    /// Входит в набор audio-route: то же решение «повторять ли запуск входа».
    static func testCaptureKeeperDecision() throws {
        try expect(captureKeeperAction(engineStarted: true, capturedSampleCount: 512,
                                       secondsSinceAttempt: 0.25, restartsUsed: 0),
                   equals: .done, "audio already flowing needs no keeper")
        try expect(captureKeeperAction(engineStarted: true, capturedSampleCount: 0,
                                       secondsSinceAttempt: 1.5, restartsUsed: 0),
                   equals: .wait, "a slow Bluetooth microphone gets 2 s before a restart")
        try expect(captureKeeperAction(engineStarted: true, capturedSampleCount: 0,
                                       secondsSinceAttempt: 2.0, restartsUsed: 0),
                   equals: .restart, "a started input that stays silent is restarted")
        try expect(captureKeeperAction(engineStarted: false, capturedSampleCount: 0,
                                       secondsSinceAttempt: 0.25, restartsUsed: 0),
                   equals: .wait, "a failed start is not retried at once: a fresh engine fails the same way")
        try expect(captureKeeperAction(engineStarted: false, capturedSampleCount: 0,
                                       secondsSinceAttempt: 0.5, restartsUsed: 0),
                   equals: .restart, "the first retry after a failed start comes after 0.5 s")
        try expect(captureKeeperAction(engineStarted: false, capturedSampleCount: 0,
                                       secondsSinceAttempt: 2.5, restartsUsed: 3),
                   equals: .wait, "later retries back off")
        try expect(captureKeeperAction(engineStarted: false, capturedSampleCount: 0,
                                       secondsSinceAttempt: 3.0, restartsUsed: 3),
                   equals: .restart, "the last retry still runs")
        try expect(captureKeeperAction(engineStarted: false, capturedSampleCount: 0,
                                       secondsSinceAttempt: 10, restartsUsed: 4),
                   equals: .giveUp, "the keeper stops after its retries are spent")
        try expect(captureKeeperAction(engineStarted: false, capturedSampleCount: 100,
                                       secondsSinceAttempt: 10, restartsUsed: 0),
                   equals: .restart, "a closed engine is not healthy even with a stale sample count")
        let total = CaptureKeeperTiming.failedStartDelays.reduce(0, +)
        try expect(total >= 5 && total <= 8, equals: true,
                   "retries span the 5–7 s the report needed to recover")
    }
}
#endif
