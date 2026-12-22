import Foundation

// MARK: - Обновление ждёт конца диктовки
//
// Архив качается минутами, и человек тем временем диктует. Раньше служба
// уходила на установку, едва архив был готов: фраза обрывалась на полуслове и
// никуда не вставлялась. Сама установка — в UpdateCheck.swift
// (`installPreparedDictorUpdate`), здесь — когда ей можно начаться.

/// Можно ли снимать службу. Мёртвая служба ничего не диктует, даже если файл
/// её состояния навсегда остался на «идёт запись».
func updateMayStart(recording: Bool, transcribing: Bool, serviceAlive: Bool) -> Bool {
    !serviceAlive || !(recording || transcribing)
}

/// То же решение для окна: оно узнаёт о диктовке из файла состояния службы.
func updateMayStart(service state: AgentRuntimeState?,
                    isAlive: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) -> Bool {
    guard let state else { return true }
    return updateMayStart(recording: state.isRecording,
                          transcribing: state.isTranscribing,
                          serviceAlive: state.pid > 0 && isAlive(state.pid))
}

/// Запись сама кончается на двадцатой минуте, ещё две — на распознавание.
/// Дальше «занято» — уже не диктовка, а зависшая отметка.
let UPDATE_IDLE_WAIT_LIMIT_SECONDS: TimeInterval = MAX_RECORDING_SECONDS + 120

func updateWaitingPhaseText(language: InterfaceLanguage, capitalized: Bool) -> String {
    let text = localizedText("архив готов, поставлю после этой диктовки",
                             "ready, will install after this dictation", language: language)
    guard capitalized, let first = text.first else { return text }
    return first.uppercased() + text.dropFirst()
}

/// Прогресс загрузки приезжает отдельными задачами и может доехать, когда
/// загрузка уже кончилась. Закрытая отметка не даёт ему затереть то, что
/// показано после: «поставлю после диктовки», «ставлю», причину сбоя.
@MainActor
final class UpdateDownloadProgressGate {
    private(set) var isOpen = true
    func close() { isOpen = false }
}

#if DEBUG
extension DictorSelfTest {
    static func testUpdateWaitsForDictation() throws {
        for (recording, transcribing, alive, expected) in [
            (true, false, true, false), (false, true, true, false), (true, true, true, false),
            (false, false, true, true), (true, false, false, true), (false, true, false, true),
        ] {
            try expect(updateMayStart(recording: recording, transcribing: transcribing, serviceAlive: alive),
                       equals: expected,
                       "recording \(recording), transcribing \(transcribing), service alive \(alive)")
        }
        // Файл состояния — сочинённый: настоящий принадлежит живой службе.
        func service(pid: Int32, recording: Bool) -> AgentRuntimeState {
            AgentRuntimeState(status: "ready", detail: "", updatedAt: 0, pid: pid, isReady: true,
                              isRecording: recording, isTranscribing: false, speechModelReady: true,
                              missingPermissions: [], hotkeyName: "", triggerMode: "")
        }
        try expect(updateMayStart(service: service(pid: 7, recording: true), isAlive: { $0 == 7 }),
                   equals: false, "the window waits for the service that is recording")
        try expect(updateMayStart(service: service(pid: 7, recording: true), isAlive: { _ in false }),
                   equals: true, "a file left by a dead service does not hold the update")
        try expect(updateMayStart(service: service(pid: 0, recording: true), isAlive: { _ in true }),
                   equals: true, "a stopped service has no pid")
        try expect(updateMayStart(service: nil), equals: true, "no service, nothing to wait for")

        // Сценарий целиком, без настоящей установки: вместо неё — отметка.
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictor-idle-wait-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        final class Journal: @unchecked Sendable {
            var polls = 0
            var events: [String] = []
        }
        func run(busyPolls: Int, limit: TimeInterval, cancel: Bool = false) throws -> Journal {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let prepared = PreparedDictorUpdate(version: "9.8.7", workDirectory: work, stagedAppURL: work)
            let journal = Journal()
            let done = DispatchSemaphore(value: 0)
            let task = Task { @MainActor in
                do {
                    try await installPreparedDictorUpdate(
                        prepared, language: .english,
                        mayStart: { journal.polls += 1; return journal.polls > busyPolls },
                        onWaiting: { journal.events.append("waiting") },
                        pollSeconds: 0.005, limitSeconds: limit,
                        launch: { _, _ in journal.events.append("install after \(journal.polls)") })
                } catch is CancellationError {
                    journal.events.append("cancelled")
                } catch {
                    journal.events.append("failed: \(error)")
                }
                done.signal()
            }
            if cancel { task.cancel() }
            let deadline = Date().addingTimeInterval(30)
            while done.wait(timeout: .now()) == .timedOut, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            return journal
        }
        try expect(try run(busyPolls: 3, limit: 30).events, equals: ["waiting", "install after 4"],
                   "a dictation in progress is finished before the service is taken down")
        try expect(try run(busyPolls: 0, limit: 30).events, equals: ["install after 1"],
                   "an idle service is updated at once, with nothing said about waiting")
        try expect(try run(busyPolls: .max, limit: 0.05).events.last?.hasPrefix("install after"),
                   equals: true, "a stuck busy mark does not hold the update forever")
        try expect(FileManager.default.fileExists(atPath: work.path), equals: true,
                   "the prepared archive outlives the wait")
        try expect(try run(busyPolls: .max, limit: 30, cancel: true).events.last, equals: "cancelled",
                   "a cancelled wait installs nothing")
        try expect(FileManager.default.fileExists(atPath: work.path), equals: false,
                   "a cancelled wait cleans up after itself")
    }
}
#endif
