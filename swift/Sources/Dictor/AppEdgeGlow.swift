import AppKit

// Связь индикаторов без капсулы с жизнью диктовки: свет по краям, черновик
// у курсора (GhostText.swift) и счётчик в углу (CornerCounter.swift). Свет
// живёт отдельно от капсулы: его не останавливают ни выключенная капсула,
// ни постоянная капсула на экране. Все шаги диктовки проходят через эти
// обёртки, поэтому каждый выход света убирает и черновик, и счётчик.
extension DictorApp {
    /// Счётчик нужен, когда время записи больше нигде не видно: капсула
    /// выключена (и постоянной на экране нет), а черновику у курсора встать
    /// некуда.
    private var cornerCounterWanted: Bool {
        settings.edgeGlowEnabled
            && !settings.showRecordingWaveform
            && !floatingCapsule.isVisible
            && settings.cornerCounterStyle != .off
    }

    func showEdgeGlow(_ phase: EdgeGlowController.Phase) {
        switch phase {
        case .recording:
            if settings.ghostTextEnabled { ghostText.begin() } else { ghostText.tearDown() }
        case .transcribing:
            ghostText.showTranscribing()
        case .hidden, .finishing:
            break
        }
        guard settings.edgeGlowEnabled else {
            edgeGlow.tearDown()
            cornerCounter.tearDown()
            return
        }
        edgeGlow.show(phase: phase, palette: settings.edgeGlowPalette)
        switch phase {
        case .recording:
            // С черновиком у курсора счётчик ждёт, найдётся ли поле: если
            // найдётся, время не нужно — всё скажут свет и текст.
            cornerCounter.tearDown()
            if cornerCounterWanted, !settings.ghostTextEnabled {
                showCornerCounter()
            }
        case .transcribing:
            cornerCounter.showTranscribing()
        case .hidden, .finishing:
            break
        }
    }

    /// Первый ответ о поле, куда встанет текст: якорь для черновика или
    /// его отсутствие — тогда в углу появляется счётчик.
    func recordingAnchorResolved(_ anchor: GhostTextAnchor?) {
        guard settings.ghostTextEnabled, isRecording else { return }
        log("ghost text: anchor \(anchor?.logName ?? "none")")
        ghostText.setAnchor(anchor)
        if anchor == nil, cornerCounterWanted, edgeGlow.isVisible {
            showCornerCounter()
        }
    }

    private func showCornerCounter() {
        // Экран тот же, что выбрал свет: счётчик не должен оказаться на
        // соседнем мониторе.
        guard let screen = edgeGlow.panel?.screen ?? NSScreen.main else { return }
        log("corner counter: shown (\(settings.cornerCounterStyle.rawValue))")
        cornerCounter.showRecording(style: settings.cornerCounterStyle,
                                    screen: screen,
                                    light: settings.recordingHUDBackgroundStyle == .light,
                                    voiceColor: settings.recordingHUDRecordingColor.nsColor,
                                    language: settings.interfaceLanguage)
    }

    func updateEdgeGlow(level: Float) {
        edgeGlow.update(level: level)
        let now = ProcessInfo.processInfo.systemUptime
        cornerCounter.update(level: level,
                             elapsed: now - (recordingStartedAtUptime ?? now),
                             now: now)
    }

    /// `wordCount` есть только у удачной вставки: счётчик покажет итог.
    /// Ошибку говорит черновик на своём месте, а без него — счётчик.
    /// Возвращает, сказал ли о неудаче черновик или счётчик.
    @discardableResult
    func finishEdgeGlow(success: Bool, wordCount: Int? = nil, message: String? = nil) -> Bool {
        edgeGlow.finish(success: success)
        var told = false
        if success {
            ghostText.tearDown()
        } else {
            told = ghostText.fail(message: message ?? t("Не получилось распознать", "Dictation failed"))
        }
        if cornerCounter.finish(success: success, wordCount: wordCount), !success {
            told = true
        }
        return told
    }

    /// Запись кончилась без распознавания (отмена, Esc, сбой, сон).
    func hideEdgeGlow() {
        edgeGlow.hide()
        ghostText.hide()
        cornerCounter.hide()
    }

    /// Вызывается из hideRecordingHUD. Во время записи тот же путь дёргается
    /// каждым тиком при выключенной капсуле — свет там гасить нельзя.
    func hideEdgeGlowUnlessRecording() {
        guard !isRecording else { return }
        hideEdgeGlow()
    }
}
