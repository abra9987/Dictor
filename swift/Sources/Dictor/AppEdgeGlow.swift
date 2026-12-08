import AppKit

// Связь света по краям с жизнью диктовки. Свет живёт отдельно от капсулы:
// его не останавливают ни выключенная капсула, ни постоянная капсула на
// экране — это два независимых индикатора. Счётчик в углу
// (CornerCounter.swift) — спутник света: появляется и уходит вместе с ним,
// поэтому каждый выход света здесь убирает и счётчик.
extension DictorApp {
    func showEdgeGlow(_ phase: EdgeGlowController.Phase) {
        guard settings.edgeGlowEnabled else {
            edgeGlow.tearDown()
            cornerCounter.tearDown()
            return
        }
        edgeGlow.show(phase: phase, palette: settings.edgeGlowPalette)
        switch phase {
        case .recording:
            // Экран тот же, что выбрал свет: счётчик не должен оказаться
            // на соседнем мониторе.
            guard let screen = edgeGlow.panel?.screen ?? NSScreen.main else { return }
            cornerCounter.showRecording(style: settings.cornerCounterStyle,
                                        screen: screen,
                                        light: settings.recordingHUDBackgroundStyle == .light,
                                        voiceColor: settings.recordingHUDRecordingColor.nsColor,
                                        language: settings.interfaceLanguage)
        case .transcribing:
            cornerCounter.showTranscribing()
        case .hidden, .finishing:
            break
        }
    }

    func updateEdgeGlow(level: Float) {
        edgeGlow.update(level: level)
        let now = ProcessInfo.processInfo.systemUptime
        cornerCounter.update(level: level,
                             elapsed: now - (recordingStartedAtUptime ?? now),
                             now: now)
    }

    /// `wordCount` есть только у удачной вставки: счётчик покажет итог.
    func finishEdgeGlow(success: Bool, wordCount: Int? = nil) {
        edgeGlow.finish(success: success)
        cornerCounter.finish(success: success, wordCount: wordCount)
    }

    /// Запись кончилась без распознавания (отмена, сбой, сон).
    func hideEdgeGlow() {
        edgeGlow.hide()
        cornerCounter.hide()
    }

    /// Вызывается из hideRecordingHUD. Во время записи тот же путь дёргается
    /// каждым тиком при выключенной капсуле — свет там гасить нельзя.
    func hideEdgeGlowUnlessRecording() {
        guard !isRecording else { return }
        hideEdgeGlow()
    }
}
