import Foundation

// Синхронизация словаря через файл: что служба знает о файле и что из этого
// следует. Таймер, чтение в фоне и окна с ошибками — в AppCorrectionSync.swift.
//
// Главное правило: слово человека не пропадает молча. Файл и словарь этого Mac
// сводятся всегда втроём, с тем, что лежало в файле в прошлый раз («база»):
// только она отличает «слово удалили на другом Mac» от «слово добавили здесь».
// Раньше база жила в памяти, и после каждого запуска одна сторона целиком
// затирала другую. Базы нет — берётся объединение.
//
// Что это правило не покрывает: два Mac правили словарь без связи друг с
// другом, и облако положило файл одного поверх файла другого. База тут уже
// новая, поэтому слово из затёртого файла выглядит удалённым на другом Mac.

/// База, пережившая перезапуск. Путь хранится вместе с ней: база одного файла
/// для другого — выдумка, по которой слияние удалило бы чужие слова.
struct CorrectionSyncBaseline: Codable, Equatable {
    let path: String
    let corrections: [TranscriptCorrection]
}

/// Одинаковые записи в разном порядке — один и тот же словарь. Сравнение по
/// порядку гоняло бы файл между двумя Mac бесконечно: каждый дописывал бы свой.
func sameTranscriptCorrections(_ lhs: [TranscriptCorrection], _ rhs: [TranscriptCorrection]) -> Bool {
    func bySource(_ list: [TranscriptCorrection]) -> [String: TranscriptCorrection] {
        Dictionary(list.map { (normalizedTranscriptCorrectionSource($0.source), $0) },
                   uniquingKeysWith: { _, last in last })
    }
    return lhs.count == rhs.count && bySource(lhs) == bySource(rhs)
}

enum CorrectionSyncReconciliation: Equatable {
    /// `needsWriteBack` — в файле нет чего-то, что есть здесь.
    case merged([TranscriptCorrection], needsWriteBack: Bool, conflicts: Int)
    /// Вместе слов больше предела: любая запись кого-нибудь выбросила бы.
    case overLimit(Int)
}

/// Файл прочитан — что должно стать словарём.
///
/// Одно и то же слово, исправленное по-разному, берётся из файла; удалённое
/// на одной стороне и исправленное на другой — остаётся.
func reconciledCorrectionsForSync(base: [TranscriptCorrection]?,
                                  local: [TranscriptCorrection],
                                  remote: [TranscriptCorrection]) -> CorrectionSyncReconciliation {
    let local = normalizedTranscriptCorrections(local)
    let remote = normalizedTranscriptCorrections(remote)
    var merged: [TranscriptCorrection]
    var conflicts = 0
    if let base {
        let merge = mergedTranscriptCorrectionsForSync(base: base, local: local, remote: remote)
        merged = merge.corrections
        conflicts = merge.conflictingSources.count
        // Слияние выбрасывает спорные записи из результата — возвращаем их.
        for source in merge.conflictingSources {
            let key = normalizedTranscriptCorrectionSource(source)
            let matches: (TranscriptCorrection) -> Bool = {
                normalizedTranscriptCorrectionSource($0.source) == key
            }
            if let kept = remote.first(where: matches) ?? local.first(where: matches) {
                merged.append(kept)
            }
        }
    } else {
        merged = transcriptCorrections(afterApplying: remote, to: local, mode: .merge)
    }
    if sameTranscriptCorrections(merged, remote) {
        return .merged(remote, needsWriteBack: false, conflicts: conflicts)
    }
    guard merged.count <= MAX_TRANSCRIPT_CORRECTIONS else { return .overLimit(merged.count) }
    return .merged(merged, needsWriteBack: true, conflicts: conflicts)
}

enum CorrectionSyncWritePlan: Equatable {
    case writeDirectly
    case mergeFirst
    /// Что в файле — неизвестно: писать поверх нельзя, сначала прочитать.
    case reconcileFirst
}

/// `current` вычисляется последним и только когда есть с чем сравнить: ради
/// него файл открывают и читают целиком, а зовут это с главного потока. Файл,
/// который iCloud ещё не скачал, держал бы его, пока не скачает, — без клавиш
/// и капсулы.
func correctionSyncWritePlan(fileMayExist: Bool,
                             known: CorrectionSyncFileFingerprint?,
                             current: @autoclosure () -> CorrectionSyncFileFingerprint?)
    -> CorrectionSyncWritePlan {
    guard fileMayExist else { return .writeDirectly }
    guard let known, let current = current() else { return .reconcileFirst }
    return known == current ? .writeDirectly : .mergeFirst
}

/// «Файла нет» — только твёрдое ENOENT. Нет прав, отвалился диск — это «не
/// знаем». Ещё не скачанный файл iCloud на старых системах лежит под именем
/// «.имя.icloud»: он есть, хотя по своему пути не находится.
func correctionSyncFileMayExist(at url: URL) -> Bool {
    func isMissing(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) != 0 && errno == ENOENT
    }
    let placeholder = url.deletingLastPathComponent()
        .appendingPathComponent(".\(url.lastPathComponent).icloud")
    return !isMissing(url.path) || !isMissing(placeholder.path)
}

/// По чему одну и ту же ошибку записи узнают при повторе. Полный текст не
/// годится: в нём адрес вложенной ошибки, новый на каждую попытку.
func correctionSyncErrorKey(_ error: Error) -> String {
    let error = error as NSError
    return "\(error.domain) \(error.code)"
}

struct CorrectionSyncState {
    enum LoadOutcome: Equatable {
        case applied(needsWriteBack: Bool, conflicts: Int)
        case overLimit(Int)
    }

    enum WriteOutcome: Equatable {
        case written(Int)
        case reconcileFirst
        case conflict([String])
        case overLimit(Int)
    }

    /// Файл, к которому относится всё остальное.
    let path: String
    private(set) var fingerprint: CorrectionSyncFileFingerprint?
    /// Что лежало в файле с этим отпечатком. `nil` — неизвестно, и это не то
    /// же самое, что пустой список.
    private(set) var baseline: [TranscriptCorrection]?
    /// Словарь, каким служба видела его в последний раз. Отличает правку из
    /// окна от списка, который сюда положила сама синхронизация: без отметки
    /// полученное из файла тут же уходило обратно в файл.
    private(set) var seen: [TranscriptCorrection]?

    init(path: String = "", stored: CorrectionSyncBaseline? = nil) {
        self.path = path
        if !path.isEmpty, let stored, stored.path == path {
            baseline = normalizedTranscriptCorrections(stored.corrections)
        }
    }

    var storedBaseline: CorrectionSyncBaseline? {
        baseline.map { CorrectionSyncBaseline(path: path, corrections: $0) }
    }

    mutating func markSeen(_ corrections: [TranscriptCorrection]) {
        if seen != corrections { seen = corrections }
    }

    /// Тик наблюдателя настроек: словарь изменил кто-то кроме службы, и его
    /// пора отправить в файл. Отметка ставится до записи: запись может слить
    /// словарь с файлом и тогда отметит уже слитый список.
    mutating func noticesEdit(in current: [TranscriptCorrection]) -> Bool {
        let isEdit = seen != nil && seen != current
        markSeen(current)
        return isEdit
    }

    /// Правка, которая до файла не дошла: запись не удалась или служба
    /// перезапустилась раньше.
    func hasUnsentChanges(local: [TranscriptCorrection]) -> Bool {
        guard let baseline else { return false }
        return !sameTranscriptCorrections(normalizedTranscriptCorrections(local), baseline)
    }

    /// Файл прочитан. `local == nil` — словарь этого Mac не читается: тогда
    /// файл его восстанавливает, а не наоборот.
    ///
    /// Базой становится содержимое файла, а не итог слияния: если обратная
    /// запись не удастся, свои слова так и останутся «не отправленными».
    /// `store` сохраняет словарь и возвращает его таким, каким он сохранился.
    mutating func apply(loaded remote: [TranscriptCorrection],
                        fingerprint: CorrectionSyncFileFingerprint,
                        local: [TranscriptCorrection]?,
                        store: ([TranscriptCorrection]) throws -> [TranscriptCorrection]) throws -> LoadOutcome {
        switch reconciledCorrectionsForSync(base: local == nil ? nil : baseline,
                                            local: local ?? [], remote: remote) {
        case .overLimit(let count):
            return .overLimit(count)
        case .merged(let corrections, let needsWriteBack, let conflicts):
            if corrections != local { markSeen(try store(corrections)) }
            self.fingerprint = fingerprint
            baseline = normalizedTranscriptCorrections(remote)
            return .applied(needsWriteBack: needsWriteBack, conflicts: conflicts)
        }
    }

    /// Отправить словарь этого Mac в файл. `readFingerprint` подменяет только
    /// самотест: он проверяет, что непрочитанный файл здесь не открывают.
    mutating func write(local: [TranscriptCorrection],
                        to url: URL,
                        readFingerprint: (URL) -> CorrectionSyncFileFingerprint? = {
                            correctionSyncFingerprint(for: $0)
                        },
                        store: ([TranscriptCorrection]) throws -> [TranscriptCorrection]) throws -> WriteOutcome {
        var corrections = normalizedTranscriptCorrections(local)
        switch correctionSyncWritePlan(fileMayExist: correctionSyncFileMayExist(at: url),
                                       known: fingerprint,
                                       current: readFingerprint(url)) {
        case .reconcileFirst:
            return .reconcileFirst
        case .mergeFirst:
            guard let baseline else { return .reconcileFirst }
            let merge = mergedTranscriptCorrectionsForSync(
                base: baseline,
                local: corrections,
                remote: try TranscriptCorrectionsTransfer.read(from: url))
            guard merge.conflictingSources.isEmpty else { return .conflict(merge.conflictingSources) }
            // Обрезать до предела нельзя: лишнее пропало бы из файла, а
            // следом и с другого Mac.
            guard merge.corrections.count <= MAX_TRANSCRIPT_CORRECTIONS else {
                return .overLimit(merge.corrections.count)
            }
            if merge.corrections != corrections {
                corrections = merge.corrections
                markSeen(try store(corrections))
            }
        case .writeDirectly:
            break
        }

        let writtenData = try TranscriptCorrectionsTransfer.write(corrections, to: url)
        // Отпечаток — от записанных байтов, а не от перечитанного файла: если
        // облако подменит его в этот миг, чужая правка сошла бы за нашу.
        fingerprint = correctionSyncFingerprint(forWrittenData: writtenData, at: url)
        baseline = corrections
        return .written(corrections.count)
    }
}

extension Settings {
    private static let keyCorrectionSyncBaseline = "transcript_corrections_sync_baseline_v1"

    var correctionSyncBaseline: CorrectionSyncBaseline? {
        get {
            defaults.data(forKey: Self.keyCorrectionSyncBaseline)
                .flatMap { try? JSONDecoder().decode(CorrectionSyncBaseline.self, from: $0) }
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                // Не записалась — пусть не будет никакой: без базы берётся
                // объединение, а по устаревшей слияние удалило бы живое слово.
                defaults.removeObject(forKey: Self.keyCorrectionSyncBaseline)
                return
            }
            defaults.set(data, forKey: Self.keyCorrectionSyncBaseline)
        }
    }
}
