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
/// Дальше «занято» без перерыва — уже не диктовка, а зависшая отметка.
let UPDATE_IDLE_WAIT_LIMIT_SECONDS: TimeInterval = MAX_RECORDING_SECONDS + 120

/// Сколько тишины нужно после диктовки. Первая же пауза не годится: человек,
/// который диктует фразу за фразой, нажимает клавишу снова через секунду.
/// И не меньше, чем медленный приёмник может идти за текстом в буфере
/// (`ClipboardPasteInserter.restoreTimeout`): без службы отдать его некому.
let UPDATE_QUIET_SECONDS: TimeInterval = 12

/// Когда ставить, по опросам «занята ли служба».
///
/// Не диктовали вовсе — сразу. Диктовали — после `quietSeconds` тишины подряд.
/// Предел не даёт ждать вечно: зависшее «занято» он обрывает, а у того, кто
/// диктует без остановки, берёт первую же паузу — но не середину фразы.
struct UpdateIdleWait {
    let quietSeconds: TimeInterval
    let limitSeconds: TimeInterval
    private var startedAt: TimeInterval?
    private var busySince: TimeInterval?
    private var idleSince: TimeInterval?
    private var sawDictation = false

    init(quietSeconds: TimeInterval, limitSeconds: TimeInterval) {
        self.quietSeconds = quietSeconds
        self.limitSeconds = limitSeconds
    }

    mutating func mayInstall(idle: Bool, now: TimeInterval) -> Bool {
        let started = startedAt ?? now
        startedAt = started
        guard idle else {
            sawDictation = true
            idleSince = nil
            let since = busySince ?? now
            busySince = since
            return now - since >= limitSeconds
        }
        busySince = nil
        guard sawDictation else { return true }
        let since = idleSince ?? now
        idleSince = since
        return now - since >= quietSeconds || now - started >= limitSeconds
    }
}

/// Что сказать, пока обновление ждёт. В окне обновления из меню-бара — целая фраза:
/// ждёт служба, и это окно можно закрыть.
func updateWaitingPhaseText(language: InterfaceLanguage) -> String {
    localizedText("Архив готов, поставлю, когда закончите диктовать",
                  "Ready, will install once you finish dictating", language: language)
}

/// То же в главном окне, продолжением «Обновляю до 1.8.0:». Ждёт само окно, и
/// закрыть его — значит отменить обновление. Просьба — в начале: шапка режет
/// длинный текст с конца.
func updateWaitingPhaseTextInWindow(language: InterfaceLanguage) -> String {
    localizedText("не закрывайте окно, поставлю после диктовки",
                  "keep this window open, will install once you finish dictating", language: language)
}

/// Распакованный архив, пока он ждёт конца диктовки. Процесс, который закрыли в
/// это время, до уборки в отменённой задаче не доживает — убирает на выходе.
@MainActor
enum WaitingUpdate {
    /// Не nil только на время ожидания: после запуска папка принадлежит helper,
    /// и удалить её на выходе значило бы забрать у него новую версию.
    static var workDirectory: URL?

    static func discard() {
        guard let directory = workDirectory else { return }
        workDirectory = nil
        try? FileManager.default.removeItem(at: directory)
        log("update: quit while waiting for the dictation to end, prepared files removed")
    }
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

        try expect(UPDATE_QUIET_SECONDS >= MainActor.assumeIsolated {
            ClipboardPasteInserter.restoreTimeout + ClipboardPasteInserter.restoreFloorAfterKeystroke
        }, equals: true, "the quiet period outlives a paste whose text has not been read yet")

        // Сценарий целиком, без настоящей установки: вместо неё — отметка.
        // Время сочинённое, секунда на опрос: нагруженная машина не должна
        // менять исход.
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictor-idle-wait-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        final class Journal: @unchecked Sendable {
            var polls = 0
            var events: [String] = []
        }
        /// `quit` — процесс закрыли во время ожидания: уборка без отмены задачи.
        func run(limit: TimeInterval = 1000, cancel: Bool = false, quit: Bool = false,
                 busy: @escaping @Sendable (Int) -> Bool) throws -> [String] {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let prepared = PreparedDictorUpdate(version: "9.8.7", workDirectory: work, stagedAppURL: work)
            let journal = Journal()
            let done = DispatchSemaphore(value: 0)
            let task = Task { @MainActor in
                do {
                    try await installPreparedDictorUpdate(
                        prepared, language: .english,
                        mayStart: { journal.polls += 1; return !busy(journal.polls) },
                        onWaiting: {
                            journal.events.append("waiting")
                            guard quit else { return }
                            WaitingUpdate.discard()
                            let left = FileManager.default.fileExists(atPath: work.path)
                            journal.events.append(left ? "files left" : "files removed")
                        },
                        pollSeconds: 0.001, quietSeconds: 10, limitSeconds: limit,
                        now: { TimeInterval(journal.polls) },
                        launch: { _, _ in journal.events.append("install at \(journal.polls)") })
                } catch is CancellationError {
                    journal.events.append("cancelled")
                } catch {
                    journal.events.append("failed: \(error)")
                }
                done.signal()
            }
            if cancel || quit { task.cancel() }
            let deadline = Date().addingTimeInterval(30)
            while done.wait(timeout: .now()) == .timedOut, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            return journal.events
        }
        try expect(try run { $0 <= 3 }, equals: ["waiting", "install at 14"],
                   "the service goes down ten quiet seconds after the dictation, not in the first pause")
        try expect(try run { $0 <= 3 || (5...6).contains($0) }, equals: ["waiting", "install at 17"],
                   "a pause between two phrases does not start the install, and the count starts over")
        try expect(try run { _ in false }, equals: ["install at 1"],
                   "an idle service is updated at once, with nothing said about waiting")
        try expect(try run(limit: 50) { _ in true }, equals: ["waiting", "install at 51"],
                   "a stuck busy mark does not hold the update forever")
        try expect(try run(limit: 50) { $0 % 4 != 0 }, equals: ["waiting", "install at 52"],
                   "past the limit the first pause is taken, never the middle of a phrase")
        MainActor.assumeIsolated { WaitingUpdate.discard() }
        try expect(FileManager.default.fileExists(atPath: work.path), equals: true,
                   "after the launch the prepared files belong to the helper, quitting keeps them")
        try expect(try run(cancel: true) { _ in true }.last, equals: "cancelled",
                   "a cancelled wait installs nothing")
        try expect(FileManager.default.fileExists(atPath: work.path), equals: false,
                   "a cancelled wait cleans up after itself")
        try expect(try run(quit: true) { _ in true }, equals: ["waiting", "files removed", "cancelled"],
                   "closing the window while it waits removes the prepared files before the process exits")
    }
}
#endif
