import AppKit
import Foundation

// MARK: - «Сообщить о проблеме»
//
// Архив с отчётом диагностики, хвостом журнала и отчётами о сбоях — и
// письмо, в котором он уже приложен. Ничего не уходит само: письмо
// открывается в почтовой программе человека, и отправляет его он.
//
// Появилось 2026-09-10: служба у родственника падала посреди записи
// тринадцать раз, а разбор занял вечер переписки — «пришли лог», «пришли
// отчёты», «заархивируй». Всё это лежало на его Mac с самого начала; не
// хватало одной кнопки, которая соберёт и приложит.

enum ProblemReport {
    struct Archive {
        let url: URL
        let crashReportCount: Int
        let logLineCount: Int
    }

    /// Хвост журнала: этого хватает на несколько дней работы, а в письмо
    /// влезает без вопросов.
    static let logTailMaxBytes = 1_000_000
    static let logTailMaxLines = 20_000
    /// Отчёты о сбоях — только свежие: старые уже не про эту сборку.
    static let crashReportLimit = 15

    static func build(diagnostics: String, now: Date = Date()) throws -> Archive {
        let stamp = archiveStamp(for: now)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Dictor-problem-report", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        let folder = root.appendingPathComponent("Dictor-report-\(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        try diagnostics.write(to: folder.appendingPathComponent("diagnostics.txt"),
                              atomically: true, encoding: .utf8)

        // Тот же санированный хвост, что идёт в «Копировать диагностику»,
        // только длиннее: транскриптов в журнале нет по построению.
        let logLines = (try? recentDiagnosticLogLines(maxBytes: logTailMaxBytes,
                                                       maxLines: logTailMaxLines)) ?? []
        try (logLines.joined(separator: "\n") + "\n")
            .write(to: folder.appendingPathComponent("Dictor.log"),
                   atomically: true, encoding: .utf8)

        let crashes = Array(dictorCrashReportURLs().prefix(crashReportLimit))
        if !crashes.isEmpty {
            let crashFolder = folder.appendingPathComponent("crashes", isDirectory: true)
            try FileManager.default.createDirectory(at: crashFolder, withIntermediateDirectories: true)
            // Отчёт о сбое, исчезнувший между списком и копированием, — не
            // повод остаться без всего архива: журнал и диагностика важнее.
            for report in crashes {
                try? FileManager.default.copyItem(
                    at: report,
                    to: crashFolder.appendingPathComponent(report.lastPathComponent))
            }
        }

        // Снимки стеков с зависаний главного потока (StallWatchdog).
        let samples = Array(StallWatchdog.savedSamples().prefix(5))
        if !samples.isEmpty {
            let sampleFolder = folder.appendingPathComponent("stalls", isDirectory: true)
            try FileManager.default.createDirectory(at: sampleFolder, withIntermediateDirectories: true)
            for sample in samples {
                try? FileManager.default.copyItem(
                    at: sample, to: sampleFolder.appendingPathComponent(sample.lastPathComponent))
            }
        }

        let zip = root.appendingPathComponent("Dictor-report-\(stamp).zip")
        try zipDirectory(folder, to: zip)
        return Archive(url: zip, crashReportCount: crashes.count, logLineCount: logLines.count)
    }

    static func archiveStamp(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter.string(from: date)
    }

    private static func zipDirectory(_ folder: URL, to zip: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", folder.path, zip.path]
        process.environment = systemToolProcessEnvironment()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "Dictor", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "ditto exited with status \(process.terminationStatus)",
            ])
        }
    }

    /// Строка о состоянии службы для тела письма. Описание проблемы люди
    /// оставляют пустым — «(опишите здесь)» так и уходит, — и причина должна
    /// читаться без распаковки архива.
    static func serviceLine(state: AgentRuntimeState?) -> String {
        guard let state else { return "Service: not running" }
        var line = "Service: \(state.status)"
        if let reason = state.failureReason {
            line += " (\(reason))"
        }
        if state.status == "error",
           let first = state.detail.components(separatedBy: .newlines).first?
               .trimmingCharacters(in: .whitespaces),
           !first.isEmpty {
            line += " — " + String(first.prefix(200))
        }
        return line
    }

    static func messageBody(archive: Archive,
                            language: InterfaceLanguage,
                            serviceLine: String) -> String {
        let version = "Dictor \(currentBundleVersion()) (\(currentBundleBuild())), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        let crashes = archive.crashReportCount
        return localizedText(
            """
            \(version)
            \(serviceLine)

            Что делал и что случилось:
            (опишите здесь)

            В архиве: отчёт диагностики, журнал приложения без текста диктовок, \
            отчёты о сбоях (\(crashes)).
            """,
            """
            \(version)
            \(serviceLine)

            What I was doing and what happened:
            (describe here)

            Attached: the diagnostics report, the app log without any dictated text, \
            crash reports (\(crashes)).
            """,
            language: language)
    }

    /// Собирает архив и открывает письмо. Если почта не настроена — системная
    /// панель «Поделиться» (Сообщения, AirDrop) у кнопки; если и её показать
    /// негде — архив подсвечивается в Finder.
    @MainActor
    static func share(diagnostics: String, anchor: NSView?, language: InterfaceLanguage) {
        let archive: Archive
        do {
            archive = try build(diagnostics: diagnostics)
        } catch {
            log("problem report failed: \(error.localizedDescription)")
            MailHandoff.showAlert(
                title: localizedText("Не удалось собрать отчёт", "The report couldn't be built",
                                     language: language),
                detail: error.localizedDescription)
            return
        }
        log("problem report built: \(archive.crashReportCount) crash report(s), \(archive.logLineCount) log lines")

        MailHandoff.present(
            subject: "Dictor \(currentBundleVersion()) — "
                + localizedText("отчёт о проблеме", "problem report", language: language),
            body: messageBody(archive: archive,
                              language: language,
                              serviceLine: serviceLine(state: AgentRuntimeStateStore.read())),
            attachment: archive.url,
            anchor: anchor,
            logLabel: "problem report",
            finderTitle: localizedText("Архив готов", "The archive is ready", language: language),
            finderDetail: localizedText(
                "Почта не настроена. Архив подсвечен в Finder — приложите его к сообщению для \(PROBLEM_REPORT_RECIPIENT).",
                "No mail account is set up. The archive is selected in Finder — attach it to a message for \(PROBLEM_REPORT_RECIPIENT).",
                language: language))
    }
}

// MARK: - Письмо с вложением
//
// Общий хвост «Сообщить о проблеме» и «Поделиться словарём»: файл собран,
// осталось отдать его человеку так, чтобы отправка осталась его действием.
// Три ступени — письмо, системная панель «Поделиться», Finder — потому что
// почтовая программа настроена не у всех, а кнопка, которая ничего не
// открыла, читается как сломанная.

@MainActor
enum MailHandoff {
    static func present(subject: String,
                        body: String,
                        attachment: URL,
                        anchor: NSView?,
                        logLabel: String,
                        finderTitle: String,
                        finderDetail: String) {
        let items: [Any] = [body, attachment]

        if let mail = NSSharingService(named: .composeEmail) {
            mail.recipients = [PROBLEM_REPORT_RECIPIENT]
            mail.subject = subject
            if mail.canPerform(withItems: items) {
                mail.perform(withItems: items)
                log("\(logLabel): mail compose opened")
                return
            }
        }

        if let anchor {
            let picker = NSSharingServicePicker(items: items)
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            log("\(logLabel): share picker shown (no mail account)")
            return
        }

        NSWorkspace.shared.activateFileViewerSelecting([attachment])
        log("\(logLabel): file revealed in Finder")
        showAlert(title: finderTitle, detail: finderDetail)
    }

    static func showAlert(title: String, detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
