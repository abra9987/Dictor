import Foundation
import CoreAudio
import Darwin

// MARK: - Сторож главного потока
//
// Появилось 2026-12-09: у Рустама после подключения наушников Dictor
// «фризит», и обновление с перехватом клавиши на своём потоке (1.12) не
// помогло — «один в один то же самое». Строки о занятом главном потоке
// (`main thread spent …`, `main thread busy …`) пишет сам главный поток,
// когда освобождается: зависни он насовсем — в логе пусто, а метка говорит
// только, в каком участке, но не на чём он стоит.
//
// Сторож живёт на своём потоке и раз в четверть секунды стучится в главный.
// Не ответил дольше порога — строка в лог прямо во время зависания, и
// снимок стеков всех потоков системной утилитой `sample`: по нему видно
// функцию, на которой стоит главный поток. Снимки лежат в
// ~/Library/Logs/Dictor-stalls и уходят в архив «Сообщить о проблеме».

final class StallWatchdog: @unchecked Sendable {
    static let shared = StallWatchdog()

    struct Config {
        /// Главный поток молчит дольше — это зависание.
        var stallSeconds: TimeInterval = 2.0
        /// Пока зависание длится, лог повторяет строку с этим шагом.
        var repeatSeconds: TimeInterval = 5.0
        /// Сколько секунд снимает `sample`.
        var sampleSeconds: Int = 2
        /// Не чаще одного снимка за столько секунд: зависания идут сериями.
        var sampleCooldownSeconds: TimeInterval = 60
        /// Сколько снимков хранить.
        var keepSamples: Int = 5
        var sampleDirectory: URL = StallWatchdog.defaultSampleDirectory
    }

    static var defaultSampleDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Dictor-stalls", isDirectory: true)
    }

    static let tickSeconds: TimeInterval = 0.25

    private let lock = NSLock()
    private var config = Config()
    private var thread: Thread?
    private var running = false
    /// Поток прошлого запуска, не успевший заметить stop, не должен
    /// работать рядом с новым.
    private var generation = 0
    private var lastResponse: TimeInterval = 0
    private var pingInFlight = false
    private var checkpointLabel = "idle"
    private var checkpointAt: TimeInterval = 0
    private var lastSampleAt: TimeInterval = -.infinity
    /// Для самотеста: что сторож сказал и куда положил снимки.
    private(set) var events: [String] = []
    private(set) var sampleFiles: [URL] = []

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Метка главного потока в копии, которую можно читать с другого
    /// потока: `MainThreadCheckpoint` принадлежит главному.
    static func noteCheckpoint(_ label: String) {
        shared.lock.lock()
        shared.checkpointLabel = label
        shared.checkpointAt = now
        shared.lock.unlock()
    }

    func start(config: Config = Config()) {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        self.config = config
        running = true
        generation += 1
        let myGeneration = generation
        lastResponse = Self.now
        pingInFlight = false
        events = []
        sampleFiles = []
        let thread = Thread { [weak self] in self?.run(generation: myGeneration) }
        thread.name = "Dictor stall watchdog"
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
    }

    func stop() {
        lock.lock()
        running = false
        thread = nil
        lock.unlock()
    }

    private func run(generation myGeneration: Int) {
        var lastTick = Self.now
        var stallSince: TimeInterval?
        var lastReport: TimeInterval = 0
        while true {
            Thread.sleep(forTimeInterval: Self.tickSeconds)
            let now = Self.now
            lock.lock()
            guard running, generation == myGeneration else { lock.unlock(); return }
            let config = self.config
            // Сам сторож проспал (сон Mac, App Nap): молчание главного в это
            // время ничего не значит — начинаем отсчёт заново.
            if now - lastTick > Self.tickSeconds + 1.0 {
                lastResponse = now
            }
            lastTick = now
            if !pingInFlight {
                pingInFlight = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    self.lastResponse = Self.now
                    self.pingInFlight = false
                    self.lock.unlock()
                }
            }
            let response = lastResponse
            let label = checkpointLabel
            let sinceMark = checkpointAt > 0 ? now - checkpointAt : 0
            lock.unlock()

            if let since = stallSince {
                if response > since {
                    stallSince = nil
                    note("main thread stall ended after \(Self.ms(response - since)); last at \"\(label)\"")
                } else if now - lastReport >= config.repeatSeconds {
                    lastReport = now
                    note("main thread still stalled for \(Self.ms(now - since)); last at \"\(label)\" \(Self.ms(sinceMark)) ago")
                }
                continue
            }
            let silent = now - response
            guard silent >= config.stallSeconds else { continue }
            stallSince = response
            lastReport = now
            note("main thread stalled: no answer for \(Self.ms(silent)); last at \"\(label)\" \(Self.ms(sinceMark)) ago")
            captureSampleIfAllowed(config: config, now: now)
        }
    }

    private func note(_ line: String) {
        log(line)
        lock.lock()
        events.append(line)
        lock.unlock()
    }

    private func captureSampleIfAllowed(config: Config, now: TimeInterval) {
        lock.lock()
        let allowed = now - lastSampleAt >= config.sampleCooldownSeconds
        if allowed { lastSampleAt = now }
        lock.unlock()
        guard allowed else { return }
        // `sample` идёт несколько секунд — не на потоке сторожа, иначе он
        // не заметит, что главный ожил.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.captureSample(config: config)
        }
    }

    private func captureSample(config: Config) {
        let directory = config.sampleDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            note("stall sample skipped: cannot create \(directory.lastPathComponent): \(error.localizedDescription)")
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let file = directory.appendingPathComponent("stall-\(formatter.string(from: Date())).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = [String(getpid()), String(config.sampleSeconds), "-mayDie", "-file", file.path]
        process.environment = systemToolProcessEnvironment()
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do {
            try process.run()
        } catch {
            note("stall sample failed to start: \(error.localizedDescription)")
            return
        }
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: file.path) else {
            note("stall sample failed (status \(process.terminationStatus)): \(singleLineLogDetail(errorText))")
            return
        }
        note("stall sample saved: \(file.lastPathComponent)")
        lock.lock()
        sampleFiles.append(file)
        lock.unlock()
        Self.prune(directory: directory, keep: config.keepSamples)
    }

    static func prune(directory: URL, keep: Int) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix("stall-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent } ?? []
        for old in files.dropFirst(keep) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    /// Снимки для архива «Сообщить о проблеме», свежие первыми.
    static func savedSamples(in directory: URL = defaultSampleDirectory) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("stall-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static func ms(_ seconds: TimeInterval) -> String {
        "\(Int(max(0, seconds) * 1000)) ms"
    }
}

#if DEBUG
extension DictorSelfTest {
    /// Главный поток блокируется на 3,5 с — сторож обязан сказать об этом
    /// во время зависания, снять стеки, где виден главный поток, и
    /// заметить, что тот ожил. `sample` должен работать на той macOS, где
    /// идёт тест: CI гоняет его на 15 и на 26.
    static func testStallWatchdog() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictor-stall-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let watchdog = StallWatchdog.shared
        var config = StallWatchdog.Config()
        config.stallSeconds = 1.0
        config.sampleSeconds = 1
        config.sampleCooldownSeconds = 0
        config.sampleDirectory = directory
        watchdog.start(config: config)
        defer { watchdog.stop() }
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        try expect(watchdog.events.isEmpty, equals: true,
                   "a responsive main thread must not be reported: \(watchdog.events)")

        MainActor.assumeIsolated { MainThreadCheckpoint.mark("stall self-test") }
        usleep(3_500_000)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline,
              watchdog.sampleFiles.isEmpty
                || !watchdog.events.contains(where: { $0.contains("stall ended") }) {
            if watchdog.events.contains(where: { $0.contains("sample failed") }) { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        MainActor.assumeIsolated { MainThreadCheckpoint.mark("idle") }
        let events = watchdog.events
        try expect(events.contains { $0.contains("main thread stalled") && $0.contains("\"stall self-test\"") },
                   equals: true, "the stall must be logged with the checkpoint label: \(events)")
        try expect(events.contains { $0.contains("stall ended") }, equals: true,
                   "the end of the stall must be logged: \(events)")
        guard let file = watchdog.sampleFiles.first else {
            throw NSError(domain: "stall-watchdog", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "no stall sample was saved: \(events)"])
        }
        // Файл появляется в списке раньше, чем `sample` допишет его до конца:
        // на нагруженной машине тест изредка читал его пустым.
        var text = ""
        let textDeadline = Date().addingTimeInterval(10)
        repeat {
            // Без строгого UTF-8: один «не тот» байт в пути образа превратил
            // бы весь снимок в пустую строку.
            text = String(decoding: (try? Data(contentsOf: file)) ?? Data(), as: UTF8.self)
            if text.contains("com.apple.main-thread") { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        } while Date() < textDeadline
        try expect(text.contains("com.apple.main-thread"), equals: true,
                   "the sample must show the main thread; \(text.count) chars, starts with: \(text.prefix(400))")
        try expect(text.contains("sleep"), equals: true,
                   "the sample must show where the main thread was blocked")

        try expect(agentShouldRestartForBuildOnDisk(running: "31", onDisk: "32"), equals: true,
                   "a newer build on disk restarts the service")
        try expect(agentShouldRestartForBuildOnDisk(running: "31", onDisk: "31"), equals: false,
                   "the same build does not")
        try expect(agentShouldRestartForBuildOnDisk(running: "31", onDisk: nil), equals: false,
                   "an unreadable Info.plist (copy in progress) does not")
        try expect(AudioRouteLog.transportName(kAudioDeviceTransportTypeBluetooth), equals: "Bluetooth",
                   "transport names")
        try expect(AudioRouteLog.snapshot().hasPrefix("input "), equals: true, "route snapshot")
    }
}
#endif
