import AppKit

#if DEBUG
extension DictorSelfTest {
    /// Панель меню-бара без мыши: Esc её закрывает, а действия строки
    /// «Недавнего» есть и тогда, когда её кнопки спрятаны.
    static func testQuickPanelWithoutMouse() throws {
        try MainActor.assumeIsolated {
            final class Receiver: QuickPanelDelegate {
                var copied: [String] = []
                var pasted: [String] = []
                func quickPanelDidToggleEnabled(_ enabled: Bool) {}
                func quickPanelDidSelectInputDevice(uid: String) {}
                func quickPanelDidCopyRecent(text: String) { copied.append(text) }
                func quickPanelDidPasteRecent(text: String) { pasted.append(text) }
                func quickPanelOpenSettings() {}
                func quickPanelOpenLanguages() {}
                func quickPanelOpenHistory() {}
                func quickPanelQuit() {}
                func quickPanelInstallUpdate() {}
                func quickPanelStatusPrimaryAction() {}
                func quickPanelStatusSecondaryAction() {}
            }
            _ = NSApplication.shared
            let receiver = Receiver()
            let panel = DictorQuickPanel(state: QuickPanelState(
                enabled: true, language: .russian, selectedMicrophoneUID: "", microphoneFailure: nil, devices: [],
                recent: [TranscriptHistoryEntry(text: "первая диктовка", createdAt: Date())],
                historyKeepingEnabled: true, interfaceLanguage: .russian,
                availableUpdateVersion: nil, installedVersion: "0",
                serviceStatus: .ready(latencyMilliseconds: nil)))
            panel.quickDelegate = receiver
            panel.isReleasedWhenClosed = false
            panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
            defer { panel.orderOut(nil) }

            panel.orderFrontRegardless()
            try expect(panel.canBecomeKey, equals: false,
                       "the panel must not take the keyboard from the field text goes to")
            for other: UInt16 in [0, 36, 48, 49] {
                panel.outsideKeyPressed(other)
                try expect(panel.isVisible, equals: true, "key \(other) must not close the panel")
            }
            panel.outsideKeyPressed(UInt16(ESCAPE_KEYCODE))
            try expect(panel.isVisible, equals: false, "Esc must close the panel")

            @MainActor func rows(in view: NSView) -> [QuickPanelHoverRow] {
                ((view as? QuickPanelHoverRow).map { [$0] } ?? []) + view.subviews.flatMap { rows(in: $0) }
            }
            guard let row = panel.contentView.flatMap({ rows(in: $0).first }) else {
                throw SelfTestFailure.failed("the recent row is missing")
            }
            try expect(row.hoverViews.allSatisfy(\.isHidden), equals: true,
                       "without a pointer the buttons must stay hidden: a stray click would paste")
            try expect(row.isAccessibilityElement(), equals: true, "VoiceOver does not see the recent row")
            try expect(row.accessibilityLabel()?.contains("первая диктовка") ?? false, equals: true,
                       "the recent row must read its text")
            let actions = row.accessibilityCustomActions() ?? []
            try expect(actions.map(\.name), equals: ["Скопировать", "Вставить снова"],
                       "the hidden buttons must be offered as actions")
            panel.orderFrontRegardless()
            _ = actions[0].handler?()
            try expect(receiver.copied, equals: ["первая диктовка"], "the copy action does nothing")
            try expect(panel.isVisible, equals: true, "copying must leave the panel open")
            _ = actions[1].handler?()
            try expect(receiver.pasted, equals: ["первая диктовка"], "the paste action does nothing")
            try expect(panel.isVisible, equals: false, "pasting must close the panel first")
        }
    }
}
#endif
