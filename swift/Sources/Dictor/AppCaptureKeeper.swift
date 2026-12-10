import Foundation

// Страж захвата на всё время записи. Сразу после подключения или
// отключения наушников CoreAudio несколько секунд отдаёт устаревшее
// состояние устройств, и отчёт с macOS 26.3 (проводные EarPods) показал
// четыре разных отказа:
//   — движок не открывается с -10868, а через 5–7 секунд открывается;
//     немедленный повтор на свежем движке не помогает — лечит только пауза;
//   — движок «запустился», но не отдаёт ни одного буфера: человек говорил
//     13 секунд, а узнавал об этом только по ошибке после отпускания;
//   — смена входа отвечает 'nope', после чего захват тоже молчит;
//   — звук шёл, наушники переключились посреди фразы, и AVAudioEngine
//     остановился сам: из 53 секунд записи осталось 3,7.
// Поэтому запись не отменяется при первом отказе, а страж следит, растёт
// ли звук, и перезапускает вход с паузами, пока клавиша нажата. Собранный
// звук при этом сохраняется. Если звук так и не пошёл, отпускание проходит
// обычным путём «захват молчал» и показывает ошибку.

enum CaptureKeeperAction: Equatable {
    case wait
    case restart
    case giveUp
}

enum CaptureKeeperTiming {
    /// Паузы перед повторными запусками, когда движок не открылся.
    /// В сумме около 6,5 с — столько в отчёте занимало восстановление.
    static let failedStartDelays: [Double] = [0.5, 1.0, 2.0, 3.0]
    /// Сколько терпеть запущенный движок без новых буферов. Bluetooth-
    /// гарнитура включает микрофон дольше проводной, а перезапуск живого,
    /// но медленного входа хуже ожидания: молчавшие записи в отчёте шли
    /// по 13 секунд, так что две секунды ничего не теряют.
    static let stalledCaptureSeconds: Double = 2.0
    static let pollSeconds: Double = 0.25
    static var maxRestarts: Int { failedStartDelays.count }
}

/// Чистое решение стража; живое железо для проверки не нужно.
/// `secondsWithoutNewAudio` считается от последнего прироста звука или от
/// последней попытки запуска — что позже.
func captureKeeperAction(engineStarted: Bool,
                         secondsWithoutNewAudio: Double,
                         restartsUsed: Int) -> CaptureKeeperAction {
    let threshold = engineStarted
        ? CaptureKeeperTiming.stalledCaptureSeconds
        : CaptureKeeperTiming.failedStartDelays[min(restartsUsed, CaptureKeeperTiming.maxRestarts - 1)]
    guard secondsWithoutNewAudio >= threshold else { return .wait }
    return restartsUsed < CaptureKeeperTiming.maxRestarts ? .restart : .giveUp
}

extension DictorApp {
    /// `owesStartCue`: запуск при нажатии не удался, и звук начала записи
    /// ещё не играл — он прозвучит, когда пойдёт звук, чтобы не обещать
    /// запись, которой нет.
    func startCaptureKeeper(owesStartCue: Bool) {
        stopCaptureKeeper()
        captureKeeperTask = Task { @MainActor [weak self] in
            var lastProgressAt = ProcessInfo.processInfo.systemUptime
            var lastCount = 0
            var restartsUsed = 0
            var owesStartCue = owesStartCue
            var lastTickAt = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(CaptureKeeperTiming.pollSeconds * 1_000_000_000))
                guard let self, !Task.isCancelled, self.isRecording, !self.isTerminating else { return }
                let now = ProcessInfo.processInfo.systemUptime
                // Страж просыпается каждые 0,25 с на главном потоке; проспал
                // заметно дольше — главный был занят, и лог скажет чем.
                let tickGap = now - lastTickAt
                lastTickAt = now
                if tickGap >= CaptureKeeperTiming.pollSeconds + 0.75 {
                    log("main thread busy \(Int(tickGap * 1000)) ms during recording; last at \"\(MainThreadCheckpoint.label)\"")
                }
                let count = self.audio.capturedSampleCount
                if count > lastCount {
                    lastCount = count
                    lastProgressAt = now
                    self.recordingInputPending = false
                    if owesStartCue {
                        owesStartCue = false
                        if self.settings.playFeedbackSounds { Sounds.playStart() }
                    }
                    if restartsUsed > 0 {
                        log("capture keeper: audio flowing after \(restartsUsed) restart(s)")
                        restartsUsed = 0
                    }
                    continue
                }
                let engineStarted = self.audio.isEngineStarted
                switch captureKeeperAction(engineStarted: engineStarted,
                                           secondsWithoutNewAudio: now - lastProgressAt,
                                           restartsUsed: restartsUsed) {
                case .wait:
                    continue
                case .giveUp:
                    // Капсула не должна показывать запись, которой нет:
                    // запись кончается обычным отпусканием — записанное
                    // распознаётся, пустая покажет ошибку.
                    log("capture keeper: still no audio after \(restartsUsed) restart(s), ending the recording")
                    self.hotkey.resetToggleState()
                    self.handleRelease()
                    return
                case .restart:
                    restartsUsed += 1
                    let state = !engineStarted ? "input not open"
                        : lastCount == 0 ? "input started but delivers no audio"
                        : "audio stopped mid-recording"
                    log("capture keeper: \(state), restarting (\(restartsUsed)/\(CaptureKeeperTiming.maxRestarts))")
                    self.restartCaptureDuringRecording()
                    lastProgressAt = ProcessInfo.processInfo.systemUptime
                    lastCount = self.audio.capturedSampleCount
                }
            }
        }
    }

    func stopCaptureKeeper() {
        captureKeeperTask?.cancel()
        captureKeeperTask = nil
    }

    private func restartCaptureDuringRecording() {
        MainThreadCheckpoint.mark("capture keeper: input restart")
        let startedAt = ProcessInfo.processInfo.systemUptime
        suppressAudioConfigurationChangesFromAppEngineUpdate()
        do {
            if audio.isRunning {
                try audio.restartEngineKeepingRecording(inputDevicePreference: settings.inputDevice)
            } else {
                // Запуск при нажатии не удался: записи в захвате ещё нет,
                // журнал восстановления заводится заново.
                let journal = makeRecoveryJournalIfPossible()
                do {
                    try audio.startRecording(inputDevicePreference: settings.inputDevice,
                                             recoveryJournal: journal)
                } catch {
                    journal?.finish()
                    PendingDictationRecovery.remove(journal?.url)
                    throw error
                }
            }
            log("capture keeper: input restarted in \(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)) ms")
        } catch {
            log("capture keeper: restart failed after \(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)) ms: \(singleLineLogDetail(audioStartupErrorDescription(error)))")
        }
        // И от конца перезапуска: см. `stopAudioEngineImmediately`.
        suppressAudioConfigurationChangesFromAppEngineUpdate()
    }
}

#if DEBUG
extension DictorSelfTest {
    /// Входит в набор audio-route: то же решение «повторять ли запуск входа».
    static func testCaptureKeeperDecision() throws {
        func action(_ started: Bool, _ quiet: Double, _ used: Int) -> CaptureKeeperAction {
            captureKeeperAction(engineStarted: started, secondsWithoutNewAudio: quiet, restartsUsed: used)
        }
        try expect(action(true, 1.5, 0), equals: .wait,
                   "a slow Bluetooth microphone gets 2 s before a restart")
        try expect(action(true, 2.0, 0), equals: .restart,
                   "a started input that stays silent is restarted")
        try expect(action(true, 2.0, 2), equals: .restart,
                   "audio that stops mid-recording is restarted too")
        try expect(action(false, 0.25, 0), equals: .wait,
                   "a failed start is not retried at once: a fresh engine fails the same way")
        try expect(action(false, 0.5, 0), equals: .restart,
                   "the first retry after a failed start comes after 0.5 s")
        try expect(action(false, 2.5, 3), equals: .wait, "later retries back off")
        try expect(action(false, 3.0, 3), equals: .restart, "the last retry still runs")
        try expect(action(false, 10, 4), equals: .giveUp,
                   "the keeper stops after its retries are spent")
        try expect(action(true, 10, 4), equals: .giveUp,
                   "a stalled input is not restarted forever")
        let total = CaptureKeeperTiming.failedStartDelays.reduce(0, +)
        try expect(total >= 5 && total <= 8, equals: true,
                   "retries span the 5–7 s the report needed to recover")
    }
}
#endif
