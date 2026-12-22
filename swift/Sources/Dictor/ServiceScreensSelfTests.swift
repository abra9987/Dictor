import AppKit

#if DEBUG
/// Запоминает, какой микрофон выбрали в списке.
@MainActor
private final class MicrophonePickProbe: NSObject {
    var uids: [String?] = []
    @objc func picked(_ sender: NSPopUpButton) {
        uids.append(sender.selectedItem?.representedObject as? String)
    }
}

/// Что и в каком порядке операция сделала со службой.
private final class ServiceCallsProbe: @unchecked Sendable {
    private(set) var names: [String] = []
    func note(_ name: String) { names.append(name) }
}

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
                try expect(notice.detail.first?.isUppercase, equals: true,
                           "\(kind.identity), \(language): the alert text is a sentence")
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
        // Отметка об обновлении остаётся в файле состояния и после него.
        let ending = AgentRuntimeState(status: "stopped", detail: "", updatedAt: 1000, pid: 0, isReady: false,
                                       isRecording: false, isTranscribing: false, speechModelReady: false,
                                       missingPermissions: [], hotkeyName: "", triggerMode: "", isUpdating: true)
        try expect(updateIsUnderWay(ending, serviceRunning: false, now: 1030), equals: true,
                   "the service is away while the app is being replaced")
        try expect(updateIsUnderWay(ending, serviceRunning: false, now: 1090), equals: false,
                   "a service that never came back must get its Start button")
        try expect(updateIsUnderWay(ending, serviceRunning: true, now: 9000), equals: true,
                   "a running service speaks for itself")

        // «Выйти» при выключенном автозапуске: файла нет, выгружать по нему нечего.
        try expect(DictorAgentService.bootoutArguments,
                   equals: ["bootout", "gui/\(getuid())/com.raul.dictor.agent"],
                   "the service must be unloaded by name, its file may be gone")

        // Запуск кладёт файл автозапуска; выключенный автозапуск его убирает.
        func trace(_ operation: ControlPanelServiceOperation, enabled: Bool, fails: Bool = false) -> [String] {
            let calls = ServiceCallsProbe()
            @Sendable func attempt(_ name: String) throws {
                calls.note(name)
                if fails { throw SelfTestFailure.failed("launchd said no") }
            }
            let failure = DictorControlPanelApp.runServiceOperation(operation, steps: ServiceOperationSteps(
                start: { try attempt("start") }, restart: { try attempt("restart") },
                stop: { calls.note("stop") }, agentEnabled: { enabled },
                disableAutostart: { calls.note("no autostart") }))
            return calls.names + (failure == nil ? [] : ["failed"])
        }
        for (operation, call) in [(ControlPanelServiceOperation.starting, "start"),
                                  (.restarting, "restart"), (.applyingSettings, "restart")] {
            try expect(trace(operation, enabled: false), equals: [call, "no autostart"],
                       "\(operation.rawValue) must not switch autostart back on")
            try expect(trace(operation, enabled: true), equals: [call],
                       "\(operation.rawValue) must keep autostart on")
            try expect(trace(operation, enabled: false, fails: true), equals: [call, "no autostart", "failed"],
                       "a failed \(operation.rawValue) must not switch autostart back on either")
        }
        try expect(trace(.stopping, enabled: false), equals: ["stop"], "stopping leaves nothing to remove")
    }

    /// Отказ выбранного микрофона виден в панели меню-бара, а из двух
    /// одинаковых по имени галочка стоит у выбранного.
    static func testQuickPanelShowsMicrophoneFailure() throws {
        try MainActor.assumeIsolated {
            let twins = [AudioInputDevice(id: 1, uid: "usb-1", name: "USB Mic"),
                         AudioInputDevice(id: 2, uid: "usb-2", name: "USB Mic")]
            @MainActor func popup(uid: String, failure: String?) throws -> NSPopUpButton {
                let panel = DictorQuickPanel(state: QuickPanelState(
                    enabled: true, language: .russian, selectedMicrophoneUID: uid,
                    microphoneFailure: failure, devices: twins, recent: [],
                    historyKeepingEnabled: true, interfaceLanguage: .english,
                    installedVersion: "1.0.0",
                    serviceStatus: .ready(latencyMilliseconds: nil, modelUpdate: nil)))
                let row = panel.microphoneRow()
                row.widthAnchor.constraint(equalToConstant: 360).isActive = true
                row.layoutSubtreeIfNeeded()
                guard let popup = row.subviews.compactMap({ $0 as? NSPopUpButton }).first else {
                    throw SelfTestFailure.failed("the microphone row has no list")
                }
                try expect(popup.frame.maxX <= 360, equals: true, "the microphone name leaves the panel")
                return popup
            }

            let failure = quickPanelMicrophoneFailure(
                deviceName: String(repeating: "USB Mic ", count: 20), language: .english)
            let failed = try popup(uid: "usb-1", failure: failure)
            try expect(failed.titleOfSelectedItem, equals: failure, "the panel must show that the microphone failed")
            try expect(failed.toolTip, equals: failure, "the cut text must be readable in full")
            try expect(failure.hasPrefix("System default: can’t use USB Mic"), equals: true,
                       "a narrow row must cut the name, not the message")
            try expect(failed.selectedItem?.isEnabled, equals: true, "a disabled line is too pale to read")
            // Отказ не подменяет выбор: системный и сам микрофон доступны.
            try expect(failed.itemArray.filter { !$0.isHidden }.map { $0.representedObject as? String },
                       equals: ["", "usb-1", "usb-2"], "every microphone must stay available")
            try expect(failed.item(withTitle: "System default")?.isHidden, equals: false,
                       "System default must keep its own name")

            // Выбор строки доходит до панели: повторить отказавший — это он.
            let picker = MicrophonePickProbe()
            failed.target = picker
            failed.action = #selector(MicrophonePickProbe.picked(_:))
            for index in 1..<failed.numberOfItems {
                failed.menu?.update()
                try expect(failed.item(at: index)?.isEnabled, equals: true, "line \(index) must be selectable")
                failed.menu?.performActionForItem(at: index)
            }
            try expect(picker.uids, equals: ["", "usb-1", "usb-2"], "a picked microphone must reach the panel")

            for uid in ["usb-1", "usb-2", ""] {
                let healthy = try popup(uid: uid, failure: nil)
                try expect(healthy.selectedItem?.representedObject as? String, equals: uid,
                           "the tick must stand at the chosen microphone")
                try expect(healthy.numberOfItems, equals: 3, "namesakes must both be listed")
            }
        }
    }
}
#endif
