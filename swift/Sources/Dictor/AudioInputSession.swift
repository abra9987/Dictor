import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

// MARK: - Способы открыть микрофон
//
// Их два, и оба живут вне главного потока (см. `AudioInputOpener`).
//
// Движок (`AVAudioEngine`) — путь для системного входа. С чужим входом он
// ненадёжен: у Рустама выбран микрофон MacBook, а при наушниках система
// держит входом их. Движок сначала открывает вход по умолчанию, потом его
// приходится переключать, и это кончалось отказом -10868, ответом 'nope', а
// после 'nope' — вечным циклом внутри `inputNode` (`_GetHWFormat` →
// `GetSubDevices`), пока наушники не отключат: от 7 секунд до 41 минуты
// (отчёты №5 и №6, macOS 26.3 и 27.2). Новый экземпляр движка не помогал.
//
// Прямой захват (`AudioQueue`) открывает ровно одно устройство по UID и
// только на вход: ни входа по умолчанию, ни устройства вывода он не
// касается, переключать нечего.

/// Куда сеанс отдаёт звук. Вызывается с его собственного потока.
struct AudioInputHandlers: Sendable {
    /// Предполагаемый формат — до первого буфера.
    let format: @Sendable (AVAudioFormat) -> Void
    let buffer: @Sendable (AVAudioPCMBuffer) -> Void
    let routeChanged: @Sendable () -> Void

    static let ignoring = AudioInputHandlers(format: { _ in }, buffer: { _ in }, routeChanged: {})
}

/// Один открытый вход. `open` и `close` могут блокировать сколько угодно:
/// с главного потока их не зовут.
protocol AudioInputSession: AnyObject, Sendable {
    func open(_ handlers: AudioInputHandlers) throws
    func close()
}

// MARK: - Движок

final class EngineInputSession: AudioInputSession, @unchecked Sendable {
    private var engine: AVAudioEngine?
    private var input: AVAudioInputNode?
    private var observer: NSObjectProtocol?

    func open(_ handlers: AudioInputHandlers) throws {
        do {
            try withObjCExceptionsAsErrors {
                let engine = AVAudioEngine()
                self.engine = engine
                let input = engine.inputNode
                // Only the opening guess at what the tap will deliver: the
                // node may still report the rate of another device.
                let guess = input.outputFormat(forBus: 0)
                guard audioFormatIsUsable(guess) else {
                    throw audioInputFormatUnusableError(guess)
                }
                handlers.format(guess)
                // format: nil, deliberately. An explicit format that differs
                // from the bus's own raises rather than returns an error, and
                // nil means "whatever this bus actually produces".
                input.installTap(onBus: 0, bufferSize: 512, format: nil) { buffer, _ in
                    handlers.buffer(buffer)
                }
                self.input = input
                try engine.start()
                // Now that the engine is running the node reports the truth.
                let settled = input.outputFormat(forBus: 0)
                if audioFormatIsUsable(settled), !audioFormatsInterchangeable(settled, guess) {
                    log("AudioCapture: input settled at \(settled.sampleRate) Hz \(settled.channelCount)ch after start")
                    handlers.format(settled)
                }
            }
        } catch {
            close()
            throw error
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in
            handlers.routeChanged()
        }
    }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        do {
            try withObjCExceptionsAsErrors {
                // Узел берётся сохранённый: `engine.inputNode` — тот самый
                // вызов, который зависает.
                input?.removeTap(onBus: 0)
                engine?.stop()
                engine?.reset()
            }
        } catch {
            log("AudioCapture: engine close failed: \(singleLineLogDetail(audioStartupErrorDescription(error)))")
        }
        input = nil
        engine = nil
    }
}

// MARK: - Прямой захват

final class DirectInputSession: AudioInputSession, @unchecked Sendable {
    private static let bufferSeconds = 0.02
    private static let bufferCount = 8
    /// Сразу после смены устройства CoreAudio просит подождать и повторить.
    private static let startAttempts = 4

    private let device: AudioInputDevice
    private let callbackQueue = DispatchQueue(label: "Dictor direct audio input",
                                              qos: .userInteractive)
    private var queue: AudioQueueRef?
    private var aliveListener: AudioObjectPropertyListenerBlock?
    private var aliveAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsAlive,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    init(device: AudioInputDevice) {
        self.device = device
    }

    func open(_ handlers: AudioInputHandlers) throws {
        do {
            try openQueue(handlers)
        } catch {
            close()
            throw error
        }
    }

    private func openQueue(_ handlers: AudioInputHandlers) throws {
        let (sampleRate, channels) = try deviceFormat()
        guard let bufferFormat = directInputBufferFormat(sampleRate: sampleRate, channels: channels) else {
            throw Self.error("buffer format \(sampleRate) Hz \(channels) ch", kAudioQueueErr_InvalidDevice)
        }
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)

        var created: AudioQueueRef?
        try Self.check("create", AudioQueueNewInputWithDispatchQueue(
            &created, &description, 0, callbackQueue) { queue, buffer, _, _, _ in
                if let pcm = directInputPCMBuffer(data: buffer.pointee.mAudioData,
                                                  byteCount: Int(buffer.pointee.mAudioDataByteSize),
                                                  format: bufferFormat) {
                    handlers.buffer(pcm)
                }
                // При остановке очередь отвечает отказом — так и задумано.
                AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            })
        guard let queue = created else { throw Self.error("create", kAudioQueueErr_InvalidDevice) }
        self.queue = queue

        var uid = device.uid as CFString
        try Self.check("select device", withUnsafePointer(to: &uid) {
            AudioQueueSetProperty(queue, kAudioQueueProperty_CurrentDevice, $0,
                                  UInt32(MemoryLayout<CFString>.size))
        })
        handlers.format(bufferFormat)

        let byteCount = UInt32(sampleRate * Self.bufferSeconds) * 4 * channels
        for _ in 0..<Self.bufferCount {
            var buffer: AudioQueueBufferRef?
            try Self.check("allocate buffer", AudioQueueAllocateBuffer(queue, byteCount, &buffer))
            guard let buffer else { throw Self.error("allocate buffer", kAudioQueueErr_InvalidBuffer) }
            try Self.check("enqueue buffer", AudioQueueEnqueueBuffer(queue, buffer, 0, nil))
        }

        for attempt in 1...Self.startAttempts {
            let status = AudioQueueStart(queue, nil)
            if status == noErr { break }
            guard status == kAudioQueueErr_CannotStartYet, attempt < Self.startAttempts else {
                throw Self.error("start", status)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        // Устройство пропало — сообщить сразу, а не ждать, пока тишину
        // заметит страж.
        let listener: AudioObjectPropertyListenerBlock = { _, _ in handlers.routeChanged() }
        if AudioObjectAddPropertyListenerBlock(device.id, &aliveAddress, callbackQueue, listener) == noErr {
            aliveListener = listener
        }
    }

    func close() {
        if let aliveListener {
            AudioObjectRemovePropertyListenerBlock(device.id, &aliveAddress, callbackQueue, aliveListener)
        }
        aliveListener = nil
        if let queue {
            AudioQueueStop(queue, true)
            AudioQueueDispose(queue, true)
        }
        queue = nil
    }

    private func deviceFormat() throws -> (sampleRate: Double, channels: UInt32) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var sampleRate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        try Self.check("read sample rate",
                       AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &sampleRate))
        let channels = audioDeviceInputChannelCount(device.id)
        guard sampleRate > 0, channels > 0 else {
            throw Self.error("device reports \(sampleRate) Hz \(channels) ch", kAudioQueueErr_InvalidDevice)
        }
        return (sampleRate, UInt32(channels))
    }

    private static func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw error(step, status) }
    }

    private static func error(_ step: String, _ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "Direct CoreAudio input: \(step) failed (\(formattedOSStatus(status)))",
        ])
    }
}

/// Формат, в котором прямой захват отдаёт буферы: как у движка — Float32 по
/// каналам. Больше двух каналов AVFoundation принимает только с раскладкой.
func directInputBufferFormat(sampleRate: Double, channels: UInt32) -> AVAudioFormat? {
    guard sampleRate > 0, channels > 0 else { return nil }
    if channels <= 2 {
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                             channels: channels, interleaved: false)
    }
    guard let layout = AVAudioChannelLayout(
        layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels) else { return nil }
    return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                         interleaved: false, channelLayout: layout)
}

/// Чередующиеся отсчёты очереди → буфер с раздельными каналами.
func directInputPCMBuffer(data: UnsafeRawPointer, byteCount: Int,
                          format: AVAudioFormat) -> AVAudioPCMBuffer? {
    let channels = Int(format.channelCount)
    guard channels > 0 else { return nil }
    let frames = byteCount / (MemoryLayout<Float>.size * channels)
    guard frames > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
          let output = buffer.floatChannelData else { return nil }
    let source = data.assumingMemoryBound(to: Float.self)
    if channels == 1 {
        output[0].update(from: source, count: frames)
    } else {
        for channel in 0..<channels {
            let target = output[channel]
            for frame in 0..<frames {
                target[frame] = source[frame * channels + channel]
            }
        }
    }
    buffer.frameLength = AVAudioFrameCount(frames)
    return buffer
}
