import AudioToolbox
import CoreAudio
import Foundation

// MARK: - Журнал смены аудиоустройств
//
// Все сбои из отчёта Рустама шли в первые секунды после подключения
// наушников, но в логе не было, когда именно macOS сменила вход и выход и с
// каким форматом. Здесь каждая смена входа по умолчанию, выхода по
// умолчанию и списка устройств пишется строкой: имя, подключение, частота,
// каналы. Слушатель живёт на своей очереди, а не на главной, — смена
// устройства попадает в лог, даже если главный поток в этот момент завис.

final class AudioRouteLog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Dictor audio route log")
    private static let snapshotQueue = DispatchQueue(label: "Dictor audio route snapshot",
                                                     qos: .utility)

    /// Строка журнала со снимком маршрута — не с вызывающего потока: при
    /// переключении Bluetooth вопросы к CoreAudio блокируют на секунды.
    static func logSnapshot(_ prefix: String) {
        snapshotQueue.async { log("\(prefix); \(snapshot())") }
    }
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    /// Система сменила вход по умолчанию. Зовётся с очереди журнала.
    var onDefaultInputChange: (@Sendable () -> Void)?

    func start() {
        queue.sync {
            guard listeners.isEmpty else { return }
            let selectors: [(AudioObjectPropertySelector, String)] = [
                (kAudioHardwarePropertyDefaultInputDevice, "default input"),
                (kAudioHardwarePropertyDefaultOutputDevice, "default output"),
                (kAudioHardwarePropertyDevices, "device list"),
            ]
            let onDefaultInputChange = onDefaultInputChange
            for (selector, name) in selectors {
                var address = AudioObjectPropertyAddress(mSelector: selector,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
                let block: AudioObjectPropertyListenerBlock = { _, _ in
                    if selector == kAudioHardwarePropertyDefaultInputDevice { onDefaultInputChange?() }
                    if selector == kAudioHardwarePropertyDevices { SystemAudio.unmuteReturnedOutputs() }
                    // Снимок — на другой очереди. При переключении Bluetooth
                    // он идёт секунды, и смена входа, пришедшая за сменой
                    // списка устройств, всё это время ждала бы его, а страж
                    // записи о ней не знал.
                    AudioRouteLog.logSnapshot("audio route: \(name) changed")
                }
                let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                                 &address, queue, block)
                if status == noErr {
                    listeners.append((address, block))
                } else {
                    log("audio route: listener for \(name) failed (OSStatus \(status))")
                }
            }
            log("audio route: at start; \(AudioRouteLog.snapshot())")
        }
    }

    func stop() {
        queue.sync {
            for (address, block) in listeners {
                var address = address
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                       &address, queue, block)
            }
            listeners = []
        }
    }

    /// «input MacBook Pro Microphone (built-in, 48000 Hz, 1 ch); output …; 3 device(s)»
    static func snapshot() -> String {
        let input = describe(defaultDevice(kAudioHardwarePropertyDefaultInputDevice),
                             scope: kAudioDevicePropertyScopeInput)
        let output = describe(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
                              scope: kAudioDevicePropertyScopeOutput)
        return "input \(input); output \(output); \(deviceCount()) device(s)"
    }

    static func describe(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> String {
        guard device != 0 else { return "none" }
        let name = audioObjectStringProperty(device, selector: kAudioObjectPropertyName) ?? "device \(device)"
        var parts = [transportName(uint32Property(device, kAudioDevicePropertyTransportType) ?? 0)]
        if let rate = sampleRate(device) {
            parts.append("\(Int(rate)) Hz")
        }
        parts.append("\(channelCount(device, scope: scope)) ch")
        return "\(name) (\(parts.joined(separator: ", ")))"
    }

    static func transportName(_ raw: UInt32) -> String {
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn: return "built-in"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeBluetooth: return "Bluetooth"
        case kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth LE"
        case kAudioDeviceTransportTypeAggregate: return "aggregate"
        case kAudioDeviceTransportTypeVirtual: return "virtual"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeContinuityCaptureWired,
             kAudioDeviceTransportTypeContinuityCaptureWireless: return "Continuity"
        case 0: return "unknown"
        default:
            // Код четырьмя буквами, как его показывает CoreAudio.
            let bytes = [24, 16, 8, 0].map { UInt8((raw >> $0) & 0xFF) }
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? "type \(raw)" : "'\(text)'"
        }
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID {
        uint32Property(AudioObjectID(kAudioObjectSystemObject), selector) ?? 0
    }

    private static func uint32Property(_ object: AudioObjectID,
                                       _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func sampleRate(_ device: AudioDeviceID) -> Float64? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func channelCount(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, list) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func deviceCount() -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioDeviceID>.size
    }
}
