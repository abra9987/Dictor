import AppKit

// Состояние службы диктовки — то, что человек читает, пока приложение ещё не
// готово (макет 8, тёрн «Статус службы»).
//
// До этого состояний было два: «Готово к диктовке» и «Служба остановлена».
// Между ними умещались проверка двадцати одного файла модели, её загрузка при
// первой установке, прогрев и обновление приложения — и всё это выглядело
// одинаково: как будто сломалось. Хуже всего было после обновления, когда
// служба поднимается заново: человек видел «Остановлена» и не знал, ждать ему
// или чинить.
//
// Макет разводит девять состояний по трём признакам:
//   идёт работа (2–5)  — маркер-волна, движение, ни одной кнопки;
//   нужен человек (7–8) — квадрат, ничего не движется, есть кнопка;
//   выключено (9)      — пустое кольцо, приглушённый серый, кнопка «Запустить»:
//                        без службы нет и меню-бара, включить больше негде.
// Кнопка есть только там, где требуется человек: она и есть сигнал.

enum ServiceStatusKind: Equatable {
    /// 1 · Готово. Единственное состояние без движения — потому что ничего и
    /// не происходит, и это хорошая новость.
    ///
    /// `modelUpdate` — служба работает на модели прошлой версии, а текущая
    /// скачивается в фоне. Это не отдельное состояние, а то же «Готово»:
    /// диктовка работает, от человека ничего не нужно, и маркер остаётся
    /// зелёным. Меняется только вторая строка — она обязана сказать правду о
    /// том, какая модель распознаёт.
    case ready(latencyMilliseconds: Int?, modelUpdate: SpeechModelUpdateStatus? = nil)
    /// Пауза: служба жива, но хоткей нарочно не слушается — тумблер в панели
    /// меню-бара. Не из макета 8 (десятое состояние): раньше пауза
    /// существовала только в памяти службы, и шапка панели показывала
    /// «Готово» с зелёной точкой, пока хоткей молчал (аудит №11).
    case paused
    /// 2 · Служба запускается.
    case starting
    /// 3 · Проверка файлов модели.
    case verifying(done: Int, total: Int)
    /// 4 · Скачивание модели. Доля есть, объём в мегабайтах — нет: FluidAudio
    /// отдаёт только число файлов, а выдуманные мегабайты хуже их отсутствия.
    case downloading(fraction: Double?, files: Int?, totalFiles: Int?)
    /// 5 · Прогрев. Визуально то же, что 2 — 0,2 с человек не читает.
    case warmingUp
    /// 6 · Обновление приложения. Та же волна, но в 1,8 раза медленнее.
    case updating
    /// 7 · Нет разрешений.
    case needsPermission(name: String)
    /// 8 · Ошибка.
    case failed
    /// Ошибка с известной причиной: в системе нет ни одного микрофона. Не
    /// поломка службы, а отключённое устройство — и лечится не кнопкой
    /// «Запустить», а подключением; служба подхватит микрофон сама.
    case noMicrophone
    /// 9 · Не запущена, потому что автозапуск выключен. Не поломка, поэтому
    /// ни тревожного цвета, ни движения; видна только в окне.
    case off
    /// Служба работает, но из прежней версии приложения. Так бывает, когда
    /// человек ставит обновление сам — перетаскивает новое приложение поверх
    /// старого: файлы заменились, а запущенный агент остался прежним.
    /// Молча это оставлять нельзя: снаружи выглядит как «обновился, и ничего
    /// не поменялось».
    case versionMismatch(running: String, installed: String)

    /// Признак «идёт работа»: маркер-волна и запрет на кнопки.
    var isBusy: Bool {
        switch self {
        case .starting, .verifying, .downloading, .warmingUp, .updating: return true
        case .ready, .paused, .needsPermission, .failed, .noMicrophone, .off, .versionMismatch: return false
        }
    }

    /// Обновление живёт в своём ритме: 1,62 с против 0,9 с у остальных.
    /// «Это не ваша спешка» — так в макете.
    var waveIsSlow: Bool { self == .updating }

    /// Только случай, без чисел внутри. «17 из 21» и «18 из 21» — одно и то же
    /// состояние с новыми числами, а не смена состояния: паузу перед показом
    /// оно начинать не должно, иначе прогресс замрёт.
    var identity: String {
        switch self {
        case .ready: return "ready"
        case .paused: return "paused"
        case .starting: return "starting"
        case .verifying: return "verifying"
        case .downloading: return "downloading"
        case .warmingUp: return "warmingUp"
        case .updating: return "updating"
        case .needsPermission: return "needsPermission"
        case .failed: return "failed"
        case .noMicrophone: return "noMicrophone"
        case .off: return "off"
        case .versionMismatch: return "versionMismatch"
        }
    }

    /// Случай вместе с числами — для отпечатка перерисовки окна. Без него
    /// созревшая пауза не доживала бы до экрана: отпечаток считается по сырому
    /// состоянию службы, а оно к этому моменту уже не меняется.
    var fingerprint: String {
        switch self {
        case .ready(let latency, let modelUpdate):
            return "ready:\(latency.map(String.init) ?? "-"):\(modelUpdate?.fingerprint ?? "-")"
        case .verifying(let done, let total):
            return "verifying:\(done)/\(total)"
        case .downloading(let fraction, let files, let totalFiles):
            let percent = fraction.map { String(Int(($0 * 100).rounded())) } ?? "-"
            return "downloading:\(percent):\(files.map(String.init) ?? "-")/\(totalFiles.map(String.init) ?? "-")"
        case .needsPermission(let name):
            return "needsPermission:\(name)"
        case .versionMismatch(let running, let installed):
            return "versionMismatch:\(running)→\(installed)"
        case .starting, .warmingUp, .updating, .failed, .noMicrophone, .off, .paused:
            return identity
        }
    }
}

extension AgentRuntimeState {
    /// Служба работает: ждёт клавишу или как раз диктует. Один список на
    /// подвал окна и на отпечаток перерисовки: разойдясь, они показывали
    /// «Служба запускается» посреди каждой диктовки.
    var isDictationWorking: Bool {
        ["ready", "recording", "transcribing"].contains(status)
    }
}

/// Что показать, когда служба запущена, той же версии и с доступами.
func serviceStatusKind(forRuntimeState state: AgentRuntimeState?) -> ServiceStatusKind {
    guard let state else { return .starting }
    if state.isDictationWorking {
        return .ready(latencyMilliseconds: state.medianLatencyMilliseconds,
                      modelUpdate: state.speechModelUpdate)
    }
    switch state.status {
    // Пауза из панели меню-бара: раньше окно её не видело и подвал
    // показывал «Готово», пока хоткей нарочно молчал (аудит №11).
    case "paused":
        return .paused
    case "error":
        return serviceStatusForErrorState(failureReason: state.failureReason)
    default:
        if let verified = state.verifiedModelFiles, let total = state.totalModelFiles {
            return .verifying(done: verified, total: total)
        }
        if !state.speechModelReady,
           state.downloadProgressFraction != nil || state.downloadedModelFiles != nil {
            return .downloading(fraction: state.downloadProgressFraction,
                                files: state.downloadedModelFiles,
                                totalFiles: state.totalDownloadModelFiles)
        }
        return state.speechModelReady ? .warmingUp : .starting
    }
}

/// Пауза перед показом нового состояния (макет 8c).
///
/// Прогрев длится 0,2 с, быстрая проверка файлов модели — меньше секунды.
/// Показанные честно, они успевают только мигнуть, и подвал сайдбара дёргается
/// на ровном месте. В макете это сказано прямо: «мигание хуже, чем ничего» —
/// состояние короче 400 мс не показываем вовсе, а перед показом ждём 250 мс.
///
/// Работает так: новое состояние сначала становится кандидатом. Если через
/// 250 мс служба всё ещё в нём — показываем. Если за это время состояние
/// сменилось ещё раз — предыдущий кандидат не показывается никогда.
/// Числа внутри того же состояния (файл 12 из 21) проходят сразу: это не смена
/// состояния, и задерживать прогресс было бы враньём в другую сторону.
final class ServiceStatusHold {
    /// Из макета. Меньше — снова мигает, больше — «готово» приходит с
    /// заметным опозданием.
    static let delay: TimeInterval = 0.25

    private var displayed: ServiceStatusKind?
    private var candidate: ServiceStatusKind?
    private var candidateSince: Date?

    /// Когда кандидат имеет право выйти на экран. Окно заводит на это время
    /// будильник: таймер обновления тикает раз в 0,75 с, и без будильника
    /// созревшее состояние ждало бы следующего тика.
    private(set) var pendingDeadline: Date?

    /// Первое состояние показываем сразу — паузу держать не от чего, а пустой
    /// подвал при запуске окна хуже любого мигания.
    func settle(_ raw: ServiceStatusKind, now: Date = Date()) -> ServiceStatusKind {
        guard let shown = displayed else {
            displayed = raw
            candidate = nil
            candidateSince = nil
            pendingDeadline = nil
            return raw
        }

        if raw.identity == shown.identity {
            // То же состояние: числа обновляем, кандидата (если был) забываем —
            // служба вернулась туда, где и была.
            displayed = raw
            candidate = nil
            candidateSince = nil
            pendingDeadline = nil
            return raw
        }

        if candidate?.identity != raw.identity {
            candidate = raw
            candidateSince = now
            pendingDeadline = now.addingTimeInterval(Self.delay)
            return shown
        }

        // Кандидат тот же — обновляем его числа и смотрим, выдержал ли паузу.
        candidate = raw
        guard let since = candidateSince, now.timeIntervalSince(since) >= Self.delay else {
            return shown
        }
        displayed = raw
        candidate = nil
        candidateSince = nil
        pendingDeadline = nil
        return raw
    }
}

/// Что показывать в подвале сайдбара: две строки, необязательный прогресс и
/// необязательные кнопки. Собирается один раз, чтобы окно и панель говорили
/// одними словами.
struct ServiceStatusPresentation {
    let title: String
    let subtitle: String
    /// Доля 0…1 для сплошной полосы, nil — полосы нет.
    var progressFraction: Double?
    /// «Засечки»: сколько из скольких. Макет рисует 21 засечку по числу файлов
    /// модели — доля в процентах здесь понятнее не делает.
    var ticks: (done: Int, total: Int)?
    var primaryAction: String?
    var secondaryAction: String?
    /// Заголовок жирный и максимально контрастный только там, где нужен
    /// человек: вес — это сигнал, а не украшение.
    var wantsAttention: Bool = false
}

func serviceStatusPresentation(_ kind: ServiceStatusKind,
                               language: InterfaceLanguage) -> ServiceStatusPresentation {
    func t(_ ru: String, _ en: String) -> String { localizedText(ru, en, language: language) }

    switch kind {
    case .ready(_, let modelUpdate?):
        // Работает прежняя модель. Отклик здесь не показываем: строка одна, и
        // сказать, что происходит с новой моделью, важнее числа.
        let detail: String
        switch modelUpdate.phase {
        case .downloading:
            detail = modelUpdate.fraction.map {
                t("новая модель скачивается · \(Int(($0 * 100).rounded()))\u{00A0}%",
                  "new model downloading · \(Int(($0 * 100).rounded()))%")
            } ?? t("новая модель скачивается", "new model downloading")
        case .waitingForIdle:
            detail = t("новая модель включится в паузе", "new model switches in when idle")
        case .retrying:
            detail = t("новая модель не скачалась, повторю позже",
                       "new model didn’t download, will retry")
        case .failedToLoad:
            detail = t("новая модель не запустилась, работает прежняя",
                       "new model didn’t start, the previous one works")
        }
        return .init(title: t("Готово к диктовке", "Ready to dictate"), subtitle: detail)

    case .ready(let latency, nil):
        // Вторая строка говорит главное о работе — что речь не уходит с
        // Mac — и, если есть что назвать, реальную медиану отклика. Пока
        // диктовок не было, числа нет и его не выдумываем. Имя модели здесь
        // было («Parakeet · локально · отклик 180 мс»), но в подвале сайдбара
        // строка не помещалась и рвалась посреди величины; модель названа
        // на странице состояния. Неразрывные пробелы держат число с единицей.
        let detail = latency.map {
            t("Локально, отклик \($0)\u{00A0}мс",
              "On-device, \($0)\u{00A0}ms\u{00A0}latency")
        } ?? t("Речь не уходит с этого Mac", "Speech stays on this Mac")
        return .init(title: t("Готово к диктовке", "Ready to dictate"), subtitle: detail)

    case .starting:
        return .init(title: t("Служба запускается", "Starting the service"),
                     subtitle: t("обычно 1–3 секунды", "usually 1–3 seconds"))

    case .verifying(let done, let total):
        return .init(title: t("Проверяю файлы модели", "Checking model files"),
                     subtitle: t("\(done) из \(total) файлов", "\(done) of \(total) files"),
                     ticks: (done, total))

    case .downloading(let fraction, let files, let totalFiles):
        let percent = fraction.map { "\(Int(($0 * 100).rounded())) %" }
        let filesText: String? = {
            guard let files, let totalFiles, totalFiles > 0 else { return nil }
            return t("файл \(files) из \(totalFiles) · один раз",
                     "file \(files) of \(totalFiles) · one time")
        }()
        return .init(title: t("Скачиваю модель", "Downloading the model"),
                     subtitle: filesText ?? percent
                        ?? t("только при первой установке", "first install only"),
                     progressFraction: fraction)

    case .warmingUp:
        return .init(title: t("Служба запускается", "Starting the service"),
                     subtitle: t("поднимаю модель в память", "loading the model into memory"))

    case .updating:
        return .init(title: t("Обновляю приложение", "Updating the app"),
                     subtitle: t("диктовка вернётся сама", "dictation comes back on its own"))

    case .needsPermission(let name):
        return .init(title: t("Нужен доступ: \(name)", "Access needed: \(name)"),
                     subtitle: t("Диктовка ждёт разрешения", "Dictation is waiting for it"),
                     primaryAction: t("Открыть Настройки", "Open Settings"),
                     wantsAttention: true)

    case .failed:
        return .init(title: t("Служба не запустилась", "The service didn’t start"),
                     subtitle: t("Диктовка сейчас не работает", "Dictation is not working now"),
                     primaryAction: t("Запустить", "Start"),
                     secondaryAction: t("Подробнее", "Details"),
                     wantsAttention: true)

    case .noMicrophone:
        return .init(title: t("Нет микрофона", "No microphone"),
                     subtitle: t("подключите — диктовка вернётся",
                                 "connect one — dictation comes back"),
                     wantsAttention: true)

    case .paused:
        return .init(title: t("Диктовка на паузе", "Dictation is paused"),
                     subtitle: t("включите тумблер, чтобы вернуть хоткей",
                                 "turn the switch on to restore the hotkey"))

    case .off:
        return .init(title: t("Диктовка выключена", "Dictation is off"),
                     subtitle: t("служба не запущена", "the service is not running"),
                     primaryAction: t("Запустить", "Start"))

    case .versionMismatch(let running, let installed):
        // Требует человека, но не поломка: диктовка работает, просто старая.
        // Поэтому квадрат пустой, а не залитый тревожным.
        return .init(title: t("Установлена версия \(installed)",
                              "Version \(installed) is installed"),
                     subtitle: t("служба ещё работает на \(running)",
                                 "the service is still running \(running)"),
                     primaryAction: t("Перезапустить службу", "Restart the service"),
                     wantsAttention: true)
    }
}

/// Идёт ли обновление. Уходя, служба оставляет эту отметку в последнем
/// состоянии, и снять её некому: если после обновления служба не поднялась,
/// окно вечно обещало бы «диктовка вернётся сама» — и без кнопки «Запустить».
func updateIsUnderWay(_ state: AgentRuntimeState?, serviceRunning: Bool,
                      now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
    guard let state, state.isUpdating == true else { return false }
    return serviceRunning || now - state.updatedAt < 60
}

/// Что делает главная кнопка подвала. Отдельно от нажатия, чтобы самотест
/// видел кнопку без действия: нажимать её по-настоящему он не может — это
/// запуск службы.
enum ServiceStatusPrimaryRoute: Equatable {
    case statusPage
    /// Автозапуск не трогает: просили запустить сейчас, а не навсегда.
    case start
    case restart
}

func serviceStatusPrimaryRoute(_ kind: ServiceStatusKind) -> ServiceStatusPrimaryRoute? {
    switch kind {
    case .needsPermission: return .statusPage
    case .failed, .off: return .start
    case .versionMismatch: return .restart
    default: return nil
    }
}

// MARK: - Маркер состояния

/// Маркер слева от заголовка: 7×7 в 16 px от края, всегда на одном месте.
/// Меняется только форма и движение — поэтому переключение состояний не
/// «дёргает» сайдбар.
final class ServiceStatusMarkerView: NSView {
    enum Shape: Equatable {
        case dot(NSColor)          // 1 · готово: залитый круг
        case wave(slow: Bool)      // 2–6 · идёт работа: пять столбиков
        case hollowSquare          // 7 · нужен человек: пустой квадрат
        case filledSquare(NSColor) // 8 · встало: залитый
        case hollowRing            // 9 · выключено: пустое кольцо
    }

    var shape: Shape = .dot(SD.C.positive) {
        didSet { if shape != oldValue { rebuild() } }
    }

    /// В подвале окна маркер 7×7, в шапке панели — 8×8 (макет 8a и 8b).
    var markerSize: CGFloat = 7 {
        didSet { if markerSize != oldValue { invalidateIntrinsicContentSize(); rebuild() } }
    }

    private var bars: [NSView] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        // Волне нужно 5 столбиков по 2 px с зазором 1,5 — 17,5 в ширину и 11 в
        // высоту. Остальные формы — ровно 7×7 из макета: если дать им высоту
        // волны, круг и квадрат растянутся в овал и прямоугольник.
        if case .wave = shape { return NSSize(width: 17.5, height: 11) }
        return NSSize(width: markerSize, height: markerSize)
    }

    private func rebuild() {
        bars.forEach { $0.removeFromSuperview() }
        bars = []
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        layer?.backgroundColor = nil
        layer?.borderWidth = 0
        layer?.cornerRadius = 0
        invalidateIntrinsicContentSize()

        switch shape {
        case .dot(let color):
            layer?.cornerRadius = markerSize / 2
            layer?.backgroundColor = resolvedCGColor(color)
        case .hollowSquare:
            layer?.cornerRadius = 1.5
            layer?.borderWidth = 1.5
            layer?.borderColor = resolvedCGColor(SD.C.ink)
        case .filledSquare(let color):
            layer?.cornerRadius = 1.5
            layer?.backgroundColor = resolvedCGColor(color)
        case .hollowRing:
            layer?.cornerRadius = markerSize / 2
            layer?.borderWidth = 1.5
            layer?.borderColor = resolvedCGColor(SD.C.subtle)
        case .wave(let slow):
            buildWave(slow: slow)
        }
    }

    /// Пять столбиков, дышащих на месте: scaleY 0,3 → 1 за 0,9 с (или 1,62 с
    /// для обновления), ease-in-out, alternate, сдвиг по столбикам 0,08 с.
    /// По горизонтали ничего не едет — волна дышит, а не бежит.
    private func buildWave(slow: Bool) {
        let duration = slow ? 1.62 : 0.9
        let step = slow ? 0.14 : 0.08
        for index in 0..<5 {
            let bar = NSView()
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 1
            bar.layer?.backgroundColor = resolvedCGColor(SD.C.voice)
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
            NSLayoutConstraint.activate([
                bar.widthAnchor.constraint(equalToConstant: 2),
                bar.heightAnchor.constraint(equalToConstant: 11),
                bar.centerYAnchor.constraint(equalTo: centerYAnchor),
                bar.leadingAnchor.constraint(equalTo: leadingAnchor,
                                             constant: CGFloat(index) * 3.5),
            ])
            bars.append(bar)

            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                // Reduce Motion: волна замирает в среднем кадре — остаются
                // цвет и текст, которых достаточно.
                bar.layer?.transform = CATransform3DMakeScale(1, 0.65, 1)
                continue
            }
            let animation = CABasicAnimation(keyPath: "transform.scale.y")
            animation.fromValue = 0.3
            animation.toValue = 1.0
            animation.duration = duration
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.timeOffset = Double(index) * step
            bar.layer?.add(animation, forKey: "wave")
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rebuild()
    }
}

/// Полоса засечек для проверки файлов: 21 деление, из них закрашено столько,
/// сколько файлов проверено. Проценты здесь ничего не добавляют — «17 из 21»
/// человек понимает сразу.
final class ServiceStatusTicksView: NSView {
    var done: Int = 0 { didSet { needsDisplay = true } }
    var total: Int = 21 { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 5) }

    override func draw(_ dirtyRect: NSRect) {
        guard total > 0 else { return }
        let gap: CGFloat = 2.95
        let width = (bounds.width - gap * CGFloat(total - 1)) / CGFloat(total)
        guard width > 0 else { return }
        for index in 0..<total {
            let x = CGFloat(index) * (width + gap)
            let filled = index < done
            (filled ? SD.C.voice : SD.C.hairline).setFill()
            NSBezierPath(rect: NSRect(x: x, y: 0, width: width, height: bounds.height)).fill()
        }
    }
}

/// Сплошная полоса загрузки. Растёт только вперёд: полоса, которая может
/// отступить, читается как ошибка.
final class ServiceStatusProgressView: NSView {
    private var shown: Double = 0
    var fraction: Double = 0 {
        didSet {
            shown = max(shown, min(max(fraction, 0), 1))
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 5) }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        SD.C.hairline.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard shown > 0 else { return }
        SD.C.voice.setFill()
        let filled = NSRect(x: 0, y: 0, width: bounds.width * CGFloat(shown), height: bounds.height)
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}

/// Подложка подвала. Заливка нужна ровно одному состоянию — отказу, — но
/// рисовать её приходится своим слоем: обычный NSView отдаёт `layer` без
/// разрешения перекрашиваться под сменой темы.
final class ServiceStatusFooterView: NSView {
    var fill: NSColor = .clear {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard fill != .clear else { return }
        fill.setFill()
        dirtyRect.fill()
    }
}

/// Рендер всех десяти состояний подвала — иначе проверить их нечем:
/// большинство в обычной жизни либо не наступают, либо длятся полсекунды.
@MainActor
func exportServiceStatusPreviews(to directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let kinds: [(String, ServiceStatusKind)] = [
        ("1-ready", .ready(latencyMilliseconds: 180)),
        ("1a-ready-model-downloading",
         .ready(latencyMilliseconds: 180,
                modelUpdate: SpeechModelUpdateStatus(previousModelName: "Parakeet TDT v3",
                                                     phase: .downloading, fraction: 0.34))),
        ("1b-ready-model-waiting",
         .ready(latencyMilliseconds: 180,
                modelUpdate: SpeechModelUpdateStatus(previousModelName: "Parakeet TDT v3",
                                                     phase: .waitingForIdle, fraction: nil))),
        ("1c-ready-model-retrying",
         .ready(latencyMilliseconds: 180,
                modelUpdate: SpeechModelUpdateStatus(previousModelName: "Parakeet TDT v3",
                                                     phase: .retrying, fraction: nil))),
        ("1d-ready-model-failed",
         .ready(latencyMilliseconds: 180,
                modelUpdate: SpeechModelUpdateStatus(previousModelName: "Parakeet TDT v3",
                                                     phase: .failedToLoad, fraction: nil))),
        ("2-starting", .starting),
        ("3-verifying", .verifying(done: 17, total: 21)),
        ("4-downloading", .downloading(fraction: 0.69, files: 12, totalFiles: 21)),
        ("5-warmup", .warmingUp),
        ("6-updating", .updating),
        ("7-permission", .needsPermission(name: "Микрофон")),
        ("8-failed", .failed),
        ("8a-no-microphone", .noMicrophone),
        ("9-off", .off),
        ("10-paused", .paused),
    ]

    // Обе локали: длинная английская подпись в 188 pt ведёт себя иначе.
    let settings = Settings.shared
    let savedLanguage = settings.interfaceLanguage
    defer { settings.interfaceLanguage = savedLanguage }
    var exported = 0
    for (language, prefix) in [(InterfaceLanguage.russian, ""), (.english, "en-")] {
        settings.interfaceLanguage = language
        for (suffix, appearanceName) in [("light", NSAppearance.Name.aqua),
                                         ("dark", NSAppearance.Name.darkAqua)] {
            for (name, kind) in kinds {
                let panel = DictorControlPanelApp()
                let view = panel.serviceStatusFooterPreview(for: kind, language: language)
                // Ширина сайдбара из макета — 220. Фон обязателен: подвал сам по
                // себе прозрачный, и без бумаги сайдбара тёмная тема снималась бы
                // светлым текстом на белом.
                let host = PaperBackgroundView(frame: NSRect(x: 0, y: 0, width: 220, height: 110))
                host.appearance = NSAppearance(named: appearanceName)
                host.fill = SD.C.sidebarPaper
                view.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(view)
                NSLayoutConstraint.activate([
                    view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                    view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                    view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                ])
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let data = rep.representation(using: .png, properties: [:]) else { continue }
                try data.write(to: directory.appendingPathComponent("status-\(prefix)\(name)-\(suffix).png"))
                exported += 1
            }
        }
    }
    log("service status previews exported: \(exported) → \(directory.path)")
}
