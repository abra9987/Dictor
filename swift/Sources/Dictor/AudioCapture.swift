import AppKit
import AVFoundation
import AudioToolbox
import Foundation
import DictorObjCSupport

// MARK: - Audio capture
//
// Takes buffers from an open input (`AudioInputSession`), downmixes to
// mono / 16 kHz / Float32 if needed, appends to a buffer while recording.
// Opening and closing the input lives in `AudioInputOpener`: those calls
// may never return, so they do not run on the main thread.
//
// Deliberately NOT @MainActor. AVAudioEngine's installTap delivers
// callbacks on an audio worker thread. Under Swift 6 strict
// concurrency, calling a @MainActor method from that thread triggers
// dispatch_assert_queue_fail (SIGTRAP) and kills the process. We
// instead guard mutable state with NSLock and let the tap callback
// run wherever AVFoundation calls it.
//
// Locking discipline: `lock` protects ALL mutable state shared with
// the render thread — `samples`, `_isRunning`, `latestLevel`,
// `latestLevelSequence`, `recordingGeneration`, the engine-open flag,
// AND the converter set (`converter`, `converterInputFormat`,
// `tapInputFormat`, `manuallyMixInputToMono`). The set is normally
// written while an input opens or closes and read in
// handleTap on AVFoundation's render thread; removeTap(onBus:) does
// NOT wait for in-flight tap callbacks, so an unlocked read could
// race stopEngine nil-ing the converter (an unsynchronised ARC
// pointer read — potential use-after-free). handleTap snapshots the
// set once, inside the same lock acquisition that reads
// `_isRunning`, and works off the snapshots; a straggler callback
// then keeps the old converter alive through its own strong
// reference, which is safe. The one case where the render thread
// *writes* the set is a buffer arriving in a format the converter
// was not built for — configureConverter(onlyWhileRunning: true)
// re-checks the running flag under the lock before publishing.
// `activeToken` is under the lock too: an input that was given up on may
// come back to life later, and its buffers must not enter the recording.
// `input`, `inputFallbackDeviceName` and `onConfigurationChange` are
// main-thread-only.

/// Runs `body`, reporting an Objective-C exception raised inside it as
/// a thrown Swift error. AVFoundation still raises for invalid audio
/// formats, and an uncaught raise on a worker thread does not crash —
/// AppKit swallows it and suspends the thread, which is how audio
/// startup once hung forever on "Starting audio input…" with nothing
/// in the log to show for it.
func withObjCExceptionsAsErrors(_ body: () throws -> Void) throws {
    var thrown: Error?
    try DictorExceptionTrap.perform {
        do {
            try body()
        } catch {
            thrown = error
        }
    }
    if let thrown { throw thrown }
}

/// A format CoreAudio can actually be asked to deliver. Zero on either
/// field means the device is busy elsewhere or has just gone away, and
/// every downstream call would raise rather than fail politely.
func audioFormatIsUsable(_ format: AVAudioFormat) -> Bool {
    format.sampleRate > 0 && format.channelCount > 0
}

/// Whether a converter built for `rhs` can be fed buffers of `lhs`.
/// Only the two properties the conversion maths depends on matter;
/// AVAudioEngine node taps always hand over non-interleaved Float32.
func audioFormatsInterchangeable(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat?) -> Bool {
    guard let rhs else { return false }
    return abs(lhs.sampleRate - rhs.sampleRate) < 0.5
        && lhs.channelCount == rhs.channelCount
}

func audioInputFormatUnusableError(_ format: AVAudioFormat) -> NSError {
    NSError(domain: "Dictor", code: -2, userInfo: [
        NSLocalizedDescriptionKey: """
        The microphone reported an unusable format (\(format.sampleRate) Hz, \
        \(format.channelCount) ch). CoreAudio reports this when the input device \
        is held by another app or has just been disconnected.
        """,
    ])
}

struct CapturedAudioSegments {
    let segments: [[Float]]
    let sampleCount: Int

    func flattened(maximumSamples: Int = .max) -> [Float] {
        let count = min(sampleCount, maximumSamples)
        guard count > 0 else { return [] }
        var out: [Float] = []
        out.reserveCapacity(count)
        // Граница окна обычно внутри буфера. Срезаем лишнее при сборке,
        // иначе ради части первого буфера копируется всё окно ещё раз.
        var skip = sampleCount - count
        for segment in segments {
            if skip == 0 {
                out.append(contentsOf: segment)
            } else {
                let dropped = min(skip, segment.count)
                out.append(contentsOf: segment.dropFirst(dropped))
                skip -= dropped
            }
        }
        return out
    }
}

struct CapturedRecording {
    let samples: [Float]
    let recoveryURL: URL?
    let detachSeconds: TimeInterval
    let journalFlushSeconds: TimeInterval
    let flattenSeconds: TimeInterval
}

struct AudioSampleAccumulator {
    private var segments: [[Float]] = []
    private(set) var sampleCount = 0

    mutating func append(_ segment: [Float]) {
        guard !segment.isEmpty else { return }
        segments.append(segment)
        sampleCount += segment.count
    }

    mutating func removeAll(keepingCapacity: Bool) {
        segments.removeAll(keepingCapacity: keepingCapacity)
        sampleCount = 0
    }

    /// Хвост записи без опустошения — для черновика живого текста. Берутся
    /// только последние куски (ссылки, copy-on-write): у 20-минутной записи
    /// иначе каждый проход копировал бы 77 МБ.
    func tail(minimumSamples: Int) -> CapturedAudioSegments {
        if sampleCount <= minimumSamples {
            return CapturedAudioSegments(segments: segments, sampleCount: sampleCount)
        }
        // Этот обход держит замок микрофона. Фильтр `where` проверял бы
        // и все предыдущие буферы после того, как окно уже набрано.
        var start = segments.endIndex
        var count = 0
        while start > 0, count < minimumSamples {
            start -= 1
            count += segments[start].count
        }
        return CapturedAudioSegments(segments: Array(segments[start...]), sampleCount: count)
    }

    func segments(after offset: Int, limit: Int) -> [[Float]]? {
        guard sampleCount <= limit, offset <= segments.count else { return nil }
        return Array(segments.dropFirst(offset))
    }

    mutating func drain() -> CapturedAudioSegments {
        let captured = CapturedAudioSegments(segments: segments,
                                             sampleCount: sampleCount)
        segments.removeAll(keepingCapacity: true)
        sampleCount = 0
        return captured
    }
}

/// What handleTap needs to convert a buffer, kept together so a
/// rebuild can hand all three back at once.
struct ConverterSetup {
    let converter: AVAudioConverter?
    let monoFormat: AVAudioFormat?
    let mixToMono: Bool
}

final class AudioCapture: @unchecked Sendable {
    /// Поле объекта, а не `static`: в SDK macOS 15 `AVAudioFormat` ещё не
    /// Sendable, и общую константу компилятор Xcode 16 не принимает.
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: SAMPLE_RATE,
                                             channels: 1,
                                             interleaved: false)!

    private let opener: AudioInputOpener
    /// Открытый сейчас вход. Только главный поток.
    private var input: OpenedAudioInput?
    /// Чьи буферы идут в запись. Под `lock`.
    private var activeToken: UInt64 = 0
    private var lastToken: UInt64 = 0
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    /// The raw format the tap was last configured for, before any mono
    /// mixing. Compared against every incoming buffer so a device that
    /// changes rate under us is noticed instead of silently resampled
    /// by the wrong ratio.
    private var tapInputFormat: AVAudioFormat?
    private var manuallyMixInputToMono = false
    private let lock = NSLock()
    var samples = AudioSampleAccumulator()
    private var _isRunning = false
    private var latestLevel: Float = 0
    private var latestLevelSequence: UInt64 = 0
    private var recordingGeneration: UInt64 = 0
    private var recoveryJournal: PendingDictationJournal?
    private var engineStarted = false
    /// Выбранный микрофон существует, но не открылся, и захват идёт с
    /// системного входа. Имя устройства — для интерфейса: галочка в меню без этой
    /// строки утверждала бы, что запись идёт с выбранного. nil — захват на
    /// том входе, который просили (или предпочтения нет). Main-thread only,
    /// like the rest of startEngine.
    private(set) var inputFallbackDeviceName: String?

    var onConfigurationChange: (@Sendable () -> Void)?

    init(opener: AudioInputOpener = AudioInputOpener()) {
        self.opener = opener
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isRunning
    }

    var isEngineStarted: Bool {
        lock.lock(); defer { lock.unlock() }
        return engineStarted
    }

    /// Сколько каналов отдаёт микрофон. Встроенный микрофон MacBook иногда
    /// приходит тремя каналами вместо одного, и распознавание в эти сессии
    /// ошибается чаще; сохранённые для диагностики записи помечаются этим.
    var inputChannelCount: Int? {
        lock.lock(); defer { lock.unlock() }
        return tapInputFormat.map { Int($0.channelCount) }
    }

    /// Открывает вход и ждёт его ограниченное время: CoreAudio может не
    /// ответить вовсе, и главный поток не должен стоять вместе с ним.
    func startEngine(inputDevicePreference: String = "",
                     recordingImmediately: Bool = false,
                     recoveryJournal: PendingDictationJournal? = nil,
                     preservingRecording: Bool = false,
                     avoidEngine: Bool = false,
                     staying: AudioInputDevice? = nil) throws {
        if isEngineStarted {
            if recordingImmediately {
                beginRecording(recoveryJournal: recoveryJournal)
            }
            return
        }
        // Каждое открытие начинается с чистого листа: прежний отказ не должен
        // пережить успешное открытие или смену настройки.
        inputFallbackDeviceName = nil
        // Запись открывается раньше входа, чтобы не потерять первые буферы.
        if recordingImmediately {
            beginRecording(recoveryJournal: recoveryJournal)
        }
        do {
            let opened = try opener.open(preference: inputDevicePreference, avoidEngine: avoidEngine,
                                         midRecording: preservingRecording, staying: staying) {
                [weak self] in self?.makeInputHandlers() ?? (0, .ignoring)
            }
            input = opened
            inputFallbackDeviceName = opened.fallbackDeviceName
            lock.lock()
            activeToken = opened.token
            engineStarted = true
            lock.unlock()
        } catch {
            if !preservingRecording { clearStoppedCaptureState() }
            throw error
        }
    }

    /// Приёмник для новой попытки открытия. С этого мига в запись идут
    /// буферы только от неё.
    private func makeInputHandlers() -> (token: UInt64, handlers: AudioInputHandlers) {
        lock.lock()
        lastToken &+= 1
        let token = lastToken
        activeToken = token
        lock.unlock()
        return (token, AudioInputHandlers(
            format: { [weak self] format in
                guard let self else { return }
                let setup = configureConverter(rawInputFormat: format, token: token)
                let mix = setup.mixToMono ? " via manual mono mix" : ""
                log("AudioCapture: input \(format.sampleRate) Hz \(format.channelCount)ch\(mix) → \(SAMPLE_RATE) Hz mono")
            },
            buffer: { [weak self] buffer in
                self?.handleTap(buffer: buffer, token: token)
            },
            routeChanged: { [weak self] in
                // `onConfigurationChange` снимает владелец на главном потоке.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.input?.token == token else { return }
                    self.onConfigurationChange?()
                }
            }))
    }

    /// Builds the converter trio for `rawInputFormat` and publishes it
    /// under the lock — handleTap reads these on the render thread (see
    /// the locking-discipline note on the class comment).
    @discardableResult
    private func configureConverter(rawInputFormat: AVAudioFormat,
                                    token: UInt64,
                                    onlyWhileRunning: Bool = false) -> ConverterSetup {
        let sourceFormat = converterSourceFormat(for: rawInputFormat)
        let mixToMono = rawInputFormat.channelCount > 1 && sourceFormat.channelCount == 1
        let newConverter = AVAudioConverter(from: sourceFormat, to: targetFormat)
        lock.lock()
        // Re-checked under the lock for the render-thread caller: it
        // decided to rebuild from a snapshot that a concurrent stop may
        // have invalidated since, and publishing then would leave a live
        // converter sitting behind state that stop had just cleared. The
        // returned setup is still handed back either way — the buffer in
        // flight belongs to the recording that was running when the
        // snapshot was taken, and the generation token drops it later if
        // that recording is already over.
        if token == activeToken, !onlyWhileRunning || _isRunning {
            tapInputFormat = rawInputFormat
            converterInputFormat = sourceFormat
            manuallyMixInputToMono = mixToMono
            converter = newConverter
        }
        lock.unlock()
        return ConverterSetup(converter: newConverter,
                              monoFormat: sourceFormat,
                              mixToMono: mixToMono)
    }

    func startRecording(inputDevicePreference: String = "",
                                    recoveryJournal: PendingDictationJournal? = nil) throws {
        if isEngineStarted {
            beginRecording(recoveryJournal: recoveryJournal)
            return
        }
        try startEngine(inputDevicePreference: inputDevicePreference,
                        recordingImmediately: true,
                        recoveryJournal: recoveryJournal)
    }

    func stopEngine() {
        clearStoppedCaptureState()
        closeInput()
    }

    private func closeInput() {
        guard let input else { return }
        self.input = nil
        opener.close(input.session)
    }

    private func clearStoppedCaptureState() {
        lock.lock()
        _isRunning = false
        latestLevel = 0
        latestLevelSequence &+= 1
        recordingGeneration &+= 1
        samples.removeAll(keepingCapacity: true)
        let recoveryJournal = self.recoveryJournal
        self.recoveryJournal = nil
        engineStarted = false
        activeToken = 0
        // Clear the converter trio under the same lock the render
        // thread snapshots them with — closing the input does not wait
        // for an in-flight callback. A callback that already took
        // its snapshot keeps the old converter alive through its own
        // strong reference, which is safe.
        converter = nil
        converterInputFormat = nil
        tapInputFormat = nil
        manuallyMixInputToMono = false
        lock.unlock()
        recoveryJournal?.finish()
    }

    fileprivate func beginRecording(recoveryJournal: PendingDictationJournal? = nil) {
        lock.lock()
        let previousJournal = self.recoveryJournal
        recordingGeneration &+= 1
        samples.removeAll(keepingCapacity: true)
        latestLevel = 0
        latestLevelSequence &+= 1
        _isRunning = true
        self.recoveryJournal = recoveryJournal
        lock.unlock()
        previousJournal?.finish()
    }

    /// Stops recording, flushes its crash-recovery journal, and returns the captured samples.
    func endRecording() -> CapturedRecording {
        let startedAt = ProcessInfo.processInfo.systemUptime
        lock.lock()
        _isRunning = false
        latestLevel = 0
        latestLevelSequence &+= 1
        recordingGeneration &+= 1
        let captured = samples.drain()
        let recoveryJournal = self.recoveryJournal
        self.recoveryJournal = nil
        lock.unlock()
        let detachedAt = ProcessInfo.processInfo.systemUptime
        recoveryJournal?.finish()
        let journalFlushedAt = ProcessInfo.processInfo.systemUptime
        let flattened = captured.flattened()
        let flattenedAt = ProcessInfo.processInfo.systemUptime
        return CapturedRecording(
            samples: flattened,
            recoveryURL: recoveryJournal?.url,
            detachSeconds: detachedAt - startedAt,
            journalFlushSeconds: journalFlushedAt - detachedAt,
            flattenSeconds: flattenedAt - journalFlushedAt
        )
    }

    /// Последние `maxSeconds` записи, не останавливая её. Под замком только
    /// копия списка кусков: тот же замок берёт аудиопоток на каждом колбэке.
    func recordingSnapshot(maxSeconds: Double) -> [Float] {
        let limit = Int(maxSeconds * Double(SAMPLE_RATE))
        lock.lock()
        let captured = _isRunning ? samples.tail(minimumSamples: limit) : nil
        lock.unlock()
        return captured?.flattened(maximumSamples: limit) ?? []
    }

    /// Под замком копируем только ссылки на новые буферы, чтобы не задерживать микрофон.
    func recordingSegments(after offset: Int, limit: Int) -> [[Float]]? {
        lock.lock()
        defer { lock.unlock() }
        return samples.segments(after: offset, limit: limit)
    }

    /// Сколько отсчётов набрала текущая запись; 0 вне записи.
    var capturedSampleCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _isRunning ? samples.sampleCount : 0
    }

    /// Свежий движок посреди записи, когда прежний замолчал: собранный звук
    /// и журнал восстановления остаются, новые буферы дописываются к ним.
    /// Не поднялся — запись всё равно открыта, страж попробует ещё раз.
    func restartEngineKeepingRecording(inputDevicePreference: String) throws {
        // Замолчавший движок второй раз не зовут: он мог «запуститься» и не
        // отдавать звука. Прямой захват от него не зависит.
        let engineWentSilent = input?.route == .engine
        let staying = engineWentSilent ? input?.device : nil
        lock.lock()
        engineStarted = false
        activeToken = 0
        converter = nil
        converterInputFormat = nil
        tapInputFormat = nil
        manuallyMixInputToMono = false
        lock.unlock()
        closeInput()
        try startEngine(inputDevicePreference: inputDevicePreference,
                        preservingRecording: true,
                        avoidEngine: engineWentSilent,
                        staying: staying)
    }

    /// Есть вход, который опоздал к прошлой записи или ещё открывается для неё.
    var hasUnclaimedInput: Bool { opener.hasUnclaimedInput }

    /// Не в `stopEngine`: его зовёт и само нажатие, а опоздавший вход после
    /// этого законно забирает страж.
    func discardLateInput() { opener.discardLateInput() }

    /// Вход открылся посреди записи уже после предела ожидания, и звук с него
    /// пишется. Забираем его себе: иначе через `lateInputLifetime` его закроют
    /// как ненужный посреди фразы. false — забирать пока нечего; звук может
    /// прийти раньше, чем вход отложен, поэтому страж спросит ещё раз.
    @discardableResult
    func adoptLateInput() -> Bool {
        lock.lock()
        let token = activeToken
        let isOpen = engineStarted
        lock.unlock()
        guard !isOpen, token != 0, let late = opener.takeLateInput(token: token)?.input else { return false }
        log("AudioCapture: keeping the input that opened late (\(late.route.label))")
        input = late
        inputFallbackDeviceName = late.fallbackDeviceName
        lock.lock()
        engineStarted = true
        lock.unlock()
        return true
    }

    func latestRecordingLevelSnapshot() -> (level: Float, sequence: UInt64) {
        lock.lock(); defer { lock.unlock() }
        return _isRunning
            ? (latestLevel, latestLevelSequence)
            : (0, latestLevelSequence)
    }

    private func handleTap(buffer: AVAudioPCMBuffer, token: UInt64) {
        let target = targetFormat
        // Snapshot the running flag AND the converter trio in one
        // lock acquisition; bail fast if we're not recording so we
        // don't pay conversion cost for nothing. Working off the
        // snapshots keeps this callback consistent even if
        // stopEngine() clears the fields mid-flight — removeTap does
        // not wait for us, and the local strong reference keeps the
        // converter alive for the rest of this call.
        lock.lock()
        let running = _isRunning && token == activeToken
        let generation = recordingGeneration
        var converter = self.converter
        var monoMixFormat = converterInputFormat
        var mixToMono = manuallyMixInputToMono
        let configuredFormat = tapInputFormat
        lock.unlock()
        guard running else { return }

        // The tap is installed with a nil format, so the engine picks
        // the bus's real one and it can differ from what the node
        // advertised before it was running. Rebuilding costs one
        // allocation on the first buffer of a recording; feeding the
        // old converter a rate it was not built for would resample by
        // the wrong ratio and pitch-shift the speech into gibberish.
        // Only while running — a straggler callback after a stop must
        // not resurrect the state that stop just cleared.
        if !audioFormatsInterchangeable(buffer.format, configuredFormat) {
            log("AudioCapture: tap delivering \(buffer.format.sampleRate) Hz \(buffer.format.channelCount)ch, rebuilding converter")
            let rebuilt = configureConverter(rawInputFormat: buffer.format,
                                             token: token,
                                             onlyWhileRunning: true)
            converter = rebuilt.converter
            monoMixFormat = rebuilt.monoFormat
            mixToMono = rebuilt.mixToMono
        }
        guard let converter else { return }

        let converterInput = preparedConverterInputBuffer(from: buffer,
                                                          mixToMono: mixToMono,
                                                          monoFormat: monoMixFormat) ?? buffer
        let ratio = target.sampleRate / converterInput.format.sampleRate
        let outCap = AVAudioFrameCount(Double(converterInput.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCap) else { return }

        // .noDataNow vs .endOfStream: this is reusing the same
        // AVAudioConverter across every tap callback (~50 Hz). If we
        // signal .endOfStream after the buffer, the converter goes
        // into a terminal state and produces 0 samples on every
        // subsequent call — exactly the "first capture was 0.10s,
        // every press after that was 0.00s" bug we saw before this
        // fix. .noDataNow means "I'm out of input *for this call*,
        // but the stream continues" and leaves the converter usable.
        let inputProvider = AudioConverterInputProvider(buffer: converterInput)
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            inputProvider.provide(outStatus: outStatus)
        }
        if status == .error {
            log("AudioCapture: convert error: \(error?.localizedDescription ?? "?")")
            return
        }
        guard let ch = out.floatChannelData?[0] else { return }
        let frameCount = Int(out.frameLength)
        var arr: [Float] = []
        arr.reserveCapacity(frameCount)
        var sumSquares: Double = 0
        var finiteSampleCount = 0
        for sample in UnsafeBufferPointer(start: ch, count: frameCount) {
            arr.append(sample)
            guard sample.isFinite else { continue }
            let clamped = max(-1, min(1, sample))
            sumSquares += Double(clamped * clamped)
            finiteSampleCount += 1
        }
        let level = normalizedAudioLevel(sumSquares: sumSquares,
                                         sampleCount: finiteSampleCount)
        // Re-check running under lock — endRecording() might have
        // fired during conversion, then a rapid next recording may
        // already have started. The generation token keeps straggler
        // frames out of the next clip.
        lock.lock()
        if _isRunning && recordingGeneration == generation && token == activeToken {
            samples.append(arr)
            recoveryJournal?.append(arr)
            latestLevel = level
            latestLevelSequence &+= 1
        }
        lock.unlock()
    }

    private func converterSourceFormat(for inputFormat: AVAudioFormat) -> AVAudioFormat {
        guard inputFormat.channelCount > 1,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: inputFormat.sampleRate,
                                             channels: 1,
                                             interleaved: false) else {
            return inputFormat
        }
        return monoFormat
    }

    /// `mixToMono` / `monoFormat` are the caller's lock-held
    /// snapshots of `manuallyMixInputToMono` / `converterInputFormat`
    /// — this runs on the render thread and must not read the shared
    /// fields directly (see the locking-discipline note on the class
    /// comment).
    private func preparedConverterInputBuffer(from buffer: AVAudioPCMBuffer,
                                              mixToMono: Bool,
                                              monoFormat: AVAudioFormat?) -> AVAudioPCMBuffer? {
        guard mixToMono else { return buffer }
        guard let monoFormat,
              let channels = buffer.floatChannelData else {
            return nil
        }

        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        guard channelCount > 1, frameCount > 0 else { return buffer }
        guard let out = AVAudioPCMBuffer(pcmFormat: monoFormat,
                                         frameCapacity: AVAudioFrameCount(frameCount)),
              let mono = out.floatChannelData?[0] else {
            return nil
        }

        let rms = channelRMSValues(channels: channels,
                                   channelCount: channelCount,
                                   frameCount: frameCount)
        writeMonoMix(channels: channels,
                     selectedChannels: selectedMonoMixChannelIndices(channelRMS: rms),
                     frameCount: frameCount,
                     to: mono)
        out.frameLength = AVAudioFrameCount(frameCount)
        return out
    }
}

final class AudioConverterInputProvider: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private let lock = NSLock()
    private var didProvideBuffer = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func provide(outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        lock.lock()
        defer { lock.unlock() }

        if didProvideBuffer {
            outStatus.pointee = .noDataNow
            return nil
        }

        didProvideBuffer = true
        outStatus.pointee = .haveData
        return buffer
    }
}
