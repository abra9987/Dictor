import Foundation

#if DEBUG
extension DictorSelfTest {
    /// Окно открыто рядом, человек диктует: подвал остаётся на «Готово», а
    /// счётчики обновляются, даже когда «История» выключена.
    static func testWindowDuringDictation() throws {
        func status(_ name: String, modelReady: Bool = true,
                    change: (inout AgentRuntimeState) -> Void = { _ in }) -> ServiceStatusKind {
            var state = AgentRuntimeState(status: name, detail: "", updatedAt: 0, pid: 1,
                                          isReady: true, isRecording: false, isTranscribing: false,
                                          speechModelReady: modelReady, missingPermissions: [],
                                          hotkeyName: "", triggerMode: "")
            state.medianLatencyMilliseconds = 180
            change(&state)
            return serviceStatusKind(forRuntimeState: state)
        }
        let ready = status("ready")
        try expect(ready.identity, equals: "ready", "an idle service is ready")
        for name in ["recording", "transcribing"] {
            try expect(status(name), equals: ready,
                       "«\(name)» is a working service, not one that is starting up")
        }
        try expect(status("starting").identity, equals: "warmingUp",
                   "a loaded model that is not listening yet is still warming up")
        try expect(status("starting", modelReady: false).identity, equals: "starting",
                   "without a model the service is starting")
        try expect(status("starting", modelReady: false) { $0.downloadProgressFraction = 0.4 }.identity,
                   equals: "downloading", "a model download is named as such")
        try expect(status("starting", modelReady: false) {
            $0.verifiedModelFiles = 3
            $0.totalModelFiles = 21
        }, equals: .verifying(done: 3, total: 21), "file verification keeps its numbers")
        try expect(status("paused"), equals: .paused, "a pause is shown as a pause")
        try expect(status("error"), equals: .failed, "an error is shown as an error")
        try expect(serviceStatusKind(forRuntimeState: nil), equals: .starting,
                   "no state file yet means the service is starting")

        try MainActor.assumeIsolated {
            let settings = Settings.shared
            let savedUsage = settings.dailyDictationUsage
            let savedLimit = settings.recentTranscriptLimit
            defer {
                settings.dailyDictationUsage = savedUsage
                settings.recentTranscriptLimit = savedLimit
            }
            settings.recentTranscriptLimit = .off
            let panel = DictorControlPanelApp()
            for section in [MainWindowSection.today, .stats] {
                panel.mainSection = section
                settings.dailyDictationUsage = [DailyDictationUsage(day: "2026-12-21", dictationCount: 1,
                                                                    characterCount: 100)]
                let before = panel.renderFingerprint()
                settings.dailyDictationUsage = [DailyDictationUsage(day: "2026-12-21", dictationCount: 2,
                                                                    characterCount: 160)]
                try expect(panel.renderFingerprint() == before, equals: false,
                           "a dictation must redraw the counters of \(section) with History off")
            }
        }
        try expect(windowUsageFingerprint([]), equals: "", "no statistics, nothing to redraw")
    }
}
#endif
