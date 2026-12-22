import AppKit

// Починка разрешений.
//
// Классическая жалоба: «я всё выдал, а оно всё равно просит». Причин ровно
// три, и человеку снаружи они неразличимы:
//
//  1. Разрешение выдано другой копии приложения. Запущенное с образа
//     приложение macOS подменяет одноразовой копией, и тумблер в системных
//     настройках включается для неё. Закрыто в 1.0.1 (InstallLocation), но
//     у тех, кто уже успел так поставить, запись осталась.
//  2. Мониторинг ввода кешируется процессом. `CGPreflightListenEventAccess()`
//     запоминает ответ на весь срок жизни процесса: тумблер уже включён, а
//     служба до перезапуска продолжает считать, что доступа нет. Это видно
//     по расхождению — панель настроек говорит «выдано», а агент в своём
//     статусе всё ещё числит разрешение недостающим.
//  3. В TCC осталась запись по старой подписи. Лечится `tccutil reset`
//     и повторным запросом.
//
// Диагностика различает эти случаи и чинит каждый своим способом, вместо
// того чтобы оставлять человека наедине с бесконечным «grant access».

enum PermissionDiagnosis: Equatable {
    /// Выдано и в панели, и в службе.
    case granted
    /// Панель видит разрешение, а служба — нет: она запустилась раньше выдачи.
    case staleInAgent
    /// Не выдано.
    case missing
}

struct PermissionsReport {
    var rows: [(permission: Permission, diagnosis: PermissionDiagnosis)]
    var bundlePath: String
    var isInstalledInApplications: Bool
    var agentRunning: Bool

    var needsAgentRestart: Bool {
        rows.contains { $0.diagnosis == .staleInAgent }
    }
}

/// Что из разрешений выдано на самом деле.
///
/// Ответ про мониторинг ввода процесс может помнить с самого запуска (причина
/// 2 выше), поэтому у двух процессов ответы расходятся. Верим тому, кто
/// запустился позже: после перезапуска службы это она, а не открытое окно.
func effectivePermissions(seenHere: Set<Permission>, serviceMissing: [String]?,
                          serviceIsNewer: Bool) -> Set<Permission> {
    guard serviceIsNewer, let serviceMissing,
          !serviceMissing.contains(Permission.inputMonitoring.rawValue) else { return seenHere }
    return seenHere.union([.inputMonitoring])
}

/// Когда запустился процесс, в секундах Unix. `nil` — процесса нет.
func processStartTime(pid: Int32) -> TimeInterval? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
}

/// Через сколько после «Разрешить» предложить перезапуск. Раньше — человек ещё
/// ищет тумблер в Системных настройках.
let PERMISSION_RESTART_OFFER_SECONDS: TimeInterval = 10

/// Сколько служба может отставать: сама она перечитывает разрешения раз в две
/// секунды, и предлагать перезапуск раньше незачем.
let SERVICE_PERMISSION_LAG_SECONDS: TimeInterval = 5

/// Обратный случай: окно выданное уже видит, а служба помнит старый ответ —
/// macOS перезапустила только окно. Хоткей при этом молчит. Пока модель
/// грузится, служба обновляет свой список лишь от случая к случаю, а
/// перезапуск оборвал бы загрузку — ждём готовой модели.
func serviceMissesInputMonitoring(seenHere: Set<Permission>, serviceMissing: [String]?,
                                  serviceAlive: Bool, modelReady: Bool) -> Bool {
    guard serviceAlive, modelReady, let serviceMissing else { return false }
    let input = Permission.inputMonitoring
    return seenHere.contains(input) && serviceMissing.contains(input.rawValue)
}

/// Пора ли предложить перезапуск диктовки: служба всё не замечает выданного
/// или мониторинг ввода просили, а окно его не видит, хотя тумблер, возможно,
/// уже включён.
func shouldOfferPermissionRestart(granted: Set<Permission>, askedAt: Date?,
                                  serviceMissesSince: Date?, now: Date) -> Bool {
    if let serviceMissesSince {
        return now.timeIntervalSince(serviceMissesSince) >= SERVICE_PERMISSION_LAG_SECONDS
    }
    guard let askedAt, !granted.contains(.inputMonitoring) else { return false }
    return now.timeIntervalSince(askedAt) >= PERMISSION_RESTART_OFFER_SECONDS
}

@MainActor
enum PermissionsDoctor {
    /// Разрешения с поправкой на то, что видит более свежая служба.
    static func grantedNow() -> Set<Permission> {
        let runtime = AgentRuntimeStateStore.read()
        let serviceStart = runtime.flatMap { processStartTime(pid: $0.pid) }
        let ownStart = processStartTime(pid: getpid())
        return effectivePermissions(
            seenHere: Set(Permission.allCases.filter { Permissions.isGranted($0) }),
            serviceMissing: runtime?.missingPermissions,
            serviceIsNewer: serviceStart.flatMap { service in ownStart.map { service > $0 } } ?? false)
    }

    /// Служба работает, но мониторинга ввода не видит, хотя окно видит.
    static func serviceMissesInput() -> Bool {
        let runtime = AgentRuntimeStateStore.read()
        return serviceMissesInputMonitoring(
            seenHere: Set(Permission.allCases.filter { Permissions.isGranted($0) }),
            serviceMissing: runtime?.missingPermissions,
            serviceAlive: DictorAgentService.isAgentAliveByRuntimeState(),
            modelReady: runtime?.speechModelReady ?? false)
    }

    static func report() -> PermissionsReport {
        let runtime = AgentRuntimeStateStore.read()
        // Агент пишет сюда то, чего не хватает с его точки зрения. Именно
        // расхождение с нашей и ловит закешированный ответ системы.
        let agentMissing = Set(runtime?.missingPermissions ?? [])
        let agentRunning = DictorAgentService.isAgentRunning()

        let granted = grantedNow()
        let rows = Permission.allCases.map { permission -> (Permission, PermissionDiagnosis) in
            guard granted.contains(permission) else { return (permission, .missing) }
            // Пока служба не запущена, сравнивать не с чем — верим панели.
            if agentRunning, agentMissing.contains(permission.rawValue) {
                return (permission, .staleInAgent)
            }
            return (permission, .granted)
        }

        return PermissionsReport(
            rows: rows,
            bundlePath: InstallLocation.current.path,
            isInstalledInApplications: InstallLocation.isInstalled,
            agentRunning: agentRunning)
    }

    /// Человеческое объяснение состояния одной строки.
    static func explain(_ diagnosis: PermissionDiagnosis,
                        language: InterfaceLanguage) -> String {
        func t(_ russian: String, _ english: String) -> String {
            localizedText(russian, english, language: language)
        }
        switch diagnosis {
        case .granted:
            return t("Выдано", "Granted")
        case .staleInAgent:
            return t("Выдано, но служба ещё не увидела", "Granted, service has not picked it up")
        case .missing:
            return t("Не выдано", "Not granted")
        }
    }

    /// Что именно делает кнопка починки, словами и заранее — чтобы нажатие
    /// не было прыжком в темноту.
    static func repairPlan(_ report: PermissionsReport,
                           language: InterfaceLanguage) -> [String] {
        func t(_ russian: String, _ english: String) -> String {
            localizedText(russian, english, language: language)
        }
        var steps: [String] = []

        if !report.isInstalledInApplications {
            // Путь — единственное «слово» без пробелов на всю строку. Ставим
            // после слэшей нулевой пробел: перенос по словам тогда рвёт путь
            // по сегментам, а обычный текст вокруг остаётся целым.
            let shortPath = (report.bundlePath as NSString)
                .abbreviatingWithTildeInPath
                .replacingOccurrences(of: "/", with: "/\u{200B}")
            steps.append(t("Dictor запущен не из «Программ», а из \(shortPath). macOS привязывает разрешения к запущенной копии, поэтому выданное здесь не поможет установленной версии. Перенесите Dictor в «Программы» и выдайте заново.",
                           "Dictor is running outside Applications, from \(shortPath). macOS binds permissions to the running copy, so anything granted here will not help the installed version. Move Dictor to Applications and grant again."))
        }
        if report.needsAgentRestart {
            steps.append(t("Перезапустить службу диктовки — она проверяет доступ один раз при старте и держит ответ до конца работы.",
                           "Restart the dictation service — it checks access once at startup and keeps that answer for its lifetime."))
        }
        let missing = report.rows.filter { $0.diagnosis == .missing }.map(\.permission)
        if !missing.isEmpty {
            let names = missing.map {
                onboardingPermissionCopy($0, language: language).name
            }.joined(separator: ", ")
            steps.append(t("Сбросить запись macOS и запросить заново: \(names). Сброс нужен, если разрешение выдавалось прошлой сборке — система помнит её подпись.",
                           "Reset the macOS record and ask again: \(names). The reset matters when the permission was granted to an older build — the system remembers its signature."))
        }
        if steps.isEmpty {
            steps.append(t("Всё в порядке: все три разрешения выданы, и служба их видит.",
                           "Everything checks out: all three permissions are granted and the service sees them."))
        }
        return steps
    }
}
