import AppKit

#if DEBUG
/// Кто слушает кнопки онбординга в тестах: настоящее окно перезапустило бы службу.
@MainActor
private final class OnboardingActionsProbe: OnboardingPageActions {
    var calls: [String] = []
    func onboardingStartTapped() { calls.append("start") }
    func onboardingLanguagesChosen(_ languages: DictationLanguage) { calls.append("languages") }
    func onboardingGrantTapped(_ permission: Permission) { calls.append("grant") }
    func onboardingRetryModelTapped() { calls.append("retry") }
    func onboardingRecheckPermissionTapped() { calls.append("recheck") }
    func onboardingSkipTapped() { calls.append("skip") }
    func onboardingFinishTapped() { calls.append("finish") }
}

extension DictorSelfTest {
    @MainActor
    private static func visibleTexts(in view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? [])
            + view.subviews.flatMap { visibleTexts(in: $0) }
    }

    @MainActor
    private static func visibleButton(titled title: String, in view: NSView) -> NSButton? {
        guard !view.isHidden else { return nil }
        if let button = view as? NSButton, button.title == title { return button }
        for child in view.subviews {
            if let found = visibleButton(titled: title, in: child) { return found }
        }
        return nil
    }

    /// Сорвавшаяся загрузка модели говорит об этом и даёт повторить: раньше
    /// шаг молча стоял на 0 % и «ждал службу».
    static func testOnboardingShowsModelFailure() throws {
        try expect(onboardingModelFailed(status: "error", speechModelReady: false), equals: true,
                   "an error without a model is a model failure")
        try expect(onboardingModelFailed(status: "error", speechModelReady: true), equals: false,
                   "an error with the model in place is about something else")
        try expect(onboardingModelFailed(status: "loading", speechModelReady: false), equals: false,
                   "loading is not a failure")
        try expect(onboardingModelFailed(status: nil, speechModelReady: nil), equals: false,
                   "no service state yet is not a failure")

        try MainActor.assumeIsolated {
            for (language, title, failure) in [(InterfaceLanguage.russian, "Повторить", "не удалось загрузить"),
                                               (.english, "Try again", "couldn’t load the model")] {
                let probe = OnboardingActionsProbe()
                let page = OnboardingPageView(language: language, actions: probe)
                page.frame = NSRect(origin: .zero, size: MAIN_WINDOW_SIZE)
                guard let failed = troubledSnapshots(language: language).first(where: { $0.0 == .model })?.2 else {
                    throw SelfTestFailure.failed("no snapshot of a failed model")
                }
                let downloading = previewSnapshot(for: .model, language: language, triggerMode: .toggle)
                // Дважды туда и обратно: вид один на весь онбординг.
                for _ in 0..<2 {
                    page.apply(step: .model, snapshot: failed)
                    page.layoutSubtreeIfNeeded()
                    try expect(visibleTexts(in: page).contains(failure), equals: true,
                               "a failed load must be named, \(language)")
                    guard let retry = visibleButton(titled: title, in: page) else {
                        throw SelfTestFailure.failed("no way to retry a failed load, \(language)")
                    }
                    let centre = retry.convert(NSPoint(x: retry.bounds.midX, y: retry.bounds.midY), to: page)
                    try expect(page.hitTest(centre) === retry, equals: true,
                               "a click on the retry button does not reach it, \(language)")
                    probe.calls = []
                    _ = retry.target?.perform(retry.action, with: retry)
                    try expect(probe.calls, equals: ["retry"], "the retry button must ask for a retry")

                    page.apply(step: .model, snapshot: downloading)
                    try expect(visibleTexts(in: page).contains(failure), equals: false,
                               "a running download must not look failed, \(language)")
                    try expect(visibleButton(titled: title, in: page) == nil, equals: true,
                               "a running download needs no retry, \(language)")
                }
            }
        }
    }

    /// Удачная проба называется удачной и без «Истории», и при полном архиве:
    /// раньше успех считали по выросшему счёту записей.
    static func testOnboardingPracticeSucceedsWithoutHistory() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func outcome(newest: TimeInterval?, off: Bool, field: String) -> OnboardingPractice {
            onboardingPractice(newestEntryAt: newest.map { start.addingTimeInterval($0) }, startedAt: start,
                               historyOff: off, fieldText: field)
        }
        try expect(outcome(newest: 5, off: false, field: "проба"), equals: .inHistory,
                   "a fresh entry is a success, however full the archive is")
        try expect(outcome(newest: -5, off: true, field: "проба"), equals: .inField,
                   "with History off the text in the field is the proof")
        try expect(outcome(newest: nil, off: true, field: " \n"), equals: .waiting,
                   "an empty field proves nothing")
        try expect(outcome(newest: -5, off: false, field: "набрано руками"), equals: .waiting,
                   "with History on typing by hand must not pass for a dictation")

        try MainActor.assumeIsolated {
            for (language, saved, unsaved) in [(InterfaceLanguage.russian, "попал в историю", "история выключена"),
                                               (.english, "in your history", "history is off")] {
                let page = OnboardingPageView(language: language, actions: nil)
                var snapshot = previewSnapshot(for: .practice, language: language, triggerMode: .toggle)
                snapshot.practice = .waiting
                page.apply(step: .practice, snapshot: snapshot)
                let waiting = visibleTexts(in: page).joined(separator: " ")
                try expect(waiting.contains(saved) || waiting.contains(unsaved), equals: false,
                           "nothing is done before the first dictation, \(language)")
                for (practice, expected, wrong) in [(OnboardingPractice.inField, unsaved, saved),
                                                    (.inHistory, saved, unsaved)] {
                    snapshot.practice = practice
                    page.apply(step: .practice, snapshot: snapshot)
                    let shown = visibleTexts(in: page).joined(separator: " ")
                    try expect(shown.contains(expected) && !shown.contains(wrong), equals: true,
                               "\(practice), \(language): say where the text really is")
                }
                // Текст из поля доходит до решения.
                @MainActor func editor(in view: NSView) -> NSTextView? {
                    (view as? NSTextView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
                }
                editor(in: page)?.string = "проба"
                try expect(page.practiceFieldText, equals: "проба", "the page must report the practice field")
            }
        }
    }

    /// Тумблер мониторинга ввода включён, а окно этого не видит: через десять
    /// секунд шаг предлагает перезапуск, а перезапущенной службе верит.
    static func testOnboardingOffersPermissionRestart() throws {
        let asked = Date(timeIntervalSince1970: 1_800_000_000)
        func offers(_ granted: Set<Permission>, after seconds: TimeInterval?) -> Bool {
            shouldOfferPermissionRestart(granted: granted, askedAt: seconds.map { _ in asked },
                                         serviceMissesSince: nil, now: asked.addingTimeInterval(seconds ?? 0))
        }
        try expect(offers([.microphone], after: nil), equals: false, "nobody asked for it yet")
        try expect(offers([.microphone], after: 3), equals: false, "the person is still in System Settings")
        try expect(offers([.microphone], after: 11), equals: true, "a grant nobody sees needs a way out")
        try expect(offers([.microphone, .inputMonitoring], after: 60), equals: false, "a granted row needs nothing")

        let input = Permission.inputMonitoring, access = Permission.accessibility
        func effective(_ missing: [Permission]?, newer: Bool) -> Set<Permission> {
            effectivePermissions(seenHere: [.microphone], serviceMissing: missing?.map(\.rawValue),
                                 serviceIsNewer: newer)
        }
        try expect(effective([access], newer: true), equals: [.microphone, input],
                   "a service restarted after the grant knows better than the open window")
        try expect(effective([access], newer: false), equals: [.microphone],
                   "an older service may remember a grant that is gone")
        try expect(effective([access, input], newer: true), equals: [.microphone], "the service does not see it either")
        try expect(effective(nil, newer: true), equals: [.microphone], "no service, nobody to believe")
        try expect(effective([], newer: true), equals: [.microphone, input],
                   "only Input Monitoring is taken from the service")

        guard let own = processStartTime(pid: getpid()) else {
            throw SelfTestFailure.failed("the start time of a live process is unknown")
        }
        let age = Date().timeIntervalSince1970 - own
        try expect(age >= 0 && age < 3600, equals: true, "this test run did not start \(age) s ago")
        try expect(processStartTime(pid: 0), equals: nil, "a stopped service has no start time")

        try MainActor.assumeIsolated {
            for (language, title) in [(InterfaceLanguage.russian, "Перезапустить"), (.english, "Restart")] {
                let probe = OnboardingActionsProbe()
                let page = OnboardingPageView(language: language, actions: probe)
                var snapshot = previewSnapshot(for: .permissions, language: language, triggerMode: .toggle)
                page.apply(step: .permissions, snapshot: snapshot)
                try expect(visibleButton(titled: title, in: page) == nil, equals: true,
                           "no restart before it is needed, \(language)")
                snapshot.offersPermissionRestart = true
                page.apply(step: .permissions, snapshot: snapshot)
                guard let button = visibleButton(titled: title, in: page) else {
                    throw SelfTestFailure.failed("the restart offer has no button, \(language)")
                }
                _ = button.target?.perform(button.action, with: button)
                try expect(probe.calls, equals: ["recheck"], "the button must ask to re-check the permission")
            }
        }
    }

    /// Обратный случай: macOS перезапустила только окно, а служба помнит
    /// старый ответ. Настройка не идёт дальше к пробе с молчащим хоткеем.
    static func testOnboardingWaitsForServiceBehind() throws {
        let all = Set(Permission.allCases), input = Permission.inputMonitoring
        func misses(seen: Set<Permission> = Set(Permission.allCases), missing: [Permission]? = [.inputMonitoring],
                    alive: Bool = true, model: Bool = true) -> Bool {
            serviceMissesInputMonitoring(seenHere: seen, serviceMissing: missing?.map(\.rawValue),
                                         serviceAlive: alive, modelReady: model)
        }
        try expect(misses(), equals: true, "a live service that does not see the grant is deaf")
        try expect(misses(seen: all.subtracting([input])), equals: false, "nothing is granted yet")
        try expect(misses(missing: []), equals: false, "the service sees it")
        try expect(misses(alive: false), equals: false, "a dead service leaves an old list behind")
        try expect(misses(model: false), equals: false, "a loading service does not watch permissions yet")

        // Новое окно ничего не просило, а кнопка всё равно нужна; но не раньше,
        // чем служба успеет заметить разрешение сама.
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        func offers(after seconds: TimeInterval) -> Bool {
            shouldOfferPermissionRestart(granted: all, askedAt: nil, serviceMissesSince: since,
                                         now: since.addingTimeInterval(seconds))
        }
        try expect(offers(after: 2.5), equals: false, "the service may still notice by itself")
        try expect(offers(after: 5), equals: true, "a service that stays deaf must be restarted")

        // С какого шага начинает перезапущенное окно.
        func first(completed: Bool = false, missing: Bool = false, behind: Bool, model: Bool = true,
                   history: Bool = false) -> OnboardingStep? {
            OnboardingFlow.firstStep(force: false, completed: completed, permissionsMissing: missing,
                                     serviceMissesInput: behind, modelReady: model, hasHistory: history)
        }
        for completed in [false, true] {
            for history in [false, true] {
                try expect(first(completed: completed, behind: true, history: history), equals: .permissions,
                           "a reopened window must not skip past a deaf service")
            }
            try expect(first(completed: completed, missing: true, behind: false),
                       equals: completed ? .permissions : .welcome, "missing permissions bring setup back")
        }
        try expect(first(behind: false), equals: .practice, "everything is ready to try")
        try expect(first(behind: false, model: false), equals: .model, "the model is still loading")
        try expect(first(behind: false, history: true), equals: nil, "an updated app needs no setup")
        try expect(first(completed: true, behind: false, model: false), equals: nil, "setup is done once")

        try MainActor.assumeIsolated {
            let settings = Settings.shared
            let savedLanguage = settings.dictationLanguage
            defer { settings.dictationLanguage = savedLanguage }
            for (language, title, reason) in [(InterfaceLanguage.russian, "Перезапустить", "диктовка этого ещё не видит"),
                                              (.english, "Restart", "dictation has not noticed")] {
                guard let behind = troubledSnapshots(language: language)
                        .first(where: { $0.2.serviceMissesInput })?.2,
                      let flow = OnboardingFlow.makeIfNeeded(force: true) else {
                    throw SelfTestFailure.failed("no snapshot of a deaf service")
                }
                var ready = behind
                ready.modelReady = true
                var loading = previewSnapshot(for: .model, language: language, triggerMode: .toggle)
                loading.modelReady = false
                var healthy = ready
                healthy.serviceMissesInput = false

                // Отсчёт ведёт сам поток: расхождение прошло — начинаем заново.
                for (seconds, isBehind, offered) in [(0.0, true, false), (4, true, false), (6, true, true),
                                                     (7, false, false), (8, true, false), (13, true, true)] {
                    let shown = flow.currentSnapshot(serviceMissesInput: isBehind,
                                                     now: since.addingTimeInterval(seconds))
                    try expect(shown.serviceMissesInput, equals: isBehind, "the step must know the service is deaf")
                    try expect(shown.offersPermissionRestart, equals: offered,
                               "restart offer \(seconds) s after the window saw the grant")
                }

                flow.start()
                flow.chooseLanguages(savedLanguage, with: ready)
                try expect(flow.step, equals: .permissions, "the language step must not skip a deaf service")
                flow.advance(with: ready)
                try expect(flow.step, equals: .permissions, "ticks alone must not lead to a dead hotkey")
                // Перезапуск: модель грузится заново, и только потом видно, помог ли он.
                flow.advance(with: loading)
                try expect(flow.step, equals: .model, "a restarting service loads the model")
                flow.advance(with: ready)
                try expect(flow.step, equals: .permissions, "still deaf: back to the restart button")
                flow.advance(with: healthy)
                try expect(flow.step, equals: .practice, "the service sees it, go on")

                let probe = OnboardingActionsProbe()
                let page = OnboardingPageView(language: language, actions: probe)
                page.apply(step: .permissions, snapshot: ready)
                try expect(visibleTexts(in: page).contains { $0.contains(reason) }, equals: true,
                           "the step must say why it waits, \(language)")
                guard let button = visibleButton(titled: title, in: page) else {
                    throw SelfTestFailure.failed("a deaf service has no restart button, \(language)")
                }
                _ = button.target?.perform(button.action, with: button)
                try expect(probe.calls, equals: ["recheck"], "the button must ask for a restart")
            }
        }
    }
}
#endif
