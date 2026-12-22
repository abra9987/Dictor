import AppKit

/// Показать окно, которое ждёт ответа, не остановив службу.
///
/// Итог фоновой проверки файла приходит заданием главной очереди, а пока такое
/// задание не кончилось, вложенный цикл окна эту очередь не разбирает: нажатия
/// клавиш и запуск службы стояли бы до «ОК». Цикл выполнения зовёт свой блок
/// вне очереди. `DispatchQueue.main.async` и ещё один `Task` не помогли бы:
/// это снова задание той же очереди.
func performOutsideMainQueue(_ body: @escaping @MainActor @Sendable () -> Void) {
    RunLoop.main.perform { MainActor.assumeIsolated { body() } }
}

extension DictorApp {
    /// Двойной клик по файлу `.dictor-corrections` в Finder. Полный
    /// словарный UI живёт в окне, но файл LaunchServices приносит агенту —
    /// поэтому здесь остаётся маленький локализованный диалог поверх той же
    /// логики слияния, что и в окне.
    func importCorrectionsFromOpenedFile(_ url: URL) -> Bool {
        showAppForModal()
        do {
            let imported = try TranscriptCorrectionsTransfer.readCounted(from: url)
            let normalized = normalizedTranscriptCorrections(imported.corrections)
            guard !normalized.isEmpty else {
                showCorrectionTransferError(
                    title: t("В файле нет автозамен", "No Text Corrections Found"),
                    message: t("В файле «\(url.lastPathComponent)» нет ни одной автозамены.",
                               "\(url.lastPathComponent) does not contain any corrections to import."))
                return false
            }
            let summary = correctionImportSummary(existing: settings.transcriptCorrections,
                                                  imported: normalized)
            let countText = correctionImportCountText(sourceName: url.lastPathComponent,
                                                      originalCount: imported.originalCount,
                                                      keptCount: summary.total,
                                                      language: settings.interfaceLanguage)
            let capWarning = correctionImportMergeCapWarningText(
                existingCount: settings.transcriptCorrections.count,
                newCount: summary.newCount,
                language: settings.interfaceLanguage)
            let alert = NSAlert()
            alert.messageText = t("Импортировать автозамены?", "Import Text Corrections?")
            alert.informativeText = t("""
                \(countText)

                Новых: \(summary.newCount) · обновят существующие: \(summary.updatedCount) · уже совпадают: \(summary.unchangedCount).

                «Объединить» сохранит записи этого Mac, которых нет в файле. «Заменить все» сделает словарь точной копией файла.\(capWarning.map { "\n\n" + $0 } ?? "")
                """, """
                \(countText)

                \(summary.newCount) new, \(summary.updatedCount) will update existing corrections, \(summary.unchangedCount) already match.

                Merge keeps local corrections that are not in the file. Replace All makes this Mac match the file exactly.\(capWarning.map { "\n\n" + $0 } ?? "")
                """)
            alert.addButton(withTitle: t("Объединить", "Merge"))
            alert.addButton(withTitle: t("Заменить все", "Replace All"))
            alert.addButton(withTitle: t("Отмена", "Cancel"))
            let mode: CorrectionImportChoice
            switch alert.runModal() {
            case .alertFirstButtonReturn: mode = .merge
            case .alertSecondButtonReturn: mode = .replace
            default: return false
            }
            let next = transcriptCorrections(afterApplying: normalized,
                                             to: settings.transcriptCorrections,
                                             mode: mode)
            updateTranscriptCorrections(next)
            log("correction import read \(normalized.count) corrections from an opened file")
            return true
        } catch {
            showCorrectionTransferError(title: t("Импорт не удался", "Import Failed"),
                                        error: error)
            return false
        }
    }

    private func updateTranscriptCorrections(_ corrections: [TranscriptCorrection]) {
        if let error = settings.storeTranscriptCorrections(normalizedTranscriptCorrections(corrections)) {
            // The previous value is still in place. Surface the failed
            // save like export/sync-write failures do — silently
            // dropping the user's edit looked like data loss.
            showCorrectionTransferError(title: "Saving Corrections Failed", error: error)
            rebuildMenu()
            return
        }
        correctionSync.markSeen(settings.transcriptCorrections)
        writeCorrectionsToSyncFile(presentErrors: false)
        rebuildMenu()
    }

    /// Файл, к которому относится `correctionSync`. Окно уже могло подключить
    /// другой, а служба ещё не заметила: сливать новый файл с базой старого
    /// нельзя — ждём, пока наблюдатель настроек начнёт с чистого листа.
    private func correctionSyncFileURL() -> URL? {
        let path = settings.transcriptCorrectionsSyncFile
        guard !path.isEmpty, path == correctionSync.path else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Словарь, полученный из файла или слиянием с ним. Возвращается таким,
    /// каким сохранился: с этим списком и сверится следующий тик настроек.
    private func storeSyncedCorrections(_ corrections: [TranscriptCorrection]) throws -> [TranscriptCorrection] {
        if let error = settings.storeTranscriptCorrections(corrections) { throw error }
        rebuildMenu()
        return settings.transcriptCorrections
    }

    private func rememberCorrectionSyncBaseline() {
        settings.correctionSyncBaseline = correctionSync.storedBaseline
    }

    /// Все записи пути синхронизации из самой службы идут здесь: наблюдатель
    /// настроек сверяет путь с прошлым тиком, и собственную запись он должен
    /// увидеть уже «своей», иначе примет её за внешнюю и перезапустит цикл.
    private func setCorrectionSyncFilePath(_ path: String) {
        settings.transcriptCorrectionsSyncFile = path
        lastSeenCorrectionSyncFilePath = settings.transcriptCorrectionsSyncFile
    }

    /// Зовётся при запуске и при смене файла в окне.
    func startCorrectionSyncIfConfigured() {
        correctionSyncTimer?.invalidate()
        correctionSyncTimer = nil
        lastCorrectionSyncWriteError = nil
        correctionSync = CorrectionSyncState(path: settings.transcriptCorrectionsSyncFile,
                                             stored: settings.correctionSyncBaseline)
        lastSeenCorrectionSyncFilePath = correctionSync.path
        rememberCorrectionSyncBaseline()
        guard correctionSyncFileURL() != nil else { return }

        scheduleCorrectionSyncScan(force: true, presentErrors: false)
        // The timer always starts; if the initial async scan rejects
        // the path it stops the sync (and this timer) from its
        // main-actor completion.
        correctionSyncTimer = Timer.scheduledTimer(timeInterval: 4,
                                                   target: self,
                                                   selector: #selector(correctionSyncTimerFired(_:)),
                                                   userInfo: nil,
                                                   repeats: true)
        correctionSyncTimer?.tolerance = 1
    }

    @objc private func correctionSyncTimerFired(_ timer: Timer) {
        // Как и тик настроек, ждёт конца диктовки: словарь под ней не
        // меняется, а окно об остановке не выскакивает посреди фразы.
        guard !isRecording, !isBusy else { return }
        scheduleCorrectionSyncScan(force: false, presentErrors: false)
    }

    /// What a background sync-file scan found. Built off the main
    /// thread, applied on the main actor — so it must be Sendable and
    /// carry everything the apply step needs.
    private enum CorrectionSyncScanOutcome: Sendable {
        case rejectedPath(TranscriptCorrectionsSyncPathError)
        case fingerprintUnavailable
        case unchanged
        case loaded(corrections: [TranscriptCorrection], fingerprint: CorrectionSyncFileFingerprint)
        case readFailed(logDescription: String, alertMessage: String)
    }

    /// Runs on `correctionSyncScanQueue` (hence `nonisolated`). Pure
    /// with respect to app state: everything it needs arrives as
    /// parameters and the result goes back as a value.
    private nonisolated static func performCorrectionSyncScan(url: URL,
                                                  lastFingerprint: CorrectionSyncFileFingerprint?,
                                                  force: Bool) -> CorrectionSyncScanOutcome {
        do {
            try validateCorrectionSyncPath(url)
        } catch let error as TranscriptCorrectionsSyncPathError {
            return .rejectedPath(error)
        } catch {
            // validateCorrectionSyncPath only throws
            // TranscriptCorrectionsSyncPathError today; keep the
            // catch-all defensive rather than crashing the scan.
            return .readFailed(logDescription: errorCodeForLog(error),
                               alertMessage: error.localizedDescription)
        }
        guard let fingerprint = correctionSyncFingerprint(for: url) else {
            return .fingerprintUnavailable
        }
        guard force || fingerprint != lastFingerprint else { return .unchanged }
        do {
            let corrections = try TranscriptCorrectionsTransfer.read(from: url)
            return .loaded(corrections: corrections, fingerprint: fingerprint)
        } catch {
            return .readFailed(logDescription: errorCodeForLog(error),
                               alertMessage: error.localizedDescription)
        }
    }

    private func scheduleCorrectionSyncScan(force: Bool, presentErrors: Bool) {
        guard let url = correctionSyncFileURL() else { return }
        // Never let scans overlap — a dataless iCloud file can block
        // one scan for many timer periods. Requests that arrive while
        // a scan is in flight are coalesced (strongest flags win) and
        // re-issued when it completes, so a user's explicit
        // "Sync Corrections Now" is never silently dropped behind a
        // stalled timer scan.
        guard !correctionSyncScanInFlight else {
            let pending = pendingCorrectionSyncScan
            pendingCorrectionSyncScan = (force: (pending?.force ?? false) || force,
                                         presentErrors: (pending?.presentErrors ?? false) || presentErrors)
            return
        }
        correctionSyncScanInFlight = true
        let lastFingerprint = correctionSync.fingerprint
        Self.correctionSyncScanQueue.async { [weak self] in
            let outcome = Self.performCorrectionSyncScan(url: url,
                                                         lastFingerprint: lastFingerprint,
                                                         force: force)
            Task { @MainActor in
                guard let self else { return }
                self.correctionSyncScanInFlight = false
                self.applyCorrectionSyncScanOutcome(outcome,
                                                    scannedURL: url,
                                                    scanStartFingerprint: lastFingerprint,
                                                    force: force,
                                                    presentErrors: presentErrors)
                if let pending = self.pendingCorrectionSyncScan {
                    self.pendingCorrectionSyncScan = nil
                    self.scheduleCorrectionSyncScan(force: pending.force,
                                                    presentErrors: pending.presentErrors)
                }
            }
        }
    }

    private func applyCorrectionSyncScanOutcome(_ outcome: CorrectionSyncScanOutcome,
                                                scannedURL: URL,
                                                scanStartFingerprint: CorrectionSyncFileFingerprint?,
                                                force: Bool,
                                                presentErrors: Bool) {
        // The sync file may have been disconnected or repointed while
        // the scan ran; results for a stale path must not touch
        // current state.
        guard let url = correctionSyncFileURL(), url == scannedURL else { return }
        // Диктовка началась, пока шло чтение. Результат не теряется: отпечаток
        // не сдвинут, и ближайшая проверка после неё прочитает файл заново.
        guard !isRecording, !isBusy else { return }

        switch outcome {
        case .rejectedPath(let error):
            handleCorrectionSyncRejectedPath(error, presentErrors: presentErrors)
        case .fingerprintUnavailable:
            if presentErrors {
                showCorrectionTransferError(title: "Sync Failed",
                                            message: "Dictor could not find the selected sync file.")
            }
        case .unchanged:
            retryUnsentCorrectionSyncWrite()
        case .loaded(let corrections, let fingerprint):
            // If a local edit wrote the sync file (moving the
            // fingerprint) while the scan ran, this outcome holds
            // pre-edit content; applying it would roll the edit back
            // and rewind the baseline. Drop it — a forced scan is
            // re-issued so a "Sync Now" still completes against the
            // post-edit file.
            guard correctionSync.fingerprint == scanStartFingerprint else {
                if force {
                    scheduleCorrectionSyncScan(force: true, presentErrors: presentErrors)
                }
                return
            }
            // Non-forced scans only apply genuinely new content.
            guard force || fingerprint != correctionSync.fingerprint else { return }
            applyLoadedCorrections(corrections, fingerprint: fingerprint)
        case .readFailed(let logDescription, let alertMessage):
            log("correction sync read failed: \(logDescription)")
            if presentErrors {
                showCorrectionTransferError(title: "Sync Failed", message: alertMessage)
            }
        }
    }

    private func applyLoadedCorrections(_ corrections: [TranscriptCorrection],
                                        fingerprint: CorrectionSyncFileFingerprint) {
        settings.refreshFromDisk()
        do {
            let outcome = try correctionSync.apply(loaded: corrections,
                                                   fingerprint: fingerprint,
                                                   local: try? settings.readTranscriptCorrections(),
                                                   store: storeSyncedCorrections)
            switch outcome {
            case .overLimit(let count):
                stopCorrectionSyncOverLimit(count: count)
            case .applied(let needsWriteBack, let conflicts):
                rememberCorrectionSyncBaseline()
                log("correction sync read \(corrections.count) corrections"
                    + (conflicts > 0 ? ", \(conflicts) edited on both sides" : ""))
                if needsWriteBack { writeCorrectionsToSyncFile(presentErrors: false) }
            }
        } catch {
            log("correction sync read failed: \(errorCodeForLog(error))")
        }
    }

    /// Правка не дошла до файла: папка была недоступна или служба
    /// перезапустилась раньше записи. Дальше её ждали бы до следующей правки,
    /// а чужая правка пришла бы первой.
    private func retryUnsentCorrectionSyncWrite() {
        settings.refreshFromDisk()
        guard let local = try? settings.readTranscriptCorrections(),
              correctionSync.hasUnsentChanges(local: local) else { return }
        writeCorrectionsToSyncFile(presentErrors: false)
    }

    @discardableResult
    func writeCorrectionsToSyncFile(presentErrors: Bool) -> Bool {
        guard let url = correctionSyncFileURL() else { return true }
        do {
            try validateCorrectionSyncPath(url)
        } catch {
            handleCorrectionSyncRejectedPath(error, presentErrors: presentErrors)
            return false
        }
        guard let local = try? settings.readTranscriptCorrections() else {
            // Словарь не читается — файл его восстановит, а не наоборот.
            scheduleCorrectionSyncScan(force: true, presentErrors: presentErrors)
            return false
        }
        do {
            switch try correctionSync.write(local: local, to: url, store: storeSyncedCorrections) {
            case .written(let count):
                rememberCorrectionSyncBaseline()
                lastCorrectionSyncWriteError = nil
                log("correction sync wrote \(count) corrections")
                return true
            case .reconcileFirst:
                scheduleCorrectionSyncScan(force: true, presentErrors: presentErrors)
                return false
            case .conflict(let sources):
                stopCorrectionSyncAfterConflict(conflictingSources: sources)
                log("correction sync stopped after \(sources.count) conflicting corrections")
                return false
            case .overLimit(let count):
                stopCorrectionSyncOverLimit(count: count)
                return false
            }
        } catch {
            let errorKey = errorCodeForLog(error)
            if lastCorrectionSyncWriteError != errorKey {
                lastCorrectionSyncWriteError = errorKey
                log("correction sync write failed, will retry: \(errorCodeForLog(error))")
            }
            if presentErrors {
                showCorrectionTransferError(title: "Sync Failed", error: error)
            }
            return false
        }
    }

    private func handleCorrectionSyncRejectedPath(_ error: Error, presentErrors: Bool) {
        log("correction sync rejected path: \(errorCodeForLog(error))")
        guard shouldStopCorrectionSync(afterPathValidationError: error) else {
            if presentErrors {
                showCorrectionTransferError(title: "Sync Failed", error: error)
            }
            return
        }

        stopCorrectionSyncAfterRejectedPath(error: error, presentErrors: presentErrors)
    }

    private func disconnectCorrectionSyncFile() {
        setCorrectionSyncFilePath("")
        correctionSyncTimer?.invalidate()
        correctionSyncTimer = nil
        correctionSync = CorrectionSyncState()
        rememberCorrectionSyncBaseline()
    }

    private func stopCorrectionSyncOverLimit(count: Int) {
        disconnectCorrectionSyncFile()
        log("correction sync stopped: \(count) corrections together exceed the limit")
        rebuildMenu()
        showCorrectionTransferError(
            title: t("Синхронизация словаря остановлена", "Dictionary Sync Stopped"),
            message: t("Слов в словаре этого Mac и в общем файле вместе: \(count), а поместиться "
                       + "может не больше \(MAX_TRANSCRIPT_CORRECTIONS). Чтобы ничего не потерять, Dictor "
                       + "не изменил ни словарь, ни файл.\n\nУдалите ненужные слова и подключите "
                       + "файл снова в настройках словаря.",
                       "This Mac's dictionary and the shared file hold \(count) words together, but "
                       + "Dictor keeps at most \(MAX_TRANSCRIPT_CORRECTIONS). To avoid losing any, it "
                       + "changed neither the dictionary nor the file.\n\nRemove words you don't need, "
                       + "then connect the file again in the dictionary settings."))
    }

    private func stopCorrectionSyncAfterConflict(conflictingSources: [String]) {
        disconnectCorrectionSyncFile()
        rebuildMenu()

        let exampleCount = min(conflictingSources.count, 3)
        let examples = conflictingSources.prefix(exampleCount).joined(separator: "\n")
        let remaining = conflictingSources.count - exampleCount
        let remainingText = remaining > 0 ? "\n…and \(remaining) more." : ""
        showCorrectionTransferError(
            title: "Text Correction Sync Conflict",
            message: """
            The sync file changed before this Mac wrote its latest text correction edits. Dictor kept the corrections on this Mac and stopped syncing so it would not overwrite the file.

            Reconnect the sync file after importing or resolving the conflicting correction\(conflictingSources.count == 1 ? "" : "s"):
            \(examples)\(remainingText)
            """
        )
    }

    private func stopCorrectionSyncAfterRejectedPath(error: Error, presentErrors: Bool) {
        disconnectCorrectionSyncFile()
        log("correction sync stopped after rejected path")
        rebuildMenu()

        if presentErrors {
            showCorrectionTransferError(
                title: "Text Correction Sync Stopped",
                message: """
                Dictor stopped syncing because the selected corrections file is no longer safe to use.

                \(error.localizedDescription)
                """
            )
        }
    }

    private func showCorrectionTransferError(title: String, error: Error) {
        showCorrectionTransferError(title: title, message: error.localizedDescription)
    }

    private func showCorrectionTransferError(title: String, message: String) {
        performOutsideMainQueue { [weak self] in
            self?.showAppForModal()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}
