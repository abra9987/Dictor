import AppKit
import Foundation

// MARK: - Отзыв: проблема или идея — одной кнопкой
//
// Появилось 2026-12-09. Раньше «Сообщить о проблеме» собирало архив и
// открывало письмо: у кого почта не настроена — Finder и «приложите сами»,
// и отчёт не доходил. Теперь окно с текстом и галочкой «приложить журнал»
// отправляет всё на сервер Dictor (server/feedback/feedback.py), а
// разработчик смотрит отчёты в базе. Письмо осталось запасным путём.
// Ничего не уходит само: только по «Отправить».

enum FeedbackKind: String {
    case problem
    case idea
}

struct FeedbackPayload: Encodable {
    let kind: String
    let text: String
    let contact: String
    let version: String
    let build: String
    let os: String
    let language: String
    let summary: String
    let attachment: String?
}

enum FeedbackSubmitResult: Equatable {
    case sent(id: Int)
    case tooMany
    case failed(String)
}

enum Feedback {
    /// Самая важная часть журнала — в отчёт текстом, чтобы читалась без
    /// распаковки архива: версия, зависания, сбои звука, ошибки.
    static let summaryPatterns = [
        "agent: started", "agent: running build", "main thread stalled", "main thread still stalled",
        "main thread stall ended", "stall sample", "main thread spent", "main thread busy",
        "handled", "capture keeper", "recording start failed", "audio startup attempt",
        "audio route", "engine configuration change", "event tap", "crash", "failed",
    ]
    static let summaryMaxLines = 60
    /// Столько сводки хранит сервер (LIMITS["summary"] в feedback.py), конец
    /// длиннее он отрезает молча, а в конце — строки ближе всего к поломке.
    /// Считает он кодовыми точками, поэтому и здесь unicodeScalars.
    static let summaryMaxScalars = 6000
    /// Одна строка бывает до 4 КБ и вытеснила бы собой все остальные.
    static let summaryMaxLineScalars = 400

    static func summary(logLines: [String], serviceLine: String,
                        archiveNote: String? = nil) -> String {
        var counts: [String: Int] = [:]
        var picked: [String] = []
        for line in logLines {
            guard let pattern = summaryPatterns.first(where: { line.contains($0) }) else { continue }
            counts[pattern, default: 0] += 1
            picked.append(line)
        }
        let header = [
            "Dictor \(currentBundleVersion()) (\(currentBundleBuild())), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            serviceLine.isEmpty ? nil : serviceLine,
            archiveNote,
            counts.isEmpty ? "Notable log lines: none"
                : "Notable log lines: " + counts.sorted { $0.key < $1.key }
                    .map { "\($0.key) ×\($0.value)" }.joined(separator: ", "),
        ].compactMap { $0 }
        let head = (header + ["", "Last of them:"]).joined(separator: "\n")
        // Не влезает всё — жертвуем старыми строками, а не свежими.
        var room = summaryMaxScalars - head.unicodeScalars.count
        var newest: [String] = []
        for line in picked.suffix(summaryMaxLines).reversed() {
            let short = String(String.UnicodeScalarView(line.unicodeScalars.prefix(summaryMaxLineScalars)))
            room -= short.unicodeScalars.count + 1
            guard room >= 0 else { break }
            newest.append(short)
        }
        return ([head] + newest.reversed()).joined(separator: "\n")
    }

    static func payload(kind: FeedbackKind, text: String, contact: String,
                        language: InterfaceLanguage, summary: String,
                        archive: Data?) -> FeedbackPayload {
        FeedbackPayload(kind: kind.rawValue,
                        text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                        contact: contact.trimmingCharacters(in: .whitespacesAndNewlines),
                        version: currentBundleVersion(),
                        build: currentBundleBuild(),
                        os: ProcessInfo.processInfo.operatingSystemVersionString,
                        language: language == .english ? "en" : "ru",
                        summary: summary,
                        attachment: archive?.base64EncodedString())
    }

    static func result(status: Int, body: Data) -> FeedbackSubmitResult {
        switch status {
        case 200:
            if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let id = object["id"] as? Int {
                return .sent(id: id)
            }
            return .failed("unexpected answer")
        case 429:
            return .tooMany
        default:
            return .failed("HTTP \(status)")
        }
    }

    static func submit(_ payload: FeedbackPayload, to url: URL = FEEDBACK_ENDPOINT) async -> FeedbackSubmitResult {
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            return result(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

// MARK: - Окно

@MainActor
final class FeedbackWindowController: NSObject, NSWindowDelegate {
    private static var current: FeedbackWindowController?

    private let language: InterfaceLanguage
    private let diagnostics: () -> String
    fileprivate let window: NSWindow
    private let kindControl = NSSegmentedControl()
    private let prompt = NSTextField(labelWithString: "")
    private let textView = NSTextView()
    private let contactField = NSTextField()
    private let attachBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let attachNote = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let sendButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let mailButton = NSButton(title: "", target: nil, action: nil)
    private var attachTouched = false
    private var sent = false

    /// Показать окно. `diagnostics` — текст отчёта диагностики процесса,
    /// который его открыл (служба знает больше, окно настроек — меньше).
    static func show(kind: FeedbackKind, language: InterfaceLanguage,
                     diagnostics: @escaping () -> String) {
        if let current {
            current.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = FeedbackWindowController(kind: kind, language: language, diagnostics: diagnostics)
        current = controller
        controller.window.center()
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.window.makeFirstResponder(controller.textView)
    }

    private func t(_ ru: String, _ en: String) -> String { localizedText(ru, en, language: language) }

    fileprivate init(kind: FeedbackKind, language: InterfaceLanguage, diagnostics: @escaping () -> String) {
        self.language = language
        self.diagnostics = diagnostics
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 470),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = localizedText("Сообщить о проблеме или идее", "Report a problem or an idea", language: language)
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildContent()
        kindControl.selectedSegment = kind == .problem ? 0 : 1
        applyKind()
    }

    private func buildContent() {
        kindControl.segmentCount = 2
        kindControl.setLabel(t("Проблема", "Problem"), forSegment: 0)
        kindControl.setLabel(t("Идея", "Idea"), forSegment: 1)
        kindControl.trackingMode = .selectOne
        kindControl.target = self
        kindControl.action = #selector(kindChanged(_:))

        prompt.font = .systemFont(ofSize: 13, weight: .semibold)

        textView.isRichText = false
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.allowsUndo = true
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        scroll.heightAnchor.constraint(equalToConstant: 170).isActive = true

        contactField.placeholderString = t("Как с вами связаться — необязательно: имя, Telegram или почта",
                                           "How to reach you — optional: name, Telegram or email")

        attachBox.title = t("Приложить журнал и диагностику", "Attach the log and diagnostics")
        attachBox.target = self
        attachBox.action = #selector(attachToggled(_:))
        attachNote.font = .systemFont(ofSize: 11)
        attachNote.textColor = .secondaryLabelColor
        attachNote.stringValue = t("Журнал работы без текстов диктовок, но с названиями аудиоустройств, отчёт диагностики, отчёты о сбоях "
                                   + "и снимки зависаний. Без галочки уходят только ваш текст и версии Dictor и macOS.",
                                   "The app log without any dictated text but with the names of audio devices, the diagnostics report, crash "
                                   + "reports and stall samples. Unticked, only your text and the Dictor and macOS versions go.")

        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        sendButton.title = t("Отправить", "Send")
        sendButton.keyEquivalent = "\r"
        sendButton.bezelStyle = .rounded
        sendButton.target = self
        sendButton.action = #selector(sendClicked(_:))
        cancelButton.title = t("Отмена", "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))
        mailButton.title = t("Отправить письмом", "Send by email")
        mailButton.bezelStyle = .rounded
        mailButton.target = self
        mailButton.action = #selector(mailClicked(_:))
        mailButton.isHidden = true

        let buttons = NSStackView(views: [spinner, status, NSView(), mailButton, cancelButton, sendButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [kindControl, prompt, scroll, contactField, attachBox, attachNote, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: attachBox)
        stack.setCustomSpacing(16, after: attachNote)
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [scroll, contactField, attachNote, buttons] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 520),
        ])
        window.contentView = content
        window.setContentSize(content.fittingSize)
    }

    private var kind: FeedbackKind { kindControl.selectedSegment == 1 ? .idea : .problem }

    private func applyKind() {
        prompt.stringValue = kind == .problem
            ? t("Что делали и что случилось?", "What were you doing and what happened?")
            : t("Что улучшить или добавить?", "What should be improved or added?")
        // Для проблемы журнал нужен почти всегда, для идеи — почти никогда.
        // Человек, сам тронувший галочку, решил сам.
        if !attachTouched {
            attachBox.state = kind == .problem ? .on : .off
        }
    }

    @objc private func kindChanged(_ sender: NSSegmentedControl) { applyKind() }
    @objc private func attachToggled(_ sender: NSButton) { attachTouched = true }
    @objc private func cancelClicked(_ sender: NSButton) { window.close() }

    @objc private func mailClicked(_ sender: NSButton) {
        ProblemReport.share(diagnostics: diagnostics(), anchor: sender, language: language)
    }

    @objc private func sendClicked(_ sender: NSButton) {
        if sent {
            window.close()
            return
        }
        let text = textView.string
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || attachBox.state == .on else {
            status.stringValue = t("Напишите пару слов.", "Write a few words.")
            return
        }
        setBusy(true)
        status.stringValue = attachBox.state == .on
            ? t("Собираю журнал и отправляю…", "Packing the log and sending…")
            : t("Отправляю…", "Sending…")
        let kind = self.kind
        let contact = contactField.stringValue
        let attach = attachBox.state == .on
        let diagnosticsText = attach ? diagnostics() : ""
        let serviceLine = attach ? ProblemReport.serviceLine(state: AgentRuntimeStateStore.read()) : ""
        let language = self.language
        Task.detached(priority: .userInitiated) {
            var archiveData: Data?
            var archiveNote: String?
            if attach {
                do {
                    let archive = try ProblemReport.build(diagnostics: diagnosticsText)
                    archiveData = try Data(contentsOf: archive.url)
                } catch {
                    // Раньше отчёт молча уходил без журнала, хотя галочка
                    // стояла. Теперь это хотя бы видно в самом отчёте.
                    let reason = errorCodeForLog(error)
                    log("feedback: report archive failed (\(reason))")
                    archiveNote = "Archive: not attached, building it failed (\(reason))"
                }
            }
            let lines = (try? recentDiagnosticLogLines(maxBytes: 400_000, maxLines: 4000)) ?? []
            let summary = Feedback.summary(logLines: attach ? lines : [], serviceLine: serviceLine,
                                           archiveNote: archiveNote)
            let payload = Feedback.payload(kind: kind, text: text, contact: contact,
                                           language: language, summary: summary, archive: archiveData)
            let result = await Feedback.submit(payload)
            await MainActor.run { self.finish(result, kind: kind) }
        }
    }

    private func finish(_ result: FeedbackSubmitResult, kind: FeedbackKind) {
        setBusy(false)
        switch result {
        case .sent(let id):
            log("feedback: \(kind.rawValue) sent as #\(id)")
            sent = true
            status.textColor = .labelColor
            status.stringValue = t("Спасибо! Отправлено, номер \(id).", "Thank you! Sent as #\(id).")
            sendButton.title = t("Готово", "Done")
            cancelButton.isHidden = true
            mailButton.isHidden = true
            for control in [kindControl, contactField, attachBox] as [NSControl] { control.isEnabled = false }
            textView.isEditable = false
        case .tooMany:
            log("feedback: rate limited")
            status.stringValue = t("Слишком много отчётов подряд — попробуйте через 10 минут или письмом.",
                                   "Too many reports in a row — try again in 10 minutes, or by email.")
            mailButton.isHidden = false
        case .failed(let reason):
            log("feedback: send failed: \(reason)")
            status.stringValue = t("Не отправилось: \(reason). Можно отправить письмом.",
                                   "Not sent: \(reason). You can send it by email.")
            mailButton.isHidden = false
        }
    }

    private func setBusy(_ busy: Bool) {
        sendButton.isEnabled = !busy
        busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        status.textColor = .secondaryLabelColor
    }

    func windowWillClose(_ notification: Notification) {
        Self.current = nil
    }
}

#if DEBUG
extension DictorSelfTest {
    /// Отзыв: сводка берёт из журнала только важные строки, без галочки
    /// журнал не уходит вовсе, ответ сервера читается в номер отчёта, а
    /// окно открывается и закрывается без зависших ссылок.
    static func testFeedback() throws {
        let lines = [
            "[10:00:00] agent: started v1.14.0 (build 33), pid 1, macOS 26",
            "[10:00:01] update check automatic: up_to_date v1.14.0",
            "[10:00:02] main thread stalled: no answer for 2100 ms; last at \"press\" 2000 ms ago",
            "[10:00:03] stall sample saved: stall-1.txt",
            "[10:00:04] pasteboard restored (text was read)",
        ]
        let summary = Feedback.summary(logLines: lines, serviceLine: "Service: ready")
        try expect(summary.contains("main thread stalled ×1"), equals: true, "stalls are counted: \(summary)")
        try expect(summary.contains("agent: started v1.14.0"), equals: true, "the running build is quoted")
        try expect(summary.contains("pasteboard restored"), equals: false, "ordinary lines stay out")
        try expect(summary.contains("update check"), equals: false, "ordinary lines stay out")
        let bare = Feedback.summary(logLines: [], serviceLine: "Service: ready")
        try expect(bare.contains("Notable log lines: none"), equals: true, "no log without the tick")

        // Шестьдесят длинных строк не влезают в предел сервера: пропасть
        // должны старые, а не те, что ближе всего к поломке.
        let note = "Archive: not attached, building it failed (NSCocoaErrorDomain 512)"
        let long = (0..<60).map { index in
            "[10:00:\(index)] insert failed #\(index) ".padding(toLength: 160, withPad: "ж", startingAt: 0)
        } + ["[10:01:00] insert failed: the very last line"]
        let tight = Feedback.summary(logLines: long, serviceLine: "Service: ready", archiveNote: note)
        try expect(tight.unicodeScalars.count <= Feedback.summaryMaxScalars, equals: true,
                   "the summary fits what the server keeps: \(tight.unicodeScalars.count)")
        try expect(tight.hasSuffix(long[60]), equals: true, "the newest line survives, order kept")
        try expect(tight.contains(note), equals: true, "the note about the missing archive survives")
        try expect(tight.contains("failed #59 "), equals: true, "the lines before it survive too")
        try expect(tight.contains("failed #1 "), equals: false, "the oldest lines are the ones dropped")
        let huge = Feedback.summary(logLines: [lines[2], "failed " + String(repeating: "x", count: 9000)],
                                    serviceLine: "")
        try expect(huge.contains("main thread stalled: no answer"), equals: true,
                   "one huge line does not push out the rest")

        let payload = Feedback.payload(kind: .idea, text: "  тёмная тема \n", contact: " Рустам ",
                                       language: .russian, summary: bare, archive: nil)
        try expect(payload.text, equals: "тёмная тема", "text is trimmed")
        try expect(payload.contact, equals: "Рустам", "contact is trimmed")
        try expect(payload.attachment == nil, equals: true, "no archive without the tick")
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        try expect(json.contains("\"kind\":\"idea\""), equals: true, "kind goes as the server expects")

        try expect(Feedback.result(status: 200, body: Data("{\"id\": 42}".utf8)), equals: .sent(id: 42),
                   "the report number is read")
        try expect(Feedback.result(status: 429, body: Data()), equals: .tooMany, "rate limit")
        try expect(Feedback.result(status: 500, body: Data()), equals: .failed("HTTP 500"), "server error")
        try expect(Feedback.result(status: 200, body: Data("oops".utf8)), equals: .failed("unexpected answer"),
                   "garbage answer")
        try expect(FEEDBACK_ENDPOINT.absoluteString, equals: "https://dictor.raulgumerov.com/api/feedback",
                   "endpoint")

        // Живая отправка на настоящий сервер — только вручную, не в CI.
        if ProcessInfo.processInfo.environment["DICTOR_FEEDBACK_LIVE"] == "1" {
            let archive = try ProblemReport.build(diagnostics: "self-test diagnostics")
            let live = Feedback.payload(kind: .problem, text: "Самотест: живая отправка с архивом",
                                        contact: "self-test", language: .russian,
                                        summary: Feedback.summary(logLines: (try? recentDiagnosticLogLines(
                                            maxBytes: 400_000, maxLines: 4000)) ?? [],
                                                                  serviceLine: "Service: self-test"),
                                        archive: try Data(contentsOf: archive.url))
            final class Box: @unchecked Sendable { var result: FeedbackSubmitResult? }
            let box = Box()
            let done = DispatchSemaphore(value: 0)
            Task.detached { box.result = await Feedback.submit(live); done.signal() }
            while done.wait(timeout: .now() + 0.1) == .timedOut {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            print("LIVE FEEDBACK: \(String(describing: box.result))")
        }

        try MainActor.assumeIsolated {
            FeedbackWindowController.show(kind: .problem, language: .russian) { "diagnostics" }
            guard let window = NSApp.windows.first(where: { $0.title == "Сообщить о проблеме или идее" }) else {
                throw NSError(domain: "feedback", code: 1, userInfo: [NSLocalizedDescriptionKey: "window not shown"])
            }
            try expect(window.contentView?.fittingSize.height ?? 0 > 300, equals: true, "the form has its fields")
            window.close()
        }

        // Снимки формы — на обоих языках и в обеих темах: высота окна зависит
        // от длины пояснения под галочкой.
        if let folder = ProcessInfo.processInfo.environment["DICTOR_FEEDBACK_PNG"] {
            try MainActor.assumeIsolated {
                for (language, code) in [(InterfaceLanguage.russian, "ru"), (.english, "en")] {
                    for (theme, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        let window = FeedbackWindowController(kind: .problem, language: language) { "" }.window
                        window.appearance = NSAppearance(named: name)
                        guard let view = window.contentView,
                              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                        view.wantsLayer = true
                        window.effectiveAppearance.performAsCurrentDrawingAppearance {
                            view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                        }
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try rep.representation(using: .png, properties: [:])?
                            .write(to: URL(fileURLWithPath: folder)
                                .appendingPathComponent("feedback-\(code)-\(theme).png"))
                    }
                }
            }
        }

        // Файловая ошибка целиком несёт путь, а в пути — имя учётной записи.
        let fileError = CocoaError(.fileWriteNoPermission, userInfo: [
            NSFilePathErrorKey: "/Users/anna/Documents/words.dictor-corrections"])
        try expect("\(fileError)".contains("/Users/"), equals: true, "the raw error does name the account")
        try expect(errorCodeForLog(fileError), equals: "NSCocoaErrorDomain 513",
                   "the log and the report get the code without the path")
    }
}
#endif
