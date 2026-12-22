#if DEBUG
import AVFoundation
import CoreAudio
import Foundation

/// Вход, который ведёт себя как велено: открывается, отказывает или висит,
/// пока не отпустят, — как `AVAudioEngine.inputNode` у Рустама.
private final class ProbeInput: AudioInputSession, @unchecked Sendable {
    enum Behaviour { case opens, fails, hangs }

    let route: AudioInputRoute
    private let behaviour: Behaviour
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var handlers: AudioInputHandlers?
    private var closes = 0

    init(route: AudioInputRoute, behaviour: Behaviour) {
        self.route = route
        self.behaviour = behaviour
    }

    var closeCount: Int { lock.lock(); defer { lock.unlock() }; return closes }

    func open(_ handlers: AudioInputHandlers) throws {
        lock.lock(); self.handlers = handlers; lock.unlock()
        switch behaviour {
        case .opens: break
        case .fails: throw NSError(domain: "probe", code: -10868)
        case .hangs: gate.wait()
        }
    }

    func close() { lock.lock(); closes += 1; lock.unlock() }
    func release() { gate.signal() }

    /// Отдаёт 0,1 с звука.
    func speak() {
        lock.lock(); let handlers = handlers; lock.unlock()
        guard let format = directInputBufferFormat(sampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800) else { return }
        buffer.frameLength = 4_800
        for frame in 0..<4_800 { buffer.floatChannelData![0][frame] = 0.25 }
        handlers?.buffer(buffer)
    }
}

private final class ProbeRig: @unchecked Sendable {
    static let builtIn = AudioInputDevice(id: 1, uid: "built-in", name: "MacBook Pro Microphone")
    static let headset = AudioInputDevice(id: 2, uid: "headset", name: "AirPods")

    private let lock = NSLock()
    private var created: [ProbeInput] = []
    private var behaviours: [String: ProbeInput.Behaviour]
    var inputs: [ProbeInput] { lock.lock(); defer { lock.unlock() }; return created }
    var routes: [String] { inputs.map(\.route.label) }
    private(set) var capture: AudioCapture!
    private var currentDefault: AudioInputDevice?
    var systemDefault: AudioInputDevice? {
        get { lock.lock(); defer { lock.unlock() }; return currentDefault }
        set { lock.lock(); currentDefault = newValue; lock.unlock() }
    }

    /// `behaviours` — по `route.label`; не названный путь открывается.
    /// `directIsPatient` — прямой захват не укладывается в общий предел, и
    /// опоздавший вход сам за время проверки не закроется.
    init(preferred: AudioInputDevice?, systemDefault: AudioInputDevice?,
         behaviours: [String: ProbeInput.Behaviour], directIsPatient: Bool = false) {
        self.behaviours = behaviours
        currentDefault = systemDefault
        var environment = AudioInputOpener.Environment()
        environment.situation = { [unowned self] _ in
            AudioInputSituation(preferred: preferred, systemDefault: self.systemDefault,
                                connected: [Self.builtIn, Self.headset])
        }
        environment.makeSession = { [unowned self] route in
            lock.lock(); defer { lock.unlock() }
            let input = ProbeInput(route: route, behaviour: self.behaviours[route.label] ?? .opens)
            created.append(input)
            return input
        }
        environment.engineDeadline = 0.2
        environment.engineForgivenWithin = 1.5
        environment.directDeadline = directIsPatient ? 5 : 0.2
        environment.continuityDeadline = 5
        environment.totalDeadline = 0.5
        environment.closeDeadline = 0.2
        environment.lateInputLifetime = directIsPatient ? 5 : 0.6
        capture = AudioCapture(opener: AudioInputOpener(environment: environment))
    }
}

private func secondsTaken(_ body: () throws -> Void) rethrows -> Double {
    let startedAt = ProcessInfo.processInfo.systemUptime
    try body()
    return ProcessInfo.processInfo.systemUptime - startedAt
}

private func waitUntil(_ seconds: Double = 2, _ condition: () -> Bool) -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return condition()
}

extension DictorSelfTest {
    static func testAudioInputOpening() throws {
        try testAudioInputRoutes()
        try testPhoneIsNeverTakenUnasked()
        try testStuckEngineFallsBack()
        try testPinnedMicrophoneNeverUsesEngine()
        try testStuckDirectInputFallsBack()
        try testEverythingStuck()
        try testSlowPhoneIsPickedUpLate()
        try testLateInputIsKeptMidRecording()
        try testSilentEngineIsReplacedMidRecording()
        try testHeadphonesArriveMidRecording()
        try testHeadphonesArriveAfterRecording()
        try testLateInputOfPreviousRouteIsDropped()
        try testIdleRouteChangeKeepsHotkey()
        try testSlowEngineIsForgiven()
        try testDirectInputBuffers()
    }

    private static func testAudioInputRoutes() throws {
        let mic = ProbeRig.builtIn, headset = ProbeRig.headset
        func routes(_ preferred: AudioInputDevice?, _ systemDefault: AudioInputDevice?,
                    _ engine: Bool = true) -> [AudioInputRoute] {
            audioInputRoutes(AudioInputSituation(preferred: preferred, systemDefault: systemDefault),
                             engineAllowed: engine)
        }
        try expect(routes(nil, mic), equals: [.engine, .direct(mic)], "system default goes through the engine")
        try expect(routes(mic, mic), equals: [.direct(mic), .engine],
                   "a chosen mic is opened directly even when it is the default: the engine dies with any headphone change")
        try expect(routes(mic, headset), equals: [.direct(mic), .direct(headset), .engine],
                   "a chosen mic that is not the default is opened directly, never by switching the engine")
        try expect(routes(mic, mic, false), equals: [.direct(mic)], "an engine that got stuck is not called again")
        try expect(routes(nil, nil), equals: [.engine], "unknown default still leaves the engine")

        func afterChange(_ preferred: AudioInputDevice?, staying: AudioInputDevice,
                         connected: [AudioInputDevice], now: AudioInputDevice) -> [AudioInputRoute] {
            audioInputRoutes(AudioInputSituation(preferred: preferred, systemDefault: now, connected: connected),
                             engineAllowed: false, staying: staying)
        }
        try expect(afterChange(nil, staying: mic, connected: [mic, headset], now: headset),
                   equals: [.direct(mic), .direct(headset)], "headphones arrived: the recording stays on its mic")
        try expect(afterChange(nil, staying: headset, connected: [mic], now: mic),
                   equals: [.direct(mic)], "headphones left: the recording moves to the new default")
        try expect(afterChange(headset, staying: mic, connected: [mic, headset], now: mic),
                   equals: [.direct(headset), .direct(mic)], "a mic chosen by hand always comes first")
    }

    private static func testPhoneIsNeverTakenUnasked() throws {
        let mic = AudioInputDevice(id: 1, uid: "mic", name: "MacBook", transport: kAudioDeviceTransportTypeBuiltIn)
        let phone = AudioInputDevice(id: 3, uid: "phone", name: "iPhone",
                                     transport: kAudioDeviceTransportTypeContinuityCaptureWireless)
        let virtual = AudioInputDevice(id: 4, uid: "v", name: "Loopback", transport: kAudioDeviceTransportTypeVirtual)
        try expect(defaultRecordingInput(systemDefault: phone, devices: [phone, virtual, mic]), equals: mic,
                   "macOS made the iPhone the default input: record from the Mac instead")
        try expect(defaultRecordingInput(systemDefault: mic, devices: [phone, mic]), equals: mic,
                   "an ordinary default is left alone")
        try expect(defaultRecordingInput(systemDefault: phone, devices: [phone]), equals: phone,
                   "a Mac with no other microphone keeps the iPhone")
        func routes(_ preferred: AudioInputDevice?) -> [AudioInputRoute] {
            audioInputRoutes(AudioInputSituation(preferred: preferred, systemDefault: mic,
                                                 engineOpensDefault: false), engineAllowed: true)
        }
        try expect(routes(nil), equals: [.direct(mic)], "the engine would open the iPhone, so it is skipped")
        try expect(routes(mic), equals: [.direct(mic)], "the same when the Mac microphone is chosen")
        try expect(routes(phone), equals: [.direct(phone), .direct(mic)], "an iPhone chosen by hand is used")
    }

    private static func testStuckEngineFallsBack() throws {
        let rig = ProbeRig(preferred: nil, systemDefault: ProbeRig.headset, behaviours: ["engine": .hangs])
        let taken = try secondsTaken { try rig.capture.startRecording() }
        try expect(taken < 0.6, equals: true, "a stuck engine holds the press only for its deadline, took \(taken)")
        try expect(rig.routes, equals: ["engine", "direct: AirPods"], "the direct input takes over")
        rig.inputs[1].speak()
        rig.inputs[0].speak()
        // 0,1 с — 1600 отсчётов минус разгон преобразователя; от двух входов
        // было бы вдвое больше.
        try expect((1_200...1_700).contains(rig.capture.capturedSampleCount), equals: true,
                   "only the live input is recorded, got \(rig.capture.capturedSampleCount)")
        _ = rig.capture.endRecording()
        rig.capture.stopEngine()
        try expect(rig.inputs[1].closeCount, equals: 1, "the direct input is closed")

        let second = try secondsTaken { try rig.capture.startRecording() }
        try expect(second < 0.19, equals: true, "the next press does not wait for the engine, took \(second)")
        try expect(rig.routes.filter { $0 == "engine" }.count, equals: 1, "no second stuck thread")

        rig.inputs[0].release()
        try expect(waitUntil { rig.inputs[0].closeCount == 1 }, equals: true,
                   "an engine that comes back late closes itself")
        rig.inputs[0].speak()
        try expect(rig.capture.capturedSampleCount, equals: 0, "its audio never enters the recording")
        try expect(rig.capture.isEngineStarted, equals: true, "the live input is untouched")
        rig.capture.stopEngine()
    }

    private static func testPinnedMicrophoneNeverUsesEngine() throws {
        let rig = ProbeRig(preferred: ProbeRig.builtIn, systemDefault: ProbeRig.headset, behaviours: [:])
        try rig.capture.startRecording(inputDevicePreference: "built-in")
        try expect(rig.routes, equals: ["direct: MacBook Pro Microphone"], "headphones on, MacBook mic chosen")
        try expect(rig.capture.inputFallbackDeviceName, equals: String?.none, "the chosen mic is the one recording")
        rig.capture.stopEngine()

        let failing = ProbeRig(preferred: ProbeRig.builtIn, systemDefault: ProbeRig.headset,
                               behaviours: ["direct: MacBook Pro Microphone": .fails])
        try failing.capture.startRecording(inputDevicePreference: "built-in")
        try expect(failing.routes.last, equals: "direct: AirPods", "the default input replaces a failed mic")
        try expect(failing.capture.inputFallbackDeviceName, equals: "MacBook Pro Microphone",
                   "the interface is told which mic failed")
        failing.capture.stopEngine()
    }

    /// Выбранный микрофон завис на прямом захвате: запись идёт с системного.
    private static func testStuckDirectInputFallsBack() throws {
        let rig = ProbeRig(preferred: ProbeRig.builtIn, systemDefault: ProbeRig.headset,
                           behaviours: ["direct: MacBook Pro Microphone": .hangs])
        try rig.capture.startRecording(inputDevicePreference: "built-in")
        try expect(rig.routes.last, equals: "direct: AirPods", "a stuck chosen mic gives way to the default input")
        try expect(rig.capture.inputFallbackDeviceName, equals: "MacBook Pro Microphone", "and the interface knows")
        rig.capture.stopEngine()
        try rig.capture.startRecording(inputDevicePreference: "built-in")
        try expect(rig.routes.filter { $0 == "direct: MacBook Pro Microphone" }.count, equals: 1,
                   "while its call is out, it is not called again")
        rig.capture.stopEngine()
        rig.inputs[0].release()
        try expect(waitUntil { rig.inputs[0].closeCount == 1 }, equals: true, "the late call closes itself")
        try rig.capture.startRecording(inputDevicePreference: "built-in")
        try expect(rig.routes.filter { $0 == "direct: MacBook Pro Microphone" }.count, equals: 2,
                   "once it has returned, the chosen mic is tried again")
        rig.inputs.last?.release()
        rig.capture.stopEngine()
    }

    private static func testEverythingStuck() throws {
        let rig = ProbeRig(preferred: ProbeRig.builtIn, systemDefault: ProbeRig.headset,
                           behaviours: ["direct: MacBook Pro Microphone": .hangs,
                                        "direct: AirPods": .hangs, "engine": .hangs])
        for _ in 1...4 {
            var failed = false
            let seconds = secondsTaken {
                do { try rig.capture.startRecording(inputDevicePreference: "built-in") } catch { failed = true }
            }
            try expect(failed && seconds < 0.9, equals: true, "the main thread stops waiting, took \(seconds)")
            try expect(rig.capture.isRunning, equals: false, "no recording is left open")
            Thread.sleep(forTimeInterval: 0.3)
        }
        try expect(rig.inputs.count, equals: 3, "one stuck call per way at most, however many presses")
        rig.inputs.forEach { $0.release() }
        try expect(waitUntil { rig.inputs.allSatisfy { $0.closeCount == 1 } }, equals: true, "all close themselves")
    }

    /// Выбранный вручную iPhone просыпается дольше предела главного потока.
    private static func testSlowPhoneIsPickedUpLate() throws {
        let phone = AudioInputDevice(id: 3, uid: "phone", name: "iPhone",
                                     transport: kAudioDeviceTransportTypeContinuityCaptureWireless)
        for needed in [true, false] {
            let rig = ProbeRig(preferred: phone, systemDefault: ProbeRig.builtIn,
                               behaviours: ["direct: iPhone": .hangs])
            func press() -> Bool {
                do { try rig.capture.startRecording(inputDevicePreference: "phone"); return true } catch { return false }
            }
            try expect(press(), equals: false, "the main thread does not wait for the phone")
            try expect(press(), equals: false, "nor does it start a second call")
            try expect(rig.inputs.count, equals: 1, "one call to the phone")
            rig.capture.stopEngine()
            rig.inputs[0].release()
            guard needed else {
                try expect(waitUntil { rig.inputs[0].closeCount == 1 }, equals: true,
                           "a microphone nobody needs any more does not stay on")
                try expect(rig.capture.isEngineStarted, equals: false, "and the capture stays closed")
                continue
            }
            try expect(waitUntil { press() }, equals: true, "the keeper's next try picks the late input up")
            try expect(rig.inputs.count, equals: 1, "without opening another one")
            rig.inputs[0].speak()
            try expect(rig.capture.capturedSampleCount > 0, equals: true, "and it records")
            Thread.sleep(forTimeInterval: 0.8)
            try expect(rig.inputs[0].closeCount, equals: 0, "an input in use is not closed as unused")
            rig.capture.stopEngine()
            try expect(rig.inputs[0].closeCount, equals: 1, "it closes with the recording")
        }
    }

    /// Страж переоткрыл iPhone посреди записи, а тот ответил после предела.
    /// Проверяем вместе со стражем: забирает вход именно он.
    private static func testLateInputIsKeptMidRecording() throws {
        let phone = AudioInputDevice(id: 3, uid: "phone", name: "iPhone",
                                     transport: kAudioDeviceTransportTypeContinuityCaptureWireless)
        let rig = ProbeRig(preferred: phone, systemDefault: ProbeRig.builtIn,
                           behaviours: ["direct: iPhone": .hangs])
        func press() -> Bool {
            do { try rig.capture.startRecording(inputDevicePreference: "phone"); return true } catch { return false }
        }
        try expect(press(), equals: false, "the phone is slow at the press too")
        rig.inputs[0].release()
        try expect(waitUntil { press() }, equals: true, "the recording runs on the phone")
        rig.inputs[0].speak()

        var reopened = true
        do { try rig.capture.restartEngineKeepingRecording(inputDevicePreference: "phone") } catch { reopened = false }
        try expect(reopened, equals: false, "reopened mid-recording, it is slow again")
        try expect(rig.capture.adoptLateInput(), equals: false, "nothing to keep while it is still opening")
        rig.inputs[1].release()

        try MainActor.assumeIsolated {
            let app = DictorApp()
            app.audio = rig.capture
            app.isRecording = true
            app.startCaptureKeeper(owesStartCue: false)
            defer { app.stopCaptureKeeper() }
            func speakOn(_ seconds: Double, until done: () -> Bool = { false }) -> Bool {
                let deadline = ProcessInfo.processInfo.systemUptime + seconds
                while ProcessInfo.processInfo.systemUptime < deadline {
                    if done() { return true }
                    rig.inputs[1].speak()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                }
                return done()
            }
            try expect(speakOn(2) { rig.capture.isEngineStarted }, equals: true,
                       "the keeper takes over the input that audio already flows from")
            _ = speakOn(0.9)
            try expect(rig.inputs[1].closeCount, equals: 0, "it is not closed as unused in mid-sentence")
            try expect(rig.inputs.count, equals: 2, "and nothing is opened again")
        }
        _ = rig.capture.endRecording()
        rig.capture.stopEngine()
        try expect(rig.inputs[1].closeCount, equals: 1, "it closes with the recording")
    }

    private static func testSilentEngineIsReplacedMidRecording() throws {
        let rig = ProbeRig(preferred: nil, systemDefault: ProbeRig.builtIn, behaviours: [:])
        try rig.capture.startRecording()
        rig.inputs[0].speak()
        let before = rig.capture.capturedSampleCount
        var scanner = SpeechPause.Scanner()
        func pollCapture() throws {
            guard let delta = rig.capture.recordingSegments(after: scanner.segmentCount,
                                                            limit: EarlyTranscriptionTiming.maximumSamples) else {
                throw SelfTestFailure.failed("the early scanner lost the recording across an input change")
            }
            _ = scanner.poll(delta)
        }
        try pollCapture()
        try rig.capture.restartEngineKeepingRecording(inputDevicePreference: "")
        try expect(rig.routes, equals: ["engine", "direct: MacBook Pro Microphone"],
                   "a silent engine is replaced with the direct input")
        try expect(rig.capture.capturedSampleCount, equals: before, "what was said is kept")
        rig.inputs[0].speak()
        try expect(rig.capture.capturedSampleCount, equals: before, "the old input is cut off")
        rig.inputs[1].speak()
        try expect(rig.capture.capturedSampleCount > before, equals: true, "the new one continues the recording")
        try pollCapture()
        // Смена входа не должна разрывать ни префикс на паузе, ни окно
        // черновика. Сверяем оба с тем, что досталось чистовому проходу.
        let draft = rig.capture.recordingSnapshot(maxSeconds: 0.125)
        let final = rig.capture.endRecording().samples
        try expect(scanner.samples == final, equals: true, "the scanner receives each buffer exactly once")
        try expect(draft.elementsEqual(final.suffix(Int(0.125 * SAMPLE_RATE))), equals: true,
                   "a draft spanning the input change uses exactly the latest samples")
        rig.capture.stopEngine()
    }

    /// Системный вход через движок, посреди записи надели наушники.
    private static func testHeadphonesArriveMidRecording() throws {
        let rig = ProbeRig(preferred: nil, systemDefault: ProbeRig.builtIn, behaviours: [:])
        try rig.capture.startRecording()
        rig.inputs[0].speak()
        rig.systemDefault = ProbeRig.headset
        try rig.capture.restartEngineKeepingRecording(inputDevicePreference: "")
        try expect(rig.routes.last, equals: "direct: MacBook Pro Microphone", "the recording stays on its mic")
        try rig.capture.restartEngineKeepingRecording(inputDevicePreference: "")
        try expect(rig.routes, equals: ["engine", "direct: MacBook Pro Microphone", "direct: AirPods"],
                   "that mic went silent too: on to the new default, and never back to the engine")
        _ = rig.capture.endRecording()
        rig.capture.stopEngine()
        try rig.capture.startRecording()
        try expect(rig.routes.last, equals: "engine", "the next recording opens the new default as usual")
        rig.capture.stopEngine()
    }

    /// Наушники надели сразу после диктовки, пока вход ещё открыт.
    private static func testHeadphonesArriveAfterRecording() throws {
        func action(terminating: Bool = false, recording: Bool = false, busy: Bool = false,
                    open: Bool = true, chosen: Bool = false) -> DefaultInputChangeAction {
            defaultInputChangeAction(isTerminating: terminating, isRecording: recording, isBusy: busy,
                                     isInputOpen: open, hasChosenMicrophone: chosen)
        }
        try expect(action(recording: true, chosen: true), equals: .noteForKeeper, "a recording is left to the keeper")
        try expect(action(open: false), equals: .ignore, "nothing is open: the next press opens the new input anyway")
        try expect(action(terminating: true), equals: .ignore, "quitting closes the input itself")

        try MainActor.assumeIsolated {
            for (chosen, busy) in [("", false), ("", true), ("built-in", false), ("built-in", true)] {
                let rig = ProbeRig(preferred: chosen.isEmpty ? nil : ProbeRig.builtIn,
                                   systemDefault: ProbeRig.builtIn, behaviours: [:])
                try withReadyApp(rig, chosen: chosen) { app in
                    try rig.capture.startRecording(inputDevicePreference: chosen)
                    _ = rig.capture.endRecording()

                    app.isBusy = busy
                    rig.systemDefault = ProbeRig.headset
                    app.handleDefaultInputChange()
                    if busy {
                        try expect(rig.inputs[0].closeCount, equals: 0,
                                   "nothing blocks the main thread before insertion")
                        app.isBusy = false
                        app.runDeferredAudioRouteRefreshIfNeeded()
                    }
                    try expect(rig.inputs[0].closeCount, equals: chosen.isEmpty ? 1 : 0,
                               "the old input is closed, a microphone chosen by hand stays open (busy: \(busy))")
                    try expect(app.isReady, equals: true, "the hotkey keeps working")
                    try rig.capture.startRecording(inputDevicePreference: chosen)
                    try expect(rig.inputs.count, equals: chosen.isEmpty ? 2 : 1,
                               "the next press records from the new default input")
                    rig.capture.stopEngine()
                }
            }
        }
    }

    /// Готовая служба на подставном входе. Выбор микрофона подменён только в
    /// этом процессе: настройки работающей службы не трогаем.
    @MainActor
    private static func withReadyApp(_ rig: ProbeRig, chosen: String,
                                     _ body: (DictorApp) throws -> Void) throws {
        let app = DictorApp()
        let defaults = app.settings.defaults
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defaults.removeVolatileDomain(forName: domain)
        defaults.setVolatileDomain(saved.merging([Settings.keyInputDevice: chosen]) { $1 }, forName: domain)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(saved, forName: domain)
        }
        app.audio = rig.capture
        app.isCoreRuntimeReady = true
        app.isReady = true
        try body(app)
    }

    /// Вход не открылся к нажатию, человек отпустил клавишу, а вход по
    /// умолчанию тем временем сменился. Опоздавший вход открыт со старого.
    private static func testLateInputOfPreviousRouteIsDropped() throws {
        let slowMic = "direct: MacBook Pro Microphone"
        try MainActor.assumeIsolated {
            for chosen in ["", "built-in"] {
                for duringPress in [true, false] {
                    for openedBeforeChange in [true, false] {
                        let note = "chosen: \(chosen), during the press: \(duringPress), opened first: \(openedBeforeChange)"
                        let rig = ProbeRig(preferred: chosen.isEmpty ? nil : ProbeRig.builtIn,
                                           systemDefault: ProbeRig.builtIn,
                                           behaviours: ["engine": .hangs, slowMic: .hangs], directIsPatient: true)
                        func press() -> Bool {
                            do {
                                try rig.capture.startRecording(inputDevicePreference: chosen)
                                return true
                            } catch { return false }
                        }
                        try withReadyApp(rig, chosen: chosen) { app in
                            try expect(press(), equals: false, "nothing opened in time (\(note))")
                            guard let slow = rig.inputs.first(where: { $0.route.label == slowMic }) else {
                                throw SelfTestFailure.failed("the slow microphone was never called (\(note))")
                            }
                            func open() { slow.release(); Thread.sleep(forTimeInterval: 0.15) }
                            @MainActor func change() {
                                rig.systemDefault = ProbeRig.headset
                                app.handleDefaultInputChange()
                            }
                            app.isRecording = duringPress
                            if duringPress { change() }
                            if openedBeforeChange { open() }
                            app.isRecording = false
                            if duringPress { app.runDeferredAudioRouteRefreshIfNeeded() } else { change() }
                            if !openedBeforeChange { open() }

                            try expect(waitUntil { press() }, equals: true, "the next press opens an input (\(note))")
                            try expect(rig.routes.last, equals: chosen.isEmpty ? "direct: AirPods" : slowMic,
                                       "it records from the new default, or from the chosen microphone (\(note))")
                            try expect(slow.closeCount, equals: chosen.isEmpty ? 1 : 0,
                                       "only a late input of the previous route is closed (\(note))")
                        }
                        _ = rig.capture.endRecording()
                        rig.capture.stopEngine()
                        rig.inputs.forEach { $0.release() }
                    }
                }
            }
        }
    }

    /// Движок сам сообщил о смене устройств, когда никто не диктует. Раньше
    /// служба открывала вход заново, а клавиша тем временем не работала.
    private static func testIdleRouteChangeKeepsHotkey() throws {
        let rig = ProbeRig(preferred: nil, systemDefault: ProbeRig.builtIn, behaviours: [:])
        try MainActor.assumeIsolated {
            try withReadyApp(rig, chosen: "") { app in
                try rig.capture.startRecording()
                _ = rig.capture.endRecording()
                app.handleAudioConfigurationChange()
                try expect(rig.inputs[0].closeCount, equals: 1, "the old input is closed at once")
                try expect(app.isReady && !app.isRestartingAudioInput, equals: true, "the hotkey keeps working")
                try expect(rig.inputs.count, equals: 1, "nothing is opened until the next press")
            }
        }
    }

    /// Движок ответил позже предела, но ответил: он просто долго просыпался.
    private static func testSlowEngineIsForgiven() throws {
        for (pause, forgiven) in [(0.0, true), (1.6, false)] {
            let rig = ProbeRig(preferred: nil, systemDefault: ProbeRig.builtIn, behaviours: ["engine": .hangs])
            try rig.capture.startRecording()
            Thread.sleep(forTimeInterval: pause)
            rig.inputs[0].release()
            try expect(waitUntil { rig.inputs[0].closeCount == 1 }, equals: true, "the late engine closes itself")
            rig.capture.stopEngine()
            try rig.capture.startRecording()
            try expect(rig.routes.filter { $0 == "engine" }.count, equals: forgiven ? 2 : 1,
                       forgiven ? "a slow engine is used again" : "a hung one is not, even after it returns")
            rig.inputs.forEach { $0.release() }
            rig.capture.stopEngine()
        }
    }

    private static func testDirectInputBuffers() throws {
        for channels in [1, 2, 3] as [UInt32] {
            guard let format = directInputBufferFormat(sampleRate: 44_100, channels: channels) else {
                throw SelfTestFailure.failed("no buffer format for \(channels) channels")
            }
            let count = Int(channels)
            let interleaved = (0..<(4 * count)).map { Float($0) }
            let buffer = interleaved.withUnsafeBytes {
                directInputPCMBuffer(data: $0.baseAddress!, byteCount: $0.count, format: format)
            }
            try expect(buffer?.frameLength, equals: 4, "\(channels) ch: frame count")
            try expect(buffer?.floatChannelData?[count - 1][2], equals: Float(2 * count + count - 1),
                       "\(channels) ch: channels are separated")
        }
    }

    // MARK: - На настоящем микрофоне

    /// Не входит в `all`: включает микрофон. Звук никуда не пишется.
    static func testAudioInputLive() throws {
        let situation = currentAudioInputSituation(preference: "")
        print("system default: \(situation.systemDefault?.name ?? "unknown")")
        for device in availableAudioInputDevices() {
            print("input: \(device.name) [\(device.uid)], \(audioDeviceInputChannelCount(device.id)) ch")
        }
        try live("system default", AudioInputOpener(), preference: "")
        // Телефон не будим: на его экране появляется «микрофон используется».
        for device in availableAudioInputDevices() where !isContinuityAudioInput(device) {
            try live("chosen \(device.name)", AudioInputOpener(), preference: device.uid)
        }

        var stuck = AudioInputOpener.Environment()
        let make = stuck.makeSession
        stuck.makeSession = { $0 == .engine ? ProbeInput(route: $0, behaviour: .hangs) : make($0) }
        try live("stuck engine", AudioInputOpener(environment: stuck), preference: "")
    }

    private static func live(_ name: String, _ opener: AudioInputOpener, preference: String) throws {
        let capture = AudioCapture(opener: opener)
        for round in 1...2 {
            let startedAt = ProcessInfo.processInfo.systemUptime
            // Как и страж записи, пробуем снова: вход, который открылся после
            // предела (микрофон iPhone просыпается до 4,5 с), подхватится.
            var longestWait = 0.0
            var lastError: Error?
            let opened = waitUntil(8) {
                do {
                    let pressedAt = ProcessInfo.processInfo.systemUptime
                    defer { longestWait = max(longestWait, ProcessInfo.processInfo.systemUptime - pressedAt) }
                    try capture.startRecording(inputDevicePreference: preference)
                    return true
                } catch {
                    lastError = error
                    return false
                }
            }
            guard opened else { throw lastError ?? AudioInputOpenError.noInput }
            try expect(longestWait < 2.8, equals: true, "\(name): one attempt held the caller for \(longestWait) s")
            let openedAt = ProcessInfo.processInfo.systemUptime
            let heard = waitUntil(3) { capture.capturedSampleCount > 0 }
            let heardAt = ProcessInfo.processInfo.systemUptime
            Thread.sleep(forTimeInterval: 1)
            let recording = capture.endRecording()
            let peak = recording.samples.map(abs).max() ?? 0
            print(String(format: "%@ #%d: open %.0f ms, first audio %.0f ms, %d samples, peak %.4f, fallback %@",
                         name, round, (openedAt - startedAt) * 1000, (heardAt - startedAt) * 1000,
                         recording.samples.count, peak, capture.inputFallbackDeviceName ?? "no"))
            capture.stopEngine()
            try expect(heard && recording.samples.count > 14_000, equals: true, "\(name): audio flows")
            try expect(peak > 0, equals: true, "\(name): audio is not digital silence")
        }
    }
}
#endif
