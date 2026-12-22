import AppKit
import ServiceManagement

extension DictorControlPanelApp {
    func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(timeInterval: 0.75,
                                            target: self,
                                            selector: #selector(refreshTimerFired(_:)),
                                            userInfo: nil,
                                            repeats: true)
        refreshTimer?.tolerance = 0.15
    }

    @objc private func refreshTimerFired(_ timer: Timer) {
        refresh()
    }

    func refresh(force: Bool = false) {
        guard let window else { return }
        // Выделение в тексте диктовки живёт ровно до следующей пересборки
        // вида, а таймер тикает каждые 0.75 с. Пока пользователь держит
        // выделение в активном окне, фон подождёт — иначе копировать кусок
        // невозможно. Ушёл в другое приложение — окно снова живое, иначе
        // забытое выделение заморозило бы счётчики и список навсегда.
        if !force, window.isKeyWindow,
           historyDetailTranscriptView?.hasSelection == true { return }
        if !force, SDToggle.movingKnobs > 0 { return }
        _ = settings.refreshFromDisk()
        if onboardingFlow != nil {
            applyOnboarding()
            return
        }
        let fingerprint = renderFingerprint()
        guard force || fingerprint != lastRenderFingerprint else { return }
        lastRenderFingerprint = fingerprint
        // Вид пересобирается целиком, поэтому фокус и каретку поиска
        // приходится снимать до замены и возвращать после.
        let focusState = capturedSearchFocusState(in: window)
        let focusKey = SDFocusKey(window.firstResponder)
        let historyScroll = capturedHistoryScroll()
        let settingsScroll = capturedSettingsScroll(in: window)
        // Главное окно по макету 6a: сайдбар + раздел, включая настройки.
        window.title = "Dictor"
        window.contentView = makeMainWindowView()
        SDWindowKeyboard.adopt(window)
        restoreSearchFocus(focusState, in: window)
        restoreHistoryScroll(historyScroll, in: window)
        restoreSettingsScroll(settingsScroll, in: window)
        // После прокрутки: список истории возвращает фокус видимой строке.
        if !focusState.hadFocus, let view = window.contentView { focusKey?.restore(in: view) }
    }

    /// Пересборка после тумблера — когда ручка уже доехала. Вид меняется
    /// целиком, и мгновенная пересборка обрывала ход на полпути: тумблер
    /// снова «щёлкал», а не ездил.
    func refreshAfterToggle() {
        DispatchQueue.main.asyncAfter(deadline: .now() + SDToggle.knobDuration) { [weak self] in
            self?.refresh(force: true)
        }
    }

    // MARK: - Прокрутка настроек

    /// Метка скролла вкладок настроек: по ней пересборка находит его до и
    /// после замены вида. Без этого любой тумблер, который перестраивает
    /// окно (свет, второе сочетание, история), отбрасывал прокрутку наверх —
    /// человек терял строку, которую только что переключил. Вкладка вписана
    /// в метку: к пересборке settingsTab уже новый, а прокрутка принадлежит
    /// той вкладке, что была на экране.
    static let settingsScrollPrefix = "dictor.settings.scroll:"

    static func settingsScrollIdentifier(tab: String) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier(settingsScrollPrefix + tab)
    }

    private struct SettingsScrollState {
        let tab: String
        let offset: CGFloat
    }

    func settingsScrollView(in window: NSWindow) -> NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView,
               scroll.identifier?.rawValue.hasPrefix(Self.settingsScrollPrefix) == true {
                return scroll
            }
            for child in view.subviews {
                if let found = find(child) { return found }
            }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    /// «Вкладка» списка слов: «Словарь» — раздел окна, но место в прокрутке
    /// держит тем же способом, что и настройки.
    static let dictionaryScrollTab = "dictionary-section"

    private func capturedSettingsScroll(in window: NSWindow) -> SettingsScrollState? {
        guard let scroll = settingsScrollView(in: window) else { return nil }
        let tab = String(scroll.identifier?.rawValue
            .dropFirst(Self.settingsScrollPrefix.count) ?? "")
        return SettingsScrollState(tab: tab, offset: scroll.contentView.bounds.origin.y)
    }

    private func restoreSettingsScroll(_ state: SettingsScrollState?, in window: NSWindow) {
        // Другая вкладка — другой список: её открывают с начала.
        let current: String
        switch mainSection {
        case .settings: current = settingsTab
        case .dictionary: current = Self.dictionaryScrollTab
        case .today, .history, .stats: return
        }
        guard let state, state.offset > 0, state.tab == current,
              let scroll = settingsScrollView(in: window) else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let maxOffset = max(0, (scroll.documentView?.frame.height ?? 0)
                               - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(state.offset, maxOffset)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Запрос и фильтр вместе определяют, какой список показан.
    private var historyScrollContext: String {
        "\(historyShowsPinnedOnly ? "pinned" : "all")|\(mainHistorySearch)"
    }

    private func capturedHistoryScroll() -> CGFloat? {
        guard mainSection == .history,
              mainHistoryScrollContext == historyScrollContext else { return nil }
        return mainHistoryListView?.verticalOffset
    }

    private func restoreHistoryScroll(_ offset: CGFloat?, in window: NSWindow) {
        mainHistoryScrollContext = historyScrollContext
        guard mainSection == .history, let offset, offset > 0,
              let list = mainHistoryListView else { return }
        // Таблица узнаёт свою высоту только после раскладки: до неё
        // прокручивать некуда.
        window.contentView?.layoutSubtreeIfNeeded()
        list.verticalOffset = offset
    }

    /// Было ли поле поиска в фокусе и где стояла каретка. Раньше фокус
    /// возвращался только при непустом запросе, поэтому стирание последнего
    /// символа выбрасывало из поля, а каретка всегда прыгала в конец.
    private struct SearchFocusState {
        let hadFocus: Bool
        let selectedRange: NSRange?
    }

    private func capturedSearchFocusState(in window: NSWindow) -> SearchFocusState {
        guard let field = mainHistorySearchField,
              let editor = field.currentEditor(),
              window.firstResponder === editor else {
            return SearchFocusState(hadFocus: false, selectedRange: nil)
        }
        return SearchFocusState(hadFocus: true, selectedRange: editor.selectedRange)
    }

    private func restoreSearchFocus(_ state: SearchFocusState, in window: NSWindow) {
        guard state.hadFocus, let field = mainHistorySearchField else { return }
        window.makeFirstResponder(field)
        guard let editor = field.currentEditor() else { return }
        let length = (field.stringValue as NSString).length
        if let range = state.selectedRange,
           range.location + range.length <= length {
            editor.selectedRange = range
        } else {
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }


    /// Состояние объекта входа, не старше пяти секунд.
    ///
    /// Вопрос к системе — межпроцессный вызов на 80–90 мс, а отпечаток окна
    /// считается каждые 0,75 с на главном потоке: окно каждую секунду
    /// замирало на десятую её часть ради значения, которое меняется раз в
    /// жизни. Снаружи — в Системных настройках — его всё ещё могут
    /// переключить, поэтому ответ не вечный; пять секунд опоздания здесь
    /// не видны.
    func loginItemStatus() -> SMAppService.Status {
        let now = ProcessInfo.processInfo.systemUptime
        if let reading = loginItemStatusReading, now - reading.readAt < 5 {
            return reading.status
        }
        let status = SMAppService.mainApp.status
        loginItemStatusReading = (status, now)
        return status
    }

    /// «Служба запущена» для окна.
    ///
    /// Пока служба остановлена, полная проверка каждый раз запускает
    /// `pgrep` и ждёт его на главном потоке, а окно спрашивало дважды за
    /// тик (статус и отпечаток) — два дочерних процесса каждые 0,75 с всё
    /// время, что окно открыто. Отрицательный ответ поиска живёт две
    /// секунды; запустившаяся служба видна сразу — по записанному ею PID.
    /// Во время запуска и остановки ответ всегда свежий.
    func agentRunningForWindow() -> Bool {
        if DictorAgentService.isAgentAliveByRuntimeState() {
            agentProcessSearchReading = nil
            return true
        }
        let now = ProcessInfo.processInfo.systemUptime
        if serviceOperation == nil,
           let reading = agentProcessSearchReading, now - reading.readAt < 2 {
            return reading.running
        }
        let running = !DictorAgentService.agentProcessIDs().isEmpty
        agentProcessSearchReading = (running, now)
        return running
    }

    func renderFingerprint() -> String {
        let state = AgentRuntimeStateStore.read()
        let permissions = Permission.allCases.map { Permissions.isGranted($0) ? "1" : "0" }.joined()
        let stateToken: String
        if serviceOperation != nil {
            stateToken = "operation"
        } else {
            let rawStatus = state?.status ?? "none"
            let isHealthyRuntimeState = state?.isDictationWorking == true
            stateToken = [isHealthyRuntimeState ? "ready" : rawStatus,
                          isHealthyRuntimeState ? "" : state?.detail ?? "",
                          state?.downloadProgressFraction.map { String(format: "%.2f", $0) } ?? "",
                          String(state?.pid ?? 0),
                          state?.speechModelReady == true ? "1" : "0"].joined(separator: "|")
        }
        let historyEntries = settings.recentTranscriptEntries
        let newestHistory = historyEntries.first
        // Состояние службы — уже выдержавшее паузу (8c), а не сырое: иначе
        // созревшая пауза не доживёт до экрана. Отпечаток к этому моменту уже
        // не меняется, и refresh вышел бы на раннем `return`.
        let statusToken: String = "status:\(currentServiceStatus().fingerprint)"
        // Время перестраивает окно только там, где оно на экране. Пересборка
        // меняет вид целиком, и в «Словаре» с «Настройками» минутный тик
        // выбивал бы фокус из поля, в которое человек печатает.
        let clockToken: String
        switch mainSection {
        case .today, .history:
            clockToken = windowClockFingerprint(now: Date(),
                                                newestEntryAt: newestHistory?.createdAt,
                                                calendar: .current)
        case .stats:
            clockToken = windowClockFingerprint(now: Date(), newestEntryAt: nil, calendar: .current)
        case .dictionary, .settings:
            clockToken = ""
        }
        // Счётчики живут отдельно от истории: при выключенной «Истории» новая
        // диктовка меняет только их. В остальных разделах их нет на экране.
        let usageToken = mainSection == .today || mainSection == .stats
            ? windowUsageFingerprint(settings.dailyDictationUsage) : ""
        let parts: [String] = [statusToken,
                language.rawValue,
                "section:\(mainSection.rawValue):\(statsPeriod.rawValue)",
                "history:\(historyEntries.count):" +
                    "\(newestHistory?.createdAt?.timeIntervalSince1970 ?? 0)",
                "search:\(mainHistorySearch)",
                "clock:" + clockToken,
                "usage:" + usageToken,
                serviceOperation?.rawValue ?? "idle",
                updateStateFingerprint(),
                agentRunningForWindow() ? "running" : "stopped",
                stateToken,
                permissions,
                settings.configuredHotkey.name,
                settings.configuredEnterHotkey.name,
                settings.primaryCompletionBehavior.rawValue,
                settings.alternateCompletionEnabled ? "alternate-on" : "alternate-off",
                settings.triggerMode.rawValue,
                "suffix:\(settings.pasteSuffix.rawValue)",
                settings.recordingHUDRecordingColor.rawValue,
                settings.recordingHUDTranscribingColor.rawValue,
                settings.recordingHUDBackgroundStyle.rawValue,
                settings.recordingHUDSize.rawValue,
                // Настройки, которые меняются и извне окна — из меню-бара и
                // агентом. Без них окно не перерисовывалось, и клик по
                // устаревшему тумблеру перещёлкивал только что сделанное.
                String(settings.enterDelayMilliseconds),
                settings.playFeedbackSounds ? "sounds-on" : "sounds-off",
                settings.muteWhileRecording ? "mute-on" : "mute-off",
                "login-item:\(loginItemStatus().rawValue)",
                settings.checkForUpdates ? "updates-on" : "updates-off",
                settings.earlyTranscriptionEnabled ? "early-on" : "early-off",
                settings.removeFillerWords ? "fillers-on" : "fillers-off",
                settings.builtInSpellingsEnabled ? "spellings-on" : "spellings-off",
                settings.latinTermRestorationsEnabled ? "latin-on" : "latin-off",
                settings.phoneticTermMatchingEnabled ? "phonetic-on" : "phonetic-off",
                "script:\(settings.dictationLanguage.rawValue)",
                "input:\(settings.inputDevice)",
                settings.floatingCapsuleEnabled ? "capsule-on" : "capsule-off",
                settings.showRecordingWaveform ? "hud-on" : "hud-off",
                settings.showInDock ? "dock-on" : "dock-off",
                settings.recordingHUDPlacement.rawValue,
                "limit:\(settings.recentTranscriptLimit.rawValue)",
                // Словарь и его файл синхронизации меняются и службой (скан
                // файла, конфликт останавливает синк): без них вкладка
                // показывает вчерашний список и «включённый» синк, которого
                // уже нет.
                "sync:\(settings.transcriptCorrectionsSyncFile)",
                "corr:\(settings.transcriptCorrections.count):" +
                    String(settings.transcriptCorrections
                        .map { "\($0.source)→\($0.replacement)" }
                        .joined(separator: "|").hashValue),
                settings.speechModelProfile.rawValue,
                "micFallback:\(state?.inputFallbackDeviceName ?? "")",
                "repair:\(permissionRepairNotes.count)",
                (AgentRuntimeStateStore.read()?.missingPermissions ?? []).sorted().joined(separator: ",")]
        return parts.joined(separator: "::")
    }

    private func updateStateFingerprint() -> String {
        switch updateState {
        case .notChecked:
            // Подпись этого состояния зависит от тумблера автопроверки —
            // без него в отпечатке строка не перерисуется при переключении.
            return "notChecked:\(settings.checkForUpdates)"
        case .checking:
            return "checking"
        case .upToDate(let version):
            return "current:\(version)"
        case .available(let release):
            return "available:\(release.version)"
        case .preparing(let version, let phase):
            return "preparing:\(version):\(phase)"
        case .checkFailed(let message):
            return "checkFailed:\(message)"
        case .failed(let message):
            return "failed:\(message)"
        }
    }
}
