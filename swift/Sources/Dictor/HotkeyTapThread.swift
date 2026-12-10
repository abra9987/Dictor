import Foundation
import CoreGraphics

// Перехват клавиши живёт на своём потоке, а не на главном.
//
// Раньше источник перехвата висел на главном цикле. Стоило главному потоку
// задуматься на секунду — macOS отключала перехват по тайм-ауту
// (`tapDisabledByTimeout`), и нажатия в это время пропадали. В режиме
// «нажал — говоришь — нажал» потерянное второе нажатие выглядит ровно как
// зависание. В отчёте с проводными наушниками так было 15 раз из 735 записей.
//
// Теперь колбэк отвечает системе сразу, на этом потоке, а действия уходят
// на главный по очереди и выполняются, как только он освободится. Решение
// «нажатие это или отпускание» принимает `HotkeyTapCore` под замком: всё,
// что ему нужно знать о приложении, главный поток кладёт туда сам.

/// Всё, что колбэк перехвата читает и меняет. Колбэк идёт на потоке
/// перехвата, настройки и состояние приложения — с главного, поэтому
/// каждое обращение под замком.
final class HotkeyTapCore: @unchecked Sendable {
    struct Config {
        var hotkey: HotkeyChoice
        var enterHotkey: HotkeyChoice
        var alternateCompletionEnabled: Bool
        var triggerMode: TriggerMode
    }

    private let lock = NSLock()
    private var transitionState = HotkeyTransitionState()
    private var config: Config
    private var isRecording = false
    private var canStartRecording = true
    private var tap: CFMachPort?
    /// Доставка действий на главный поток; задаёт владелец.
    private var deliver: (@Sendable ([HotkeyTransitionAction], TimeInterval) -> Void)?

    init(config: Config) {
        self.config = config
    }

    func setConfig(_ config: Config, resetState: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.config = config
        if resetState { transitionState.resetAll() }
    }

    func setAppGate(isRecording: Bool, canStartRecording: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.isRecording = isRecording
        self.canStartRecording = canStartRecording
    }

    func setTap(_ tap: CFMachPort?) {
        lock.lock(); defer { lock.unlock() }
        self.tap = tap
    }

    func setDeliver(_ deliver: (@Sendable ([HotkeyTransitionAction], TimeInterval) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        self.deliver = deliver
    }

    func resetAll() {
        lock.lock(); defer { lock.unlock() }
        transitionState.resetAll()
    }

    func resetToggleState() {
        lock.lock(); defer { lock.unlock() }
        transitionState.resetToggleState()
    }

    /// Колбэк перехвата. Возвращает, съесть ли событие.
    func handle(_ event: HotkeyEventSnapshot) -> Bool {
        if event.typeRawValue == CGEventType.tapDisabledByTimeout.rawValue
            || event.typeRawValue == CGEventType.tapDisabledByUserInput.rawValue {
            lock.lock()
            let tap = self.tap
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                log("HotkeyListener: event tap re-enabled after \(event.typeRawValue)")
            }
            let released = reconcileAfterTapGap(
                isPhysicallyDown: { CGEventSource.keyState(.hidSystemState, key: $0) },
                flags: CGEventSource.flagsState(.hidSystemState))
            if released > 0 {
                log("HotkeyListener: \(released) key release(s) lost while the tap was off, replayed")
            }
            return false
        }
        return process(event)
    }

    /// Пока перехват был выключен системой, события до нас не доходили и
    /// задним числом не приходят. Если за это время человек отпустил хоткей,
    /// машина состояний так и считала его зажатым: в режиме удержания запись
    /// шла до следующего нажатия или до двадцатиминутного предела. Здесь
    /// сверяемся с клавиатурой и досылаем машине отпускание, которого она не
    /// видела. Сочетание, которое машина зажатым не считает, не трогается:
    /// придуманное событие могло бы сойти за нажатие.
    ///
    /// Возвращает число досланных отпусканий.
    @discardableResult
    func reconcileAfterTapGap(isPhysicallyDown: (CGKeyCode) -> Bool,
                              flags: CGEventFlags) -> Int {
        lock.lock()
        var stale: [HotkeyChoice] = []
        if transitionState.standardShortcutEngaged { stale.append(config.hotkey) }
        if transitionState.enterShortcutEngaged { stale.append(config.enterHotkey) }
        lock.unlock()

        var replayed = 0
        for shortcut in stale where !isPhysicallyDown(shortcut.keycode) {
            let type: CGEventType = shortcut.isModifier ? .flagsChanged : .keyUp
            // У отпущенного модификатора свой флаг снят, если не зажат близнец
            // с другой стороны клавиатуры; машине важен только код клавиши.
            let result = transitionAndDeliver(
                HotkeyEventSnapshot(typeRawValue: type.rawValue,
                                    keycode: shortcut.keycode,
                                    flagsRawValue: flags.rawValue,
                                    isAutoRepeat: false))
            if !result.actions.isEmpty { replayed += 1 }
        }
        return replayed
    }

    private func process(_ event: HotkeyEventSnapshot) -> Bool {
        transitionAndDeliver(event).suppress
    }

    private func transitionAndDeliver(_ event: HotkeyEventSnapshot) -> HotkeyTransitionResult {
        let detectedAt = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let result = transitionState.transition(for: event,
                                                hotkey: config.hotkey,
                                                enterHotkey: config.enterHotkey,
                                                alternateCompletionEnabled: config.alternateCompletionEnabled,
                                                triggerMode: config.triggerMode,
                                                isRecording: isRecording,
                                                canStartRecording: canStartRecording)
        let deliver = self.deliver
        lock.unlock()
        if !result.actions.isEmpty {
            deliver?(result.actions, detectedAt)
        }
        return result
    }
}

/// Колбэк перехвата. Свободная функция, а не замыкание внутри слушателя:
/// слушатель изолирован на главном потоке, а этот код идёт на потоке
/// перехвата и не должен иметь к главному никакого отношения.
func hotkeyTapCallback(proxy: CGEventTapProxy,
                       type: CGEventType,
                       event: CGEvent,
                       userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let core = Unmanaged<HotkeyTapCore>.fromOpaque(userInfo).takeUnretainedValue()
    let snapshot = HotkeyEventSnapshot(
        typeRawValue: type.rawValue,
        keycode: CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)),
        flagsRawValue: event.flags.rawValue,
        isAutoRepeat: type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    )
    return core.handle(snapshot) ? nil : Unmanaged.passUnretained(event)
}

/// Поток с собственным циклом событий, на котором крутится перехват.
/// Один на процесс и живёт до его конца: остановка перехвата снимает с
/// цикла только источник.
final class HotkeyTapThread: Thread, @unchecked Sendable {
    static let shared: HotkeyTapThread = {
        let thread = HotkeyTapThread()
        thread.name = "DictorHotkeyTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        thread.ready.wait()
        return thread
    }()

    private let ready = DispatchSemaphore(value: 0)
    private(set) var runLoop: CFRunLoop?

    override func main() {
        runLoop = CFRunLoopGetCurrent()
        // Без хотя бы одного источника цикл сразу выходит; порт держит его
        // живым, пока источника перехвата ещё нет.
        RunLoop.current.add(NSMachPort(), forMode: .default)
        ready.signal()
        while true {
            CFRunLoopRun()
        }
    }
}

#if DEBUG
/// Только для `--hotkey-stall-test`: вернуть перехват на главный цикл, как
/// было до переноса, чтобы проверка показала разницу.
nonisolated(unsafe) var hotkeyTapOnMainRunLoopForDebug = false
#endif

func hotkeyTapRunLoop() -> CFRunLoop? {
    #if DEBUG
    if hotkeyTapOnMainRunLoopForDebug { return CFRunLoopGetMain() }
    #endif
    return HotkeyTapThread.shared.runLoop
}

/// Нужно ли сторожу включать перехват: он создан (служба его не
/// останавливала — `stop()` перехват уничтожает), но система его выключила.
func hotkeyTapNeedsRevival(hasTap: Bool, isEnabled: Bool) -> Bool {
    hasTap && !isEnabled
}

/// Где главный поток был в последний раз — подпись к строке лога о
/// запоздавшем нажатии. Пишут и читают только на главном потоке: если он
/// завис, последняя метка и называет то, на чём.
@MainActor
enum MainThreadCheckpoint {
    private(set) static var label = "idle"
    private(set) static var markedAt: TimeInterval = 0

    /// Метки, в которых главный поток просто ждёт; время в них не работа.
    static let restingLabels: Set<String> = ["idle", "recording"]
    /// Участок, который шёл дольше этого, попадает в лог.
    static let slowSectionSeconds: TimeInterval = 0.3

    static func mark(_ label: String) {
        // Время участка пишется, когда из него выходят: пока главный поток
        // висит, писать некому, а после — метка уже другая.
        let now = ProcessInfo.processInfo.systemUptime
        let spent = now - markedAt
        if markedAt > 0, spent >= slowSectionSeconds, !restingLabels.contains(self.label) {
            log("main thread spent \(Int(spent * 1000)) ms in \"\(self.label)\"")
        }
        self.label = label
        markedAt = now
        StallWatchdog.noteCheckpoint(label)
    }

    /// Участок с меткой: после него возвращается прежняя метка покоя, а
    /// если прежняя была рабочей — «after …», чтобы её время не слилось с
    /// временем участка.
    @MainActor
    static func section<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let previous = self.label
        mark(label)
        defer { mark(restingLabels.contains(previous) ? previous : "after \(label)") }
        return try body()
    }

    /// Нажатие обработано позже этого — главный поток был занят.
    static let lateActionSeconds: TimeInterval = 0.3

    static func logIfLate(_ action: HotkeyTransitionAction, detectedAt: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        let delay = now - detectedAt
        guard delay >= lateActionSeconds else { return }
        let sinceMark = max(0, now - markedAt)
        log("hotkey: \(action) handled \(Int(delay * 1000)) ms late; main thread was last at \"\(label)\" \(Int(sinceMark * 1000)) ms ago")
    }
}

#if DEBUG
extension DictorSelfTest {
    /// Колбэк перехвата должен решать и отдавать нажатия, не дожидаясь
    /// главного потока: здесь главный поток заблокирован семафором на всё
    /// время, пока «поток перехвата» подаёт события. Зависни решение на
    /// главном — тест не дождётся и упадёт по тайм-ауту.
    static func testHotkeyTapThread() throws {
        let f19: CGKeyCode = 80
        let core = HotkeyTapCore(config: HotkeyTapCore.Config(
            hotkey: hotkeyChoice(forKeycode: f19),
            enterHotkey: hotkeyChoice(forKeycode: RIGHT_COMMAND_KEYCODE, modifiers: .maskAlternate),
            alternateCompletionEnabled: false,
            triggerMode: .toggle))
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var actions: [HotkeyTransitionAction] = []
            var suppressed: [Bool] = []
        }
        let box = Box()
        core.setDeliver { actions, _ in
            box.lock.lock(); box.actions += actions; box.lock.unlock()
        }
        func key(_ down: Bool) -> HotkeyEventSnapshot {
            HotkeyEventSnapshot(typeRawValue: (down ? CGEventType.keyDown : CGEventType.keyUp).rawValue,
                                keycode: f19, flagsRawValue: 0, isAutoRepeat: false)
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            for down in [true, false, true, false] {
                let suppress = core.handle(key(down))
                box.lock.lock(); box.suppressed.append(suppress); box.lock.unlock()
            }
            done.signal()
        }
        let finished = done.wait(timeout: .now() + 2) == .success
        try expect(finished, equals: true, "tap decisions must not wait for the main thread")
        box.lock.lock()
        let actions = box.actions
        let suppressed = box.suppressed
        box.lock.unlock()
        try expect(actions, equals: [.press, .release],
                   "toggle: first press starts, second press stops, with main blocked")
        try expect(suppressed, equals: [true, true, true, true],
                   "the hotkey's own events are swallowed")

        // Нажатие, которое приложение отклонило, не должно оставить
        // переключатель включённым: слушатель сбрасывает его после .press.
        box.lock.lock(); box.actions.removeAll(); box.lock.unlock()
        _ = core.handle(key(true)); _ = core.handle(key(false))
        core.resetToggleState()
        _ = core.handle(key(true)); _ = core.handle(key(false))
        box.lock.lock(); let afterReset = box.actions; box.lock.unlock()
        try expect(afterReset, equals: [.press, .press],
                   "after a rejected press the next press starts again instead of stopping")

        core.setAppGate(isRecording: false, canStartRecording: false)
        box.lock.lock(); box.actions.removeAll(); box.lock.unlock()
        core.resetToggleState()
        _ = core.handle(key(true)); _ = core.handle(key(false))
        box.lock.lock(); let busy = box.actions; box.lock.unlock()
        try expect(busy, equals: [.rejectedBusyPress],
                   "a busy app (published gate) rejects the press without flipping the toggle")

        // Перехват был выключен системой, и отпускание до нас не дошло. После
        // включения ядро сверяется с клавиатурой и досылает его само — иначе
        // запись в режиме удержания шла бы до следующего нажатия.
        let holdCore = HotkeyTapCore(config: HotkeyTapCore.Config(
            hotkey: hotkeyChoice(forKeycode: RIGHT_COMMAND_KEYCODE),
            enterHotkey: hotkeyChoice(forKeycode: RIGHT_COMMAND_KEYCODE, modifiers: .maskAlternate),
            alternateCompletionEnabled: false,
            triggerMode: .hold))
        final class HoldBox: @unchecked Sendable { var actions: [HotkeyTransitionAction] = [] }
        let holdBox = HoldBox()
        holdCore.setDeliver { actions, _ in holdBox.actions += actions }
        try expect(hotkeyTapNeedsRevival(hasTap: true, isEnabled: false), equals: true,
                   "a tap the system switched off must be revived")
        try expect(hotkeyTapNeedsRevival(hasTap: true, isEnabled: true), equals: false,
                   "a working tap is left alone")
        try expect(hotkeyTapNeedsRevival(hasTap: false, isEnabled: false), equals: false,
                   "a tap the service stopped on purpose must stay off")
        try expect(holdCore.reconcileAfterTapGap(isPhysicallyDown: { _ in false }, flags: .maskCommand),
                   equals: 0,
                   "an idle hotkey must not be touched after a tap gap, whatever the other keys do")
        try expect(holdBox.actions, equals: [],
                   "a tap gap with the left twin held must not look like a press")
        _ = holdCore.handle(HotkeyEventSnapshot(typeRawValue: CGEventType.flagsChanged.rawValue,
                                                keycode: RIGHT_COMMAND_KEYCODE,
                                                flagsRawValue: CGEventFlags.maskCommand.rawValue,
                                                isAutoRepeat: false))
        holdCore.setAppGate(isRecording: true, canStartRecording: false)
        try expect(holdBox.actions, equals: [.press], "holding the modifier hotkey starts recording")
        try expect(holdCore.reconcileAfterTapGap(isPhysicallyDown: { _ in true }, flags: .maskCommand),
                   equals: 0,
                   "a key that is still held must keep recording after a tap gap")
        try expect(holdCore.reconcileAfterTapGap(isPhysicallyDown: { _ in false }, flags: []),
                   equals: 1,
                   "a release lost during a tap gap must be replayed")
        try expect(holdBox.actions, equals: [.press, .release],
                   "the replayed release must stop the recording")
        try expect(holdCore.reconcileAfterTapGap(isPhysicallyDown: { _ in false }, flags: []),
                   equals: 0,
                   "a release is replayed once")

        // Сочетание из двух модификаторов (Command + правый Option). Обе
        // клавиши отпущены, пока перехват был выключен: после досланного
        // отпускания ждать настоящих событий «отпущено» не от кого, и
        // следующее нажатие обязано начать запись, а не быть проглоченным.
        let chordCore = HotkeyTapCore(config: HotkeyTapCore.Config(
            hotkey: hotkeyChoice(forKeycode: RIGHT_OPTION_KEYCODE, modifiers: .maskCommand),
            enterHotkey: hotkeyChoice(forKeycode: RIGHT_COMMAND_KEYCODE),
            alternateCompletionEnabled: false,
            triggerMode: .hold))
        let chordBox = HoldBox()
        chordCore.setDeliver { actions, _ in chordBox.actions += actions }
        func chordEvent(_ keycode: CGKeyCode, _ flags: CGEventFlags) -> HotkeyEventSnapshot {
            HotkeyEventSnapshot(typeRawValue: CGEventType.flagsChanged.rawValue,
                                keycode: keycode,
                                flagsRawValue: flags.rawValue,
                                isAutoRepeat: false)
        }
        let bothDown: CGEventFlags = [.maskCommand, .maskAlternate]
        _ = chordCore.handle(chordEvent(LEFT_COMMAND_KEYCODE, .maskCommand))
        _ = chordCore.handle(chordEvent(RIGHT_OPTION_KEYCODE, bothDown))
        try expect(chordBox.actions, equals: [.press], "the chord starts recording")
        chordCore.setAppGate(isRecording: true, canStartRecording: false)
        try expect(chordCore.reconcileAfterTapGap(isPhysicallyDown: { _ in false }, flags: []),
                   equals: 1,
                   "a chord released during a tap gap must be replayed")
        chordCore.setAppGate(isRecording: false, canStartRecording: true)
        _ = chordCore.handle(chordEvent(LEFT_COMMAND_KEYCODE, .maskCommand))
        _ = chordCore.handle(chordEvent(RIGHT_OPTION_KEYCODE, bothDown))
        try expect(chordBox.actions, equals: [.press, .release, .press],
                   "the next press of the chord after a replayed release must start recording")
        // Обычный порядок не меняется: Option отпущен, Command ещё зажат —
        // его отпускание нажатием не считается.
        chordCore.setAppGate(isRecording: true, canStartRecording: false)
        _ = chordCore.handle(chordEvent(RIGHT_OPTION_KEYCODE, .maskCommand))
        chordCore.setAppGate(isRecording: false, canStartRecording: true)
        _ = chordCore.handle(chordEvent(LEFT_COMMAND_KEYCODE, []))
        try expect(chordBox.actions, equals: [.press, .release, .press, .release],
                   "the trailing modifier release of a chord is not a press")
        _ = chordCore.handle(chordEvent(LEFT_COMMAND_KEYCODE, .maskCommand))
        _ = chordCore.handle(chordEvent(RIGHT_OPTION_KEYCODE, bothDown))
        try expect(chordBox.actions, equals: [.press, .release, .press, .release, .press],
                   "after an ordinary release the chord works again")

        // Настоящий C-колбэк на настоящих CGEvent, с фонового потока: если
        // компилятор привязал бы его к главному актору, здесь был бы крах.
        core.setAppGate(isRecording: false, canStartRecording: true)
        core.resetAll()
        box.lock.lock(); box.actions.removeAll(); box.lock.unlock()
        let opaqueCore = Unmanaged.passUnretained(core).toOpaque()
        let callbackDone = DispatchSemaphore(value: 0)
        final class Results: @unchecked Sendable { var swallowed: [Bool] = []; var otherKeyPassed = false }
        let results = Results()
        Thread.detachNewThread {
            for down in [true, false] {
                if let event = CGEvent(keyboardEventSource: nil, virtualKey: f19, keyDown: down) {
                    // Синтетическая F19 несёт флаг Fn; горячая клавиша
                    // в тесте назначена без модификаторов.
                    event.flags = []
                    let out = hotkeyTapCallback(proxy: OpaquePointer(bitPattern: 1)!,
                                                type: down ? .keyDown : .keyUp,
                                                event: event, userInfo: opaqueCore)
                    results.swallowed.append(out == nil)
                }
            }
            if let other = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) {
                results.otherKeyPassed = hotkeyTapCallback(proxy: OpaquePointer(bitPattern: 1)!,
                                                           type: .keyDown, event: other,
                                                           userInfo: opaqueCore) != nil
            }
            callbackDone.signal()
        }
        try expect(callbackDone.wait(timeout: .now() + 2) == .success, equals: true,
                   "the C tap callback runs off the main thread")
        try expect(results.swallowed, equals: [true, true], "the real callback swallows the hotkey")
        try expect(results.otherKeyPassed, equals: true, "other keys pass through untouched")
        box.lock.lock(); let viaCallback = box.actions; box.lock.unlock()
        try expect(viaCallback, equals: [.press], "the real callback delivers the press")

        // Цикл потока перехвата живой и обслуживает источники, пока главный
        // ждёт: иначе горячая клавиша молча умерла бы целиком.
        let serviced = DispatchSemaphore(value: 0)
        if let tapRunLoop = HotkeyTapThread.shared.runLoop {
            CFRunLoopPerformBlock(tapRunLoop, CFRunLoopMode.commonModes.rawValue) { serviced.signal() }
            CFRunLoopWakeUp(tapRunLoop)
        }
        try expect(serviced.wait(timeout: .now() + 2) == .success, equals: true,
                   "the tap thread's run loop services work while main waits")

        try expect(HotkeyTapThread.shared.runLoop != nil, equals: true,
                   "the tap thread runs its own run loop")
        try expect(HotkeyTapThread.shared.runLoop.map { $0 !== CFRunLoopGetMain() }, equals: true,
                   "the tap does not live on the main run loop")
    }
}
#endif
