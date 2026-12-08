import AppKit
import CoreGraphics

#if DEBUG
// `Dictor --hotkey-stall-test [--main-runloop]`: воспроизводит потерю
// нажатий при занятом главном потоке. Перехват слушает F19, главный поток
// замирает на 3 с, а в это время с другого потока приходят два нажатия F19
// (в режиме toggle — старт и стоп). Оба должны дойти до приложения, пусть и
// после того, как главный освободится. `--main-runloop` ставит перехват на
// главный цикл, как было до переноса: там нажатия теряются.
// Нужны права «Универсальный доступ» у того, из чего запущен бинарник.
@MainActor
func runHotkeyStallTool(arguments: [String]) -> Int32 {
    hotkeyTapOnMainRunLoopForDebug = arguments.contains("--main-runloop")
    let f19: CGKeyCode = 80
    let listener = HotkeyListener()
    listener.setHotkey(hotkeyChoice(forKeycode: f19))
    listener.setTriggerMode(.toggle)
    var recording = false
    var presses = 0
    var releases = 0
    listener.isRecordingActive = { recording }
    listener.onPress = { presses += 1; recording = true; listener.refreshAppGate() }
    listener.onRelease = { _ in releases += 1; recording = false; listener.refreshAppGate() }
    guard listener.start() else {
        print("FAIL hotkey-stall: event tap unavailable (no Accessibility / Input Monitoring for this process)")
        return 2
    }

    DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) {
        for _ in 0..<2 {
            CGEvent(keyboardEventSource: nil, virtualKey: f19, keyDown: true)?.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.05)
            CGEvent(keyboardEventSource: nil, virtualKey: f19, keyDown: false)?.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.6)
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        // Главный поток занят, как при долгом запуске микрофона.
        Thread.sleep(forTimeInterval: 3.0)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(6.0))
    listener.stop()

    let mode = hotkeyTapOnMainRunLoopForDebug ? "main run loop" : "tap thread"
    print("hotkey-stall (\(mode)): presses=\(presses) releases=\(releases)")
    if presses == 1 && releases == 1 {
        print("PASS hotkey-stall")
        return 0
    }
    print("FAIL hotkey-stall: expected one press and one release to survive a 3 s main-thread stall")
    return 1
}
#endif
