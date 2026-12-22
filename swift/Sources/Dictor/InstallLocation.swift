//
// Где физически лежит запущенный бандл.
//
// Приложение, открытое двойным кликом прямо с .dmg (или из Загрузок под
// карантином), macOS запускает не по своему пути, а из одноразовой копии —
// App Translocation. Копия только для чтения и исчезает вместе с образом.
// Всё, что Dictor делает при первом запуске, к такому пути привязывать
// нельзя: LaunchAgent будет ссылаться на исчезнувший каталог, выданные
// разрешения на микрофон и мониторинг ввода достанутся копии-призраку,
// а образ перестанет извлекаться, потому что служба держит его занятым.
//

import AppKit

enum InstallLocation {
    static var current: URL { Bundle.main.bundleURL }

    static var isInstalled: Bool {
        current.resolvingSymlinksInPath().path == INSTALLED_APP_BUNDLE_PATH
    }

    /// Путь одноразовый: том только для чтения или каталог, который macOS
    /// подсунула вместо настоящего.
    static func isEphemeral(_ url: URL = current) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        if path.contains("/AppTranslocation/") { return true }
        if path.hasPrefix("/Volumes/") { return true }
        if let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true {
            return true
        }
        return false
    }

    enum MoveFailure: LocalizedError {
        case copyFailed(String)
        case launchFailed(String)

        var errorDescription: String? {
            switch self {
            case .copyFailed(let detail): return detail
            case .launchFailed(let detail): return detail
            }
        }
    }

    /// Копирует бандл в «Программы» и открывает уже установленную копию.
    /// Вызывающий обязан сразу завершить текущий процесс — дальше работает
    /// та копия, а не эта.
    static func moveToApplicationsAndRelaunch() throws {
        let source = current
        let target = URL(fileURLWithPath: INSTALLED_APP_BUNDLE_PATH)

        try replaceInstalledApp(at: target,
                                prepare: { try prepareCopy(of: source, at: $0) },
                                stopService: { DictorAgentService.stop() })

        let launch = DictorAgentService.run("/usr/bin/open", ["-n", target.path])
        guard launch.status == 0 else {
            throw MoveFailure.launchFailed(launch.output.isEmpty
                ? "open завершился с кодом \(launch.status)"
                : launch.output)
        }
    }
    /// Новая копия готовится рядом с установленной и встаёт на её место
    /// переименованием. Раньше старую удаляли до копирования: кончилось место
    /// или прервалось чтение образа — и на Mac не оставалось никакой.
    static func replaceInstalledApp(at target: URL,
                                    prepare: (URL) throws -> Void,
                                    stopService: () -> Void) throws {
        let files = FileManager.default
        let folder = target.deletingLastPathComponent()
        let tag = UUID().uuidString
        let staged = folder.appendingPathComponent(".Dictor-new-\(tag).app")
        let previous = folder.appendingPathComponent(".Dictor-old-\(tag).app")
        defer { try? files.removeItem(at: staged) }
        try prepare(staged)

        guard files.fileExists(atPath: target.path) else {
            try files.moveItem(at: staged, to: target)
            return
        }
        // Служба старой копии держит каталог и после подмены указывала бы в
        // никуда. Останавливаем её, только когда новая уже готова.
        stopService()
        try files.moveItem(at: target, to: previous)
        do {
            try files.moveItem(at: staged, to: target)
        } catch {
            try? files.moveItem(at: previous, to: target)
            throw error
        }
        try? files.removeItem(at: previous)
    }

    private static func prepareCopy(of source: URL, at staged: URL) throws {
        let copy = DictorAgentService.run("/usr/bin/ditto", [source.path, staged.path])
        guard copy.status == 0 else {
            throw MoveFailure.copyFailed(copy.output.isEmpty
                ? "ditto завершился с кодом \(copy.status)"
                : copy.output)
        }
        let signature = DictorAgentService.run("/usr/bin/codesign",
                                               ["--verify", "--deep", "--strict", staged.path])
        guard signature.status == 0 else {
            throw MoveFailure.copyFailed(signature.output.isEmpty
                ? "копия не прошла проверку подписи" : signature.output)
        }
        // Без снятия карантина macOS запустит установленную копию всё той же
        // одноразовой копией, и мы вернёмся ровно туда, откуда ушли.
        _ = DictorAgentService.run("/usr/bin/xattr",
                                   ["-dr", "com.apple.quarantine", staged.path])
    }
}

#if DEBUG
extension DictorSelfTest {
    static func testInstallKeepsTheOldAppUntilTheNewOneIsReady() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory
            .appendingPathComponent("dictor-install-test-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let target = folder.appendingPathComponent("Dictor.app", isDirectory: true)
        let mark = target.appendingPathComponent("version")
        func write(_ version: String, to app: URL) throws {
            try files.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(version.utf8).write(to: app.appendingPathComponent("version"))
        }
        func installed() -> String? { try? String(contentsOf: mark, encoding: .utf8) }
        var stops = 0

        try InstallLocation.replaceInstalledApp(at: target, prepare: { try write("1", to: $0) },
                                                stopService: { stops += 1 })
        try expect(installed(), equals: "1", "a first install puts the app in place")
        try expect(stops, equals: 0, "a first install has no service to stop")

        // Копирование сорвалось на половине.
        var failed = false
        do {
            try InstallLocation.replaceInstalledApp(at: target, prepare: {
                try write("half", to: $0)
                throw InstallLocation.MoveFailure.copyFailed("disk full")
            }, stopService: { stops += 1 })
        } catch { failed = true }
        try expect(failed, equals: true, "a failed copy must be reported")
        try expect(installed(), equals: "1", "a failed copy must leave the old app in place")
        try expect(stops, equals: 0, "a failed copy must leave the service running")

        // Готовой копии нет, хотя подготовка не пожаловалась: откат.
        failed = false
        do {
            try InstallLocation.replaceInstalledApp(at: target, prepare: { _ in }, stopService: { stops += 1 })
        } catch { failed = true }
        try expect(failed, equals: true, "a failed swap must be reported")
        try expect(installed(), equals: "1", "a failed swap must bring the old app back")

        try InstallLocation.replaceInstalledApp(at: target, prepare: { try write("2", to: $0) },
                                                stopService: { stops += 1 })
        try expect(installed(), equals: "2", "a good copy replaces the old app")
        try expect(try files.contentsOfDirectory(atPath: folder.path), equals: ["Dictor.app"],
                   "no staged or old copies may be left behind")
    }
}
#endif
