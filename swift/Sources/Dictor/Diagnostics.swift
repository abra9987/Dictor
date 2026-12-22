import AppKit
import AVFoundation
import AudioToolbox
import Foundation
import CoreGraphics
import CryptoKit
import Darwin
import ApplicationServices
import FluidAudio
import IOKit
import QuartzCore
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Sounds
//
// Short system sounds: Tink on recording start, Pop after a
// successful paste, Basso when a dictation is dropped. Loaded from
// /System/Library/Sounds so we don't have to bundle audio resources.

@MainActor
enum Sounds {
    private static let start = systemSound("Tink", volume: 0.55)
    private static let done = systemSound("Pop", volume: 0.45)
    private static let error = systemSound("Basso", volume: 0.30)

    private static func systemSound(_ name: String, volume: Float) -> NSSound? {
        let path = "/System/Library/Sounds/\(name).aiff"
        guard let sound = NSSound(contentsOfFile: path, byReference: true) else { return nil }
        sound.volume = volume
        return sound
    }

    static func playStart() { start?.stop(); start?.play() }
    static func playDone()  { done?.stop();  done?.play() }
    static func playError() { error?.stop(); error?.play() }
}

// MARK: - Bundle version helpers

func currentBundleVersion() -> String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
}

func currentBundleBuild() -> String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
}

/// Ошибка для журнала и отчёта. Текст файловой ошибки несёт полный путь, а с
/// ним — имя учётной записи человека; для разбора хватает домена и кода.
func errorCodeForLog(_ error: Error) -> String {
    let nsError = error as NSError
    return "\(nsError.domain) \(nsError.code)"
}

struct AppMemoryUsage {
    let residentBytes: UInt64
    let physicalFootprintBytes: UInt64
}

func currentAppMemoryUsage() -> AppMemoryUsage? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            task_info(mach_task_self_,
                      task_flavor_t(TASK_VM_INFO),
                      rebound,
                      &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }
    return AppMemoryUsage(residentBytes: UInt64(info.resident_size),
                          physicalFootprintBytes: UInt64(info.phys_footprint))
}

struct ProcessResourceSample {
    let physicalFootprintBytes: UInt64
    /// Процессорное время, накопленное процессом с запуска. Само по
    /// себе бесполезно — смысл появляется в разнице двух замеров.
    let cpuSeconds: Double
}

/// Память и процессорное время чужого процесса того же пользователя.
/// Нужно потому, что окно и служба — разные процессы: вкладка
/// «Продвинутые» показывает нагрузку службы, а не свою собственную.
func processResourceSample(pid: Int32) -> ProcessResourceSample? {
    guard pid > 0 else { return nil }
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
            proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
        }
    }
    guard result == 0 else { return nil }
    return ProcessResourceSample(
        physicalFootprintBytes: info.ri_phys_footprint,
        cpuSeconds: Double(info.ri_user_time + info.ri_system_time) / 1_000_000_000
    )
}

/// Доля процессора между двумя замерами. nil, если интервал выродился
/// — делить на него нельзя, а показывать выдуманное число нечестно.
func cpuLoadPercent(from earlier: ProcessResourceSample,
                    to later: ProcessResourceSample,
                    elapsedSeconds: Double) -> Double? {
    guard elapsedSeconds > 0.05 else { return nil }
    let used = later.cpuSeconds - earlier.cpuSeconds
    guard used >= 0 else { return nil }
    return max(0, min(100, used / elapsedSeconds * 100))
}

func formattedByteCount(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
}

// MARK: - Diagnostics
//
// User-triggered local diagnostics for GitHub issue triage. Keep the
// report useful but metadata-only: no transcript text and no text
// correction contents.

struct DiagnosticsReportSnapshot {
    let generated: String
    let appVersion: String
    let appBuild: String
    let macOS: String
    let bundleID: String
    let bundlePath: String
    let installKind: String
    let status: String
    let startup: String
    let speechModelReady: Bool
    let coreRuntimeReady: Bool
    let readyForDictation: Bool
    let recordingActive: Bool
    let transcribing: Bool
    let memoryLines: [String]
    let permissionLines: [String]
    let settingLines: [String]
    let updateLines: [String]
    let microphoneLines: [String]
    let logPath: String
    let recentLogLines: [String]
    /// Имена отчётов о сбоях из ~/Library/Logs/DiagnosticReports — без
    /// содержимого. 2026-09-10: тринадцать отчётов лежали рядом с логом, по
    /// которому «служба не падала»; лог падение не видит, а имя файла с
    /// датой — видит.
    var crashReportLines: [String] = []
}

func diagnosticBulletLines(_ lines: [String], emptyText: String) -> String {
    guard !lines.isEmpty else { return "- \(emptyText)" }
    return lines.map { "- \($0)" }.joined(separator: "\n")
}

func diagnosticsReportText(from snapshot: DiagnosticsReportSnapshot) -> String {
    """
    Dictor diagnostics
    Generated: \(snapshot.generated)
    App version: \(snapshot.appVersion) (\(snapshot.appBuild))
    macOS: \(snapshot.macOS)
    Bundle ID: \(snapshot.bundleID)
    Bundle path: \(snapshot.bundlePath)
    Install kind: \(snapshot.installKind)

    Status:
    - Menu: \(snapshot.status)
    - Startup: \(snapshot.startup)
    - Speech model ready: \(snapshot.speechModelReady)
    - Core runtime ready: \(snapshot.coreRuntimeReady)
    - Ready for dictation: \(snapshot.readyForDictation)
    - Recording active: \(snapshot.recordingActive)
    - Transcribing: \(snapshot.transcribing)

    Memory:
    \(diagnosticBulletLines(snapshot.memoryLines, emptyText: "Unavailable"))

    Permissions:
    \(diagnosticBulletLines(snapshot.permissionLines, emptyText: "Unavailable"))

    Settings:
    \(diagnosticBulletLines(snapshot.settingLines, emptyText: "Unavailable"))

    Update:
    \(diagnosticBulletLines(snapshot.updateLines, emptyText: "Unavailable"))

    Microphone:
    \(diagnosticBulletLines(snapshot.microphoneLines, emptyText: "Unavailable"))

    Crash reports (~/Library/Logs/DiagnosticReports):
    \(diagnosticBulletLines(snapshot.crashReportLines, emptyText: "None found"))

    Recent log lines:
    \(diagnosticBulletLines(snapshot.recentLogLines, emptyText: "No recent log lines available"))

    Logs: \(snapshot.logPath)
    Privacy: transcript text and text-correction contents are not included.
    """
}

/// Хвост журнала для диагностики. Сразу после ротации (`rotateLogIfOversized`)
/// в свежем файле почти пусто, поэтому недостающее добирается из прошлого
/// файла `.1`: отчёт, отправленный через минуту после ротации, не должен
/// приходить без истории.
func recentDiagnosticLogLines(from url: URL = Logger.shared.fileURL,
                              maxBytes: Int = DIAGNOSTICS_LOG_MAX_BYTES,
                              maxLines: Int = DIAGNOSTICS_LOG_MAX_LINES) throws -> [String] {
    let current = try diagnosticLogLines(inSingleFile: url, maxBytes: maxBytes, maxLines: maxLines)
    guard current.count < maxLines else { return current }
    let previousURL = URL(fileURLWithPath: url.path + ".1")
    let previous = (try? diagnosticLogLines(inSingleFile: previousURL,
                                            maxBytes: maxBytes,
                                            maxLines: maxLines - current.count)) ?? []
    return previous + current
}

private func diagnosticLogLines(inSingleFile url: URL,
                                maxBytes: Int,
                                maxLines: Int) throws -> [String] {
    guard maxBytes > 0, maxLines > 0 else { return [] }

    let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else {
        if errno == ENOENT { return [] }
        throw currentPOSIXError()
    }
    defer { _ = Darwin.close(fd) }

    try validateSingleLinkRegularFileDescriptor(fd)

    var st = stat()
    guard Darwin.fstat(fd, &st) == 0 else { throw currentPOSIXError() }
    guard st.st_size > 0 else { return [] }

    let startOffset = max(Int64(0), Int64(st.st_size) - Int64(maxBytes))
    guard Darwin.lseek(fd, off_t(startOffset), SEEK_SET) >= 0 else {
        throw currentPOSIXError()
    }

    var data = Data()
    data.reserveCapacity(min(maxBytes, Int(st.st_size)))
    while data.count < maxBytes {
        let remaining = maxBytes - data.count
        var buffer = [UInt8](repeating: 0, count: min(8192, remaining))
        let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer in
            Darwin.read(fd, rawBuffer.baseAddress, rawBuffer.count)
        }
        if bytesRead < 0 {
            if errno == EINTR { continue }
            throw currentPOSIXError()
        }
        guard bytesRead > 0 else { break }
        data.append(buffer, count: bytesRead)
    }

    var text = String(decoding: data, as: UTF8.self)
    if startOffset > 0, let firstNewline = text.firstIndex(of: "\n") {
        text = String(text[text.index(after: firstNewline)...])
    }

    let sanitized = text
        .components(separatedBy: .newlines)
        .map(sanitizedDiagnosticLogLine)
        .filter { !$0.isEmpty }
    return Array(sanitized.suffix(maxLines))
}

func dictorDiagnosticReportsDirectory() -> URL {
    FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/DiagnosticReports", isDirectory: true)
}

/// Отчёты о сбоях Dictor, новые первыми. Имя файла несёт дату
/// (`Dictor-2026-09-10-231059.ips`), поэтому сортировка по имени — это
/// сортировка по времени.
func dictorCrashReportURLs(in directory: URL = dictorDiagnosticReportsDirectory()) -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return dictorCrashReportNames(among: names).map { directory.appendingPathComponent($0) }
}

func dictorCrashReportNames(among names: [String]) -> [String] {
    names
        .filter { $0.hasPrefix("Dictor-") && $0.hasSuffix(".ips") }
        .sorted(by: >)
}

func crashReportSummaryLines(fileNames: [String]) -> [String] {
    let sorted = dictorCrashReportNames(among: fileNames)
    guard let newest = sorted.first, let oldest = sorted.last else { return [] }
    var lines = ["Total: \(sorted.count)", "Newest: \(newest)"]
    if sorted.count > 1 {
        lines.append("Oldest: \(oldest)")
    }
    return lines
}

func sanitizedDiagnosticLogLine(_ line: String) -> String {
    var result = String()
    result.reserveCapacity(min(line.count, DIAGNOSTICS_LOG_MAX_LINE_CHARACTERS))
    for scalar in line.unicodeScalars {
        guard result.count < DIAGNOSTICS_LOG_MAX_LINE_CHARACTERS else { break }
        if scalar == "\t" || (scalar.value >= 0x20 && scalar.value != 0x7f) {
            result.unicodeScalars.append(scalar)
        } else {
            result.append(" ")
        }
    }
    return result.trimmingCharacters(in: .whitespaces)
}

func parseSemver(_ s: String) -> [Int] {
    // Strip leading whitespace + 'v', split on '.', take leading
    // digit run from each chunk. Tolerant by design; "" returns []
    // which compares less than any real version.
    let trimmed = s.trimmingCharacters(in: .whitespaces)
        .drop(while: { $0 == "v" || $0 == "V" })
    return trimmed.split(separator: ".").map { chunk in
        var n = 0
        var seen = false
        for c in chunk {
            guard let d = c.wholeNumberValue else { break }
            let multiplied = n.multipliedReportingOverflow(by: 10)
            if multiplied.overflow { return Int.max }
            let added = multiplied.partialValue.addingReportingOverflow(d)
            if added.overflow { return Int.max }
            n = added.partialValue
            seen = true
        }
        return seen ? n : 0
    }
}

func isNewer(_ candidate: String, than current: String) -> Bool {
    let a = parseSemver(candidate)
    let b = parseSemver(current)
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0
        let y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return false
}

// MARK: - TCC recovery
//
// macOS's TCC database occasionally ends up with a DENIED entry
// for our bundle id that the user can't easily clear (typical
// trigger: an upgrade that changes the signed binary while a
// previous denial is still cached). On a fresh launch after an
// upgrade (CFBundleShortVersionString differs from
// settings.lastSeenVersion), we proactively `tccutil reset` any
// DENIED entry for `com.raul.dictor`. GRANTED entries stay
// intact — we never reset away permissions the user gave us.
//
// The companion to this is the click-twice-to-reset retry in the
// permission rows: if the user clicks a ⚠ row, sees the OS dialog
// say nothing useful, and clicks the same row again, the second
// click runs `tccutil reset` to clear stuck state and re-request.

enum TCC {
    /// Maps the human-readable permission name we use in the menu to
    /// the TCC service identifier `tccutil reset` accepts. Input
    /// Monitoring is "ListenEvent" internally.
    static let serviceName: [Permission: String] = [
        .microphone: "Microphone",
        .accessibility: "Accessibility",
        .inputMonitoring: "ListenEvent",
    ]

    /// Serial so multiple resets (e.g. the upgrade-recovery loop)
    /// execute in the order they were requested.
    private static let queue = DispatchQueue(label: "DictorTCCReset", qos: .userInitiated)

    /// Runs `tccutil reset` on a background queue. tccutil is usually
    /// quick but waitUntilExit() on the main thread would run behind
    /// the session-wide event tap, where any stall delays every
    /// keystroke system-wide. `completion`, if provided, is invoked
    /// on the main actor after the reset has finished — callers that
    /// re-request the permission must do so from the completion, or
    /// the request would race the scrub it depends on.
    static func reset(_ p: Permission,
                      bundleID: String,
                      completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard let service = serviceName[p] else {
            if let completion { Task { @MainActor in completion() } }
            return
        }
        queue.async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = ["reset", service, bundleID]
            proc.environment = systemToolProcessEnvironment()
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            do {
                try proc.run()
                proc.waitUntilExit()
                log("  tccutil reset \(service) \(bundleID) → exit \(proc.terminationStatus)")
            } catch {
                log("  tccutil reset \(service) failed: \(error)")
            }
            if let completion { Task { @MainActor in completion() } }
        }
    }
}

