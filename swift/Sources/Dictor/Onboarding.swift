import AppKit

// Онбординг: пять шагов, которые ведут от «что это» до первой удачной
// диктовки. Живёт в главном окне (см. OnboardingPage.swift и
// OnboardingSteps.swift); здесь — только состояние и правила переходов.
//
// 1 приветствие → 2 языки → 3 права macOS (выдаются по очереди) → 4 загрузка
// модели → 5 «попробуйте прямо здесь». Шаги переключаются сами по реальному
// состоянию: права выданы → модель готова → первая диктовка попала в историю.

enum OnboardingStep: Int, CaseIterable {
    case welcome
    case languages
    case permissions
    case model
    case practice
}

/// Снимок мира для рендера шага. В приложении собирается из
/// Permissions/AgentRuntimeStateStore/Settings; в превью — задаётся руками.
struct OnboardingSnapshot {
    var granted: Set<Permission>
    var modelReady: Bool
    var downloadFraction: Double?
    var hotkeyCaps: [String]
    var practice: OnboardingPractice
    var language: InterfaceLanguage
    /// Держать клавишу или нажать дважды: первый запуск учит тому, как она
    /// настроена.
    var triggerMode: TriggerMode
    /// Служба сообщила об ошибке, а модели так и нет: ждать больше нечего.
    var modelFailed = false
    /// Мониторинг ввода просили давно, а его всё не видно: предложить
    /// перезапустить диктовку.
    var offersPermissionRestart = false
    /// Окно видит мониторинг ввода, а работающая служба — нет: хоткей молчит,
    /// и дальше идти рано.
    var serviceMissesInput = false
}

/// Удалась ли пробная диктовка — и где её теперь искать.
enum OnboardingPractice: Equatable {
    case waiting
    case inHistory
    /// «История» выключена: кроме поля, текста нигде нет.
    case inField
}

/// Свежая запись, а не выросший счёт: в полном архиве новая запись вытесняет
/// старую, и счёт стоит. А при выключенной «Истории» судить можно только по
/// тексту в самом поле.
func onboardingPractice(newestEntryAt: Date?, startedAt: Date,
                        historyOff: Bool, fieldText: String) -> OnboardingPractice {
    if let newestEntryAt, newestEntryAt > startedAt { return .inHistory }
    let hasText = !fieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return historyOff && hasText ? .inField : .waiting
}

/// «error» служба пишет и о микрофоне, и о хоткее; о модели — только пока её нет.
func onboardingModelFailed(status: String?, speechModelReady: Bool?) -> Bool {
    status == "error" && speechModelReady == false
}

@MainActor
final class OnboardingFlow {
    private(set) var step: OnboardingStep
    private let settings = Settings.shared
    private let startedAt = Date()
    private var inputMonitoringAskedAt: Date?
    private var serviceMissesSince: Date?

    private init(step: OnboardingStep) {
        self.step = step
    }

    /// Возвращает поток, если онбординг нужно показать, иначе nil.
    static func makeIfNeeded(force: Bool) -> OnboardingFlow? {
        let settings = Settings.shared
        let granted = Set(Permission.allCases.filter { Permissions.isGranted($0) })
        let permissionsMissing = granted.count < Permission.allCases.count
        let modelReady = AgentRuntimeStateStore.read()?.speechModelReady ?? false
        let serviceMisses = PermissionsDoctor.serviceMissesInput()
        log("onboarding check: force=\(force) completed=\(settings.onboardingCompleted) " +
            "granted=\(granted.count)/\(Permission.allCases.count) " +
            "serviceMissesInput=\(serviceMisses) modelReady=\(modelReady) entries=\(settings.recentTranscriptEntries.count)")

        guard let step = firstStep(force: force, completed: settings.onboardingCompleted,
                                   permissionsMissing: permissionsMissing, serviceMissesInput: serviceMisses,
                                   modelReady: modelReady,
                                   hasHistory: !settings.recentTranscriptEntries.isEmpty) else {
            log("onboarding: skipped (\(settings.onboardingCompleted ? "already completed" : "everything already set up"))")
            settings.onboardingCompleted = true
            return nil
        }
        log("onboarding: presenting at step \(step)")
        return OnboardingFlow(step: step)
    }

    /// С какого шага начать; `nil` — показывать нечего.
    ///
    /// Онбординг нельзя «пройти навсегда». Если разрешений нет, приложение не
    /// работает вообще, и человек остаётся наедине с молчащим хоткеем — так
    /// было после переустановки, когда macOS сбросил TCC из-за смены подписи.
    /// В этом случае возвращаемся независимо от флага.
    nonisolated static func firstStep(force: Bool, completed: Bool, permissionsMissing: Bool,
                                      serviceMissesInput: Bool, modelReady: Bool,
                                      hasHistory: Bool) -> OnboardingStep? {
        if force { return .welcome }
        // Возвращающийся человек уже знает, что это за приложение — ведём
        // сразу к разрешениям, а не к приветствию.
        if permissionsMissing { return completed ? .permissions : .welcome }
        // Окно macOS перезапустила после выдачи, а службу нет: молчит она.
        if serviceMissesInput { return .permissions }
        if completed { return nil }
        if !modelReady { return .model }
        // Всё уже настроено (обновление с прошлой версии) — не мешаем.
        return hasHistory ? nil : .practice
    }

    /// Нажали «Разрешить» или «Перезапустить»: дать время, прежде чем
    /// предлагать перезапуск (снова).
    func noteInputMonitoringAsked() {
        inputMonitoringAskedAt = Date()
    }

    func currentSnapshot(practiceFieldText: String = "",
                         serviceMissesInput: Bool = PermissionsDoctor.serviceMissesInput(),
                         now: Date = Date()) -> OnboardingSnapshot {
        let runtime = AgentRuntimeStateStore.read()
        let newest = settings.recentTranscriptEntries.first
        let practice = onboardingPractice(newestEntryAt: newest?.createdAt, startedAt: startedAt,
                                          historyOff: settings.recentTranscriptLimit == .off,
                                          fieldText: practiceFieldText)
        let granted = PermissionsDoctor.grantedNow()
        serviceMissesSince = serviceMissesInput ? serviceMissesSince ?? now : nil
        return OnboardingSnapshot(
            granted: granted,
            modelReady: runtime?.speechModelReady ?? false,
            downloadFraction: runtime?.downloadProgressFraction,
            hotkeyCaps: keycapLabels(for: settings.configuredHotkey,
                                     language: settings.interfaceLanguage),
            practice: practice,
            language: settings.interfaceLanguage,
            triggerMode: settings.triggerMode,
            modelFailed: onboardingModelFailed(status: runtime?.status,
                                               speechModelReady: runtime?.speechModelReady),
            offersPermissionRestart: shouldOfferPermissionRestart(
                granted: granted, askedAt: inputMonitoringAskedAt,
                serviceMissesSince: serviceMissesSince, now: now),
            serviceMissesInput: serviceMissesInput
        )
    }

    /// Автопереходы по реальному состоянию. Назад шаги не едут: увидев
    /// «выдано», человек не должен через секунду увидеть снова «разрешите».
    func advance(with snapshot: OnboardingSnapshot) {
        switch step {
        case .welcome, .languages:
            break
        case .permissions:
            if snapshot.granted.count == Permission.allCases.count {
                step = Self.stepAfterPermissions(snapshot)
            }
        case .model:
            // Назад — только к перезапуску: галочки у разрешений остаются, а
            // проба с молчащим хоткеем не удалась бы без объяснений.
            step = Self.stepAfterPermissions(snapshot)
        case .practice:
            break
        }
    }

    /// Разрешения выданы: чего не хватает ещё.
    private static func stepAfterPermissions(_ snapshot: OnboardingSnapshot) -> OnboardingStep {
        if !snapshot.modelReady { return .model }
        return snapshot.serviceMissesInput ? .permissions : .practice
    }

    /// Кнопка «Настроить за минуту» на первом шаге.
    func start() {
        guard step == .welcome else { return }
        step = .languages
    }

    /// «Продолжить» на шаге языков: дальше — первое, чего ещё не хватает.
    func chooseLanguages(_ languages: DictationLanguage, with snapshot: OnboardingSnapshot) {
        guard step == .languages else { return }
        settings.dictationLanguage = languages
        step = snapshot.granted.count < Permission.allCases.count
            ? .permissions : Self.stepAfterPermissions(snapshot)
    }
}

// MARK: - Экспорт превью

@MainActor
func exportOnboardingPreviews(to directory: URL, language: InterfaceLanguage = .russian) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let size = MAIN_WINDOW_SIZE
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless],
                          backing: .buffered,
                          defer: false)
    window.colorSpace = .sRGB

    var exported = 0
    for (suffix, appearanceName) in [("light", NSAppearance.Name.aqua),
                                     ("dark", NSAppearance.Name.darkAqua)] {
        window.appearance = NSAppearance(named: appearanceName)
        // Режим клавиши меняет слова на двух шагах; «-hold» — второй из них.
        // И состояния, до которых дело доходит, только когда что-то сломалось.
        let frames = OnboardingStep.allCases.map {
            ($0, "", previewSnapshot(for: $0, language: language, triggerMode: .toggle))
        } + [OnboardingStep.welcome, .practice].map {
            ($0, "-hold", previewSnapshot(for: $0, language: language, triggerMode: .hold))
        } + troubledSnapshots(language: language)
        for (step, variant, snapshot) in frames {
            let page = OnboardingPageView(language: language, actions: nil)
            window.contentView = page
            page.apply(step: step, snapshot: snapshot)
            window.layoutIfNeeded()

            guard let view = window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                continue
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            let name = "onboarding-\(step.rawValue + 1)\(variant)-\(suffix).png"
            try data.write(to: directory.appendingPathComponent(name))
            exported += 1
        }
    }
    window.contentView = nil
    log("onboarding previews exported: \(exported) → \(directory.path)")
}

/// Шаги, на которых что-то идёт не как обычно, — для снимков и для проверки ширины.
@MainActor
func troubledSnapshots(language: InterfaceLanguage) -> [(OnboardingStep, String, OnboardingSnapshot)] {
    var failed = previewSnapshot(for: .model, language: language, triggerMode: .toggle)
    failed.downloadFraction = nil
    failed.modelFailed = true
    var unsaved = previewSnapshot(for: .practice, language: language, triggerMode: .toggle)
    unsaved.practice = .inField
    var unnoticed = previewSnapshot(for: .permissions, language: language, triggerMode: .toggle)
    unnoticed.offersPermissionRestart = true
    var deaf = unnoticed
    deaf.granted = Set(Permission.allCases)
    deaf.serviceMissesInput = true
    return [(.permissions, "-restart", unnoticed), (.permissions, "-service-behind", deaf),
            (.model, "-failed", failed), (.practice, "-history-off", unsaved)]
}

@MainActor
func previewSnapshot(for step: OnboardingStep,
                             language: InterfaceLanguage,
                             triggerMode: TriggerMode) -> OnboardingSnapshot {
    let caps = keycapLabels(for: Settings.shared.configuredHotkey, language: language)
    switch step {
    case .welcome, .languages:
        return OnboardingSnapshot(granted: [], modelReady: false, downloadFraction: nil,
                                  hotkeyCaps: caps, practice: .waiting,
                                  language: language,
                                  triggerMode: triggerMode)
    case .permissions:
        return OnboardingSnapshot(granted: [.microphone], modelReady: false,
                                  downloadFraction: nil, hotkeyCaps: caps,
                                  practice: .waiting, language: language,
                                  triggerMode: triggerMode)
    case .model:
        return OnboardingSnapshot(granted: Set(Permission.allCases), modelReady: false,
                                  downloadFraction: 0.64, hotkeyCaps: caps,
                                  practice: .waiting, language: language,
                                  triggerMode: triggerMode)
    case .practice:
        return OnboardingSnapshot(granted: Set(Permission.allCases), modelReady: true,
                                  downloadFraction: 1, hotkeyCaps: caps,
                                  practice: .inHistory, language: language,
                                  triggerMode: triggerMode)
    }
}

#if DEBUG
extension DictorSelfTest {
    /// Первый запуск учит тому режиму, который включён: по умолчанию клавишу
    /// нажимают, и «отпустите» оставляло новичка с бесконечной записью.
    static func testOnboardingTeachesTheTriggerMode() throws {
        try MainActor.assumeIsolated {
            @MainActor func texts(in view: NSView) -> [String] {
                ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { texts(in: $0) }
            }
            for language in [InterfaceLanguage.russian, .english] {
                for mode in [TriggerMode.toggle, .hold] {
                    for step in [OnboardingStep.welcome, .practice] {
                        let page = OnboardingPageView(language: language, actions: nil)
                        page.apply(step: step, snapshot: previewSnapshot(for: step, language: language,
                                                                         triggerMode: mode))
                        let shown = texts(in: page).joined(separator: " ").lowercased()
                        let asksToHold = ["удерживайте", "зажмите", "отпустите", "hold", "release"]
                            .contains(where: shown.contains)
                        let asksToPress = ["нажмите", "press"].contains(where: shown.contains)
                        try expect(asksToHold, equals: mode == .hold,
                                   "\(step) in \(mode) mode, \(language): the wording must match the key")
                        try expect(asksToPress, equals: mode == .toggle,
                                   "\(step) in \(mode) mode, \(language): the press must be explained")
                    }
                    // Разрешения объясняются одинаково в обоих режимах.
                    let page = OnboardingPageView(language: language, actions: nil)
                    page.apply(step: .permissions, snapshot: previewSnapshot(
                        for: .permissions, language: language, triggerMode: mode))
                    let shown = texts(in: page).joined(separator: " ").lowercased()
                    try expect(["зажат", "отпуст", "held", "release"].contains(where: shown.contains),
                               equals: false, "permissions must not describe holding the key")
                }
            }
        }
    }
}
#endif
