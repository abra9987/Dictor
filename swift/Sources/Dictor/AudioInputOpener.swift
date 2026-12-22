import Foundation

// MARK: - Открытие микрофона с пределом ожидания
//
// Вызовы CoreAudio могут не вернуться: см. `AudioInputSession.swift`. Поэтому
// каждый из них идёт на своём потоке, а главный ждёт ограниченное время.
// Застрявший поток не трогают и не ждут: когда вызов вернётся, он сам за
// собой закроет.

enum AudioInputRoute: Equatable, Sendable {
    case engine
    case direct(AudioInputDevice)

    var label: String {
        switch self {
        case .engine: return "engine"
        case .direct(let device): return "direct: \(device.name)"
        }
    }
}

/// Что известно об устройствах перед открытием.
struct AudioInputSituation: Sendable {
    var preferred: AudioInputDevice?
    /// Вход на случай, когда микрофон не выбран: `defaultRecordingInput`.
    var systemDefault: AudioInputDevice?
    /// Движок открывает то, что вход по умолчанию у системы, и только это.
    /// Там iPhone — движок пропускаем.
    var engineOpensDefault = true
    /// Все подключённые входы.
    var connected: [AudioInputDevice] = []
}

/// Порядок попыток. Движок открывает только системный вход и никогда не
/// переключается на другой: именно переключение его и ломало.
///
/// Микрофон, выбранный вручную, открывается напрямую, даже когда он же и
/// системный: движок глохнет при любой смене наушников, а прямой захват
/// замечает только пропажу своего устройства.
///
/// `staying` — с какого микрофона шла запись, когда движок замолчал. Без
/// выбора вручную она на нём и остаётся, пока он подключён: новый системный
/// вход, обычно Bluetooth, в этот миг ещё просыпается.
///
/// `midRecording` — вход переоткрывается посреди записи: движок тогда
/// последний, сразу после смены устройств он и отказывает.
func audioInputRoutes(_ situation: AudioInputSituation, engineAllowed: Bool,
                      midRecording: Bool = false,
                      staying: AudioInputDevice? = nil) -> [AudioInputRoute] {
    let systemDefault = situation.systemDefault.map(AudioInputRoute.direct)
    let engine: AudioInputRoute? = engineAllowed && situation.engineOpensDefault ? .engine : nil
    let candidates: [AudioInputRoute?]
    if let preferred = situation.preferred {
        candidates = [.direct(preferred), preferred.id == situation.systemDefault?.id ? nil : systemDefault, engine]
    } else if let staying, staying != situation.systemDefault, situation.connected.contains(staying) {
        candidates = [.direct(staying), systemDefault, engine]
    } else {
        candidates = midRecording ? [systemDefault, engine] : [engine, systemDefault]
    }
    return candidates.compactMap { $0 }
}

struct OpenedAudioInput: Sendable {
    let session: any AudioInputSession
    let route: AudioInputRoute
    /// Микрофон, с которого идёт запись; у движка — системный вход на миг
    /// открытия.
    let device: AudioInputDevice?
    /// Номер сеанса: по нему `AudioCapture` отличает его буферы от чужих.
    let token: UInt64
    /// Выбранный микрофон не открылся, запись идёт с другого.
    let fallbackDeviceName: String?
}

enum AudioInputOpenError: LocalizedError {
    case stillOpening
    case noInput

    var errorDescription: String? {
        switch self {
        case .stillOpening: return "The microphone is still opening: CoreAudio has not answered yet."
        case .noInput: return "No audio input could be opened."
        }
    }
}

private final class DeadlineExchange<Value: Sendable>: @unchecked Sendable {
    let lock = NSLock()
    let done = DispatchSemaphore(value: 0)
    var value: Value?
    var abandoned = false
}

/// Выполняет `body` на отдельном потоке и ждёт не дольше `seconds`. nil —
/// не дождались; тогда результат, когда он появится, получит `late`.
func runWithDeadline<Value: Sendable>(
    _ seconds: TimeInterval, threadName: String, qualityOfService: QualityOfService = .userInitiated,
    late: @escaping @Sendable (Value) -> Void,
    body: @escaping @Sendable () -> Value
) -> Value? {
    let exchange = DeadlineExchange<Value>()
    let thread = Thread {
        let value = body()
        exchange.lock.lock()
        let abandoned = exchange.abandoned
        if !abandoned { exchange.value = value }
        exchange.lock.unlock()
        exchange.done.signal()
        if abandoned { late(value) }
    }
    thread.name = threadName
    thread.qualityOfService = qualityOfService
    thread.start()
    _ = exchange.done.wait(timeout: .now() + seconds)
    exchange.lock.lock()
    defer { exchange.lock.unlock() }
    if exchange.value == nil { exchange.abandoned = true }
    return exchange.value
}

final class AudioInputOpener: @unchecked Sendable {
    struct Environment: Sendable {
        var situation: @Sendable (_ preference: String) -> AudioInputSituation = { preference in
            currentAudioInputSituation(preference: preference)
        }
        var makeSession: @Sendable (AudioInputRoute) -> any AudioInputSession = { route in
            switch route {
            case .engine: return EngineInputSession()
            case .direct(let device): return DirectInputSession(device: device)
            }
        }
        /// Сколько ждать движок, прежде чем перейти на прямой захват.
        /// Самое долгое удачное открытие в отчётах (AirPods) — 1,04 с.
        var engineDeadline: TimeInterval = 1.5
        /// Движок, ответивший хоть и поздно, но за это время, просто долго
        /// просыпался (2,1 с на холодном запуске). Зависания в отчётах — от 7 с.
        var engineForgivenWithin: TimeInterval = 4
        /// То же для прямого захвата; обычно он открывается за 0,1–0,3 с.
        var directDeadline: TimeInterval = 1.2
        /// Микрофон iPhone, выбранный вручную, просыпается до 4,5 с: ждёт его
        /// рабочий поток, а не главный, и вход заберёт страж записи.
        var continuityDeadline: TimeInterval = 6
        /// Сколько всего ждёт главный поток.
        var totalDeadline: TimeInterval = 2.5
        var closeDeadline: TimeInterval = 0.5
        /// Сколько хранить вход, который открылся после предела: его
        /// заберёт следующая попытка стража.
        var lateInputLifetime: TimeInterval = 4
    }

    private let environment: Environment
    private let lock = NSLock()
    private var isOpening = false
    /// Пока вход открывался, сменился маршрут: опоздав, он уже не нужен.
    private var openingIsStale = false
    /// Способы, чей вызов ещё не вернулся: второй раз их не зовут, иначе
    /// каждое нажатие занимало бы ещё один поток.
    private var busyRoutes: [AudioInputRoute] = []
    /// Движок не ответил в срок — до перезапуска его не зовут: прямой захват
    /// делает то же без ожидания. Снимается, если движок только опоздал
    /// (`engineForgivenWithin`).
    private var engineGaveUp = false
    private var lateInput: (input: OpenedAudioInput, preference: String)?

    init(environment: Environment = Environment()) {
        self.environment = environment
    }

    /// `handlers` выдаёт приёмник и номер для каждой новой попытки.
    func open(preference: String, avoidEngine: Bool = false,
              midRecording: Bool = false, staying: AudioInputDevice? = nil,
              handlers: @escaping @Sendable () -> (token: UInt64, handlers: AudioInputHandlers)
    ) throws -> OpenedAudioInput {
        if let late = takeLateInput() {
            if late.preference == preference {
                log("AudioCapture: using the input that opened late (\(late.input.route.label))")
                return late.input
            }
            close(late.input.session)
        }
        lock.lock()
        guard !isOpening else {
            lock.unlock()
            throw AudioInputOpenError.stillOpening
        }
        isOpening = true
        openingIsStale = false
        lock.unlock()

        let startedAt = ProcessInfo.processInfo.systemUptime
        let result = runWithDeadline(environment.totalDeadline, threadName: "Dictor audio open") {
            [self] (late: Result<OpenedAudioInput, Error>) in
            let milliseconds = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
            switch late {
            case .success(let input):
                log("AudioCapture: input opened late, after \(milliseconds) ms (\(input.route.label))")
                keepLateInput(input, preference: preference)
            case .failure(let error):
                log("AudioCapture: input open failed late, after \(milliseconds) ms: \(Self.detail(error))")
            }
            finishOpening()
        } body: { [self] in
            Result { try openOnWorker(preference: preference, avoidEngine: avoidEngine,
                                          midRecording: midRecording, staying: staying, handlers: handlers) }
        }
        guard let result else {
            log("AudioCapture: input did not open within \(Int(environment.totalDeadline * 1000)) ms, not waiting")
            throw AudioInputOpenError.stillOpening
        }
        finishOpening()
        return try result.get()
    }

    func close(_ session: any AudioInputSession) {
        let closed = runWithDeadline(environment.closeDeadline, threadName: "Dictor audio close") {
            (_: Bool) in log("AudioCapture: input closed late")
        } body: {
            session.close()
            return true
        }
        if closed == nil {
            log("AudioCapture: input did not close within \(Int(environment.closeDeadline * 1000)) ms, not waiting")
        }
    }

    private func openOnWorker(
        preference: String, avoidEngine: Bool, midRecording: Bool, staying: AudioInputDevice?,
        handlers: @Sendable () -> (token: UInt64, handlers: AudioInputHandlers)
    ) throws -> OpenedAudioInput {
        let situation = environment.situation(preference)
        log("AudioCapture: opening, chosen \(situation.preferred?.name ?? "system default"), default \(situation.systemDefault?.name ?? "unknown")")
        var lastError: Error = AudioInputOpenError.noInput
        for route in audioInputRoutes(situation, engineAllowed: !avoidEngine,
                                      midRecording: midRecording, staying: staying) {
            guard claim(route) else {
                log("AudioCapture: \(route.label) skipped, its last call did not return in time")
                continue
            }
            let startedAt = ProcessInfo.processInfo.systemUptime
            let target = handlers()
            let session = environment.makeSession(route)
            do {
                try open(session, route, target.handlers)
            } catch {
                lastError = error
                log("AudioCapture: \(route.label) did not open: \(Self.detail(error))")
                continue
            }
            let milliseconds = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
            log("AudioCapture: input open in \(milliseconds) ms (\(route.label))")
            var fallback: String?
            if let preferred = situation.preferred, preferred.id != situation.systemDefault?.id,
               route != .direct(preferred) {
                fallback = preferred.name
            }
            let device: AudioInputDevice?
            if case .direct(let opened) = route { device = opened } else { device = situation.systemDefault }
            return OpenedAudioInput(session: session, route: route, device: device,
                                    token: target.token, fallbackDeviceName: fallback)
        }
        throw lastError
    }

    private func open(_ session: any AudioInputSession, _ route: AudioInputRoute,
                      _ handlers: AudioInputHandlers) throws {
        let deadline = deadline(for: route)
        let startedAt = ProcessInfo.processInfo.systemUptime
        // Застрявший движок крутится минутами — не на высшем приоритете.
        let result = runWithDeadline(deadline, threadName: "Dictor audio \(route == .engine ? "engine" : "direct")",
                                     qualityOfService: route == .engine ? .default : .userInitiated) {
            [self] (late: Result<Void, Error>) in
            let seconds = ProcessInfo.processInfo.systemUptime - startedAt
            log("AudioCapture: stuck call returned after \(Int(seconds * 1000)) ms (\(route.label))")
            if route == .engine, seconds < environment.engineForgivenWithin {
                lock.lock()
                engineGaveUp = false
                lock.unlock()
            }
            if case .success = late { session.close() }
        } body: { [self] in
            let result = Result { try session.open(handlers) }
            lock.lock()
            busyRoutes.removeAll { $0 == route }
            lock.unlock()
            return result
        }
        guard let result else {
            if route == .engine {
                lock.lock()
                engineGaveUp = true
                lock.unlock()
            }
            log("AudioCapture: no answer within \(Int(deadline * 1000)) ms (\(route.label)), trying another way")
            throw AudioInputOpenError.stillOpening
        }
        try result.get()
    }

    private func deadline(for route: AudioInputRoute) -> TimeInterval {
        switch route {
        case .engine: return environment.engineDeadline
        case .direct(let device):
            return isContinuityAudioInput(device) ? environment.continuityDeadline : environment.directDeadline
        }
    }

    /// Занимает способ на время вызова; false — прежний вызов ещё висит.
    private func claim(_ route: AudioInputRoute) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !busyRoutes.contains(route), !(route == .engine && engineGaveUp) else { return false }
        busyRoutes.append(route)
        return true
    }

    private func finishOpening() {
        lock.lock()
        isOpening = false
        lock.unlock()
    }

    private func keepLateInput(_ input: OpenedAudioInput, preference: String) {
        lock.lock()
        guard !openingIsStale else {
            lock.unlock()
            log("AudioCapture: late input belongs to the previous route, closing")
            close(input.session)
            return
        }
        lateInput = (input, preference)
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + environment.lateInputLifetime) { [weak self] in
                guard let self, let unused = takeLateInput(token: input.token) else { return }
                log("AudioCapture: late input was not needed, closing")
                unused.input.session.close()
            }
    }

    /// Вход, который никто ещё не забрал: опоздал или до сих пор открывается.
    var hasUnclaimedInput: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isOpening || lateInput != nil
    }

    /// Вход по умолчанию сменился: опоздавший открыт со старого, а настройка
    /// у него та же, и следующее нажатие взяло бы его как свой.
    func discardLateInput() {
        lock.lock()
        openingIsStale = isOpening
        lock.unlock()
        guard let late = takeLateInput() else { return }
        log("AudioCapture: late input belongs to the previous route, closing")
        close(late.input.session)
    }

    /// Забирает опоздавший вход под замком: таймер и запись его не поделят.
    /// Без `token` — любой.
    func takeLateInput(token: UInt64? = nil) -> (input: OpenedAudioInput, preference: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard let late = lateInput, token == nil || late.input.token == token else { return nil }
        lateInput = nil
        return late
    }

    private static func detail(_ error: Error) -> String {
        singleLineLogDetail(audioStartupErrorDescription(error))
    }
}

func currentAudioInputSituation(preference: String) -> AudioInputSituation {
    let devices = availableAudioInputDevices()
    let defaultID = defaultAudioInputDeviceID()
    let preferred = audioInputDevice(matching: preference, in: devices)
    if preferred == nil, normalizedInputDevicePreference(preference) != nil {
        log("AudioCapture: saved input device unavailable, using system default")
    }
    let systemDefault = devices.first { $0.id == defaultID }
    let recording = defaultRecordingInput(systemDefault: systemDefault, devices: devices)
    if let systemDefault, let recording, recording != systemDefault {
        log("AudioCapture: the system default input is an iPhone, using \(recording.name)")
    }
    return AudioInputSituation(preferred: preferred, systemDefault: recording,
                               engineOpensDefault: recording == systemDefault, connected: devices)
}
