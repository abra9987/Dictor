import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Отказ сменить сочетание: ждать просим, только когда ждать есть чего.
    static func testShortcutBlockedNoticeNamesRealStatus() throws {
        for language in [InterfaceLanguage.russian, .english] {
            let ready = serviceStatusPresentation(.ready(latencyMilliseconds: nil), language: language).title
            for kind in [ServiceStatusKind.starting, .warmingUp, .ready(latencyMilliseconds: nil)] {
                let notice = shortcutBlockedNotice(kind, language: language)
                try expect(notice.detail.contains(ready), equals: true,
                           "\(kind.identity), \(language): the status to wait for must exist on screen")
                try expect(notice.title == ready, equals: false,
                           "\(kind.identity), \(language): a refusal must not be titled «ready»")
            }
            for kind in [ServiceStatusKind.needsPermission(name: "X"), .failed, .noMicrophone] {
                let notice = shortcutBlockedNotice(kind, language: language)
                try expect(notice.title, equals: serviceStatusPresentation(kind, language: language).title,
                           "\(kind.identity), \(language): the refusal must name what is wrong")
                for wait in ["Дождитесь", "Wait", ready] {
                    try expect(notice.detail.contains(wait), equals: false,
                               "\(kind.identity), \(language): waiting does not help here")
                }
            }
        }
    }

    /// Выключенный автозапуск — не выключенная диктовка: служба работает
    /// дальше, и панель меню-бара обязана говорить о ней правду. А если
    /// службы и вправду нет, окно предлагает её запустить.
    static func testAutostartOffIsNotDictationOff() throws {
        try MainActor.assumeIsolated {
            let settings = Settings.shared
            let saved = settings.agentEnabled
            defer { settings.agentEnabled = saved }
            settings.agentEnabled = false
            // Панель рисует сама служба: раз рисует — она работает.
            try expect(DictorApp().quickPanelState().serviceStatus == .off, equals: false,
                       "with autostart off the running service must not call itself off")

            // Кнопку здесь не нажимаем: настоящее нажатие запустило бы службу.
            let panel = DictorControlPanelApp()
            for language in [InterfaceLanguage.russian, .english] {
                let off = serviceStatusPresentation(.off, language: language)
                try expect(off.primaryAction?.isEmpty ?? true, equals: false,
                           "a stopped service must offer to start, \(language)")
                for gone in ["в меню", "from the menu"] {
                    try expect(off.subtitle.contains(gone), equals: false,
                               "without the service there is no menu to point at, \(language)")
                }
            }
            let footer = panel.serviceStatusFooterPreview(for: .off, language: .russian)
            @MainActor func buttons(in view: NSView) -> [NSButton] {
                ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
            }
            try expect(buttons(in: footer).contains { $0.target != nil && $0.action != nil && !$0.isHidden },
                       equals: true, "the footer shows no button for a stopped service")
        }

        // Ни одной кнопки без действия — ни в одном состоянии.
        let kinds: [ServiceStatusKind] = [
            .ready(latencyMilliseconds: nil), .paused, .starting, .verifying(done: 1, total: 2),
            .downloading(fraction: nil, files: nil, totalFiles: nil), .warmingUp, .updating,
            .needsPermission(name: "x"), .failed, .noMicrophone, .off,
            .versionMismatch(running: "1", installed: "2"),
        ]
        for kind in kinds {
            try expect(serviceStatusPresentation(kind, language: .russian).primaryAction != nil,
                       equals: serviceStatusPrimaryRoute(kind) != nil,
                       "«\(kind.identity)»: the button and its action must come together")
        }
        try expect(serviceStatusPrimaryRoute(.off), equals: .start(enablingAutostart: false),
                   "starting once must not switch autostart back on")

        // Запуск кладёт файл автозапуска; выключенный автозапуск его убирает.
        for operation in [ControlPanelServiceOperation.starting, .restarting, .applyingSettings] {
            try expect(DictorControlPanelApp.shouldRemoveAutostart(after: operation, agentEnabled: false),
                       equals: true, "\(operation.rawValue) must keep autostart off")
            try expect(DictorControlPanelApp.shouldRemoveAutostart(after: operation, agentEnabled: true),
                       equals: false, "\(operation.rawValue) must keep autostart on")
        }
    }
}
#endif
