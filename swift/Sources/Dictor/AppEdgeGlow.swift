import AppKit

// Связь света по краям с жизнью диктовки. Свет живёт отдельно от капсулы:
// его не останавливают ни выключенная капсула, ни постоянная капсула на
// экране — это два независимых индикатора.
extension DictorApp {
    func showEdgeGlow(_ phase: EdgeGlowController.Phase) {
        guard settings.edgeGlowEnabled else {
            edgeGlow.tearDown()
            return
        }
        edgeGlow.show(phase: phase, palette: settings.edgeGlowPalette)
    }

    func updateEdgeGlow(level: Float) {
        edgeGlow.update(level: level)
    }

    func finishEdgeGlow(success: Bool) {
        edgeGlow.finish(success: success)
    }

    /// Вызывается из hideRecordingHUD. Во время записи тот же путь дёргается
    /// каждым тиком при выключенной капсуле — свет там гасить нельзя.
    func hideEdgeGlowUnlessRecording() {
        guard !isRecording else { return }
        edgeGlow.hide()
    }
}
