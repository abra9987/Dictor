import Foundation

extension Settings {
    var recentTranscriptLimit: RecentTranscriptLimit {
        get {
            parseRecentTranscriptLimit(storedValue: defaults.object(forKey: Self.keyRecentTranscripts))
                ?? DEFAULT_RECENT_TRANSCRIPT_LIMIT
        }
        set {
            // Запоминаем последний ненулевой выбор, чтобы выключение и
            // повторное включение истории возвращали ту же длину списка
            // в меню-баре, а не молча подменяли её десяткой.
            if newValue != .off {
                defaults.set(newValue.rawValue, forKey: Self.keyPreferredRecentTranscripts)
            }
            defaults.set(newValue.rawValue, forKey: Self.keyRecentTranscripts)
        }
    }

    /// Длина списка в меню-баре, к которой возвращаемся при включении
    /// истории обратно.
    var preferredRecentTranscriptLimit: RecentTranscriptLimit {
        let stored = parseRecentTranscriptLimit(
            storedValue: defaults.object(forKey: Self.keyPreferredRecentTranscripts))
        guard let stored, stored != .off else { return DEFAULT_RECENT_TRANSCRIPT_LIMIT }
        return stored
    }

    var recentTranscriptHistory: [String] {
        get {
            let stored = defaults.stringArray(forKey: Self.keyRecentTranscriptHistory) ?? []
            return Array(
                stored.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .prefix(TRANSCRIPT_HISTORY_ARCHIVE_MAX_ENTRIES)
            )
        }
        set {
            let cleaned = Array(
                newValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .prefix(TRANSCRIPT_HISTORY_ARCHIVE_MAX_ENTRIES)
            )
            if cleaned.isEmpty {
                defaults.removeObject(forKey: Self.keyRecentTranscriptHistory)
            } else {
                defaults.set(cleaned, forKey: Self.keyRecentTranscriptHistory)
            }
            defaults.removeObject(forKey: Self.keyRecentTranscriptEntries)
        }
    }

    /// Сырые байты архива истории — как лежат в defaults. Для дешёвого ответа
    /// на «изменилось ли снаружи»: сравнить Data — это memcmp, а декодировать
    /// до 10 000 записей каждую секунду наблюдателя настроек — нет.
    var recentTranscriptEntriesStoredData: Data? {
        defaults.data(forKey: Self.keyRecentTranscriptEntries)
    }

    /// Архив на месте, но не разбирается. Чтение в этом случае отвечает
    /// пустым списком, и запись поверх него стёрла бы тысячи диктовок одной
    /// новой — поэтому такой архив не трогает никто, кроме «Стереть историю».
    func storedHistoryIsUnreadable() -> Bool {
        guard defaults.object(forKey: Self.keyRecentTranscriptEntries) != nil else { return false }
        guard let data = recentTranscriptEntriesStoredData else { return true }
        historyCacheLock.lock()
        let isDecoded = historyCache?.data == data
        historyCacheLock.unlock()
        return !isDecoded
            && (try? JSONDecoder().decode([TranscriptHistoryEntry].self, from: data)) == nil
    }

    /// Новая диктовка в «Историю» не попадёт: её выключили или архив не
    /// читается. Один ответ на всех, кто решает, куда деть текст и что о нём
    /// сказать: по одной настройке обещали «Историю», где текста нет.
    func historyKeepsNothing() -> Bool {
        recentTranscriptLimit == .off || storedHistoryIsUnreadable()
    }

    var recentTranscriptEntries: [TranscriptHistoryEntry] {
        get {
            if let data = defaults.data(forKey: Self.keyRecentTranscriptEntries) {
                // Закреплённые участвуют в ограничении архива, поэтому они —
                // такая же часть ключа, как сами байты.
                let pinned = pinnedTranscripts
                historyCacheLock.lock()
                let cached = historyCache
                historyCacheLock.unlock()
                if let cached, cached.data == data, cached.pinned == pinned {
                    return cached.entries
                }
                if let decoded = try? JSONDecoder().decode([TranscriptHistoryEntry].self, from: data) {
                    let cleaned = decoded.compactMap { entry -> TranscriptHistoryEntry? in
                        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return nil }
                        return TranscriptHistoryEntry(
                            text: text,
                            transcriptionDurationSeconds: entry.transcriptionDurationSeconds,
                            asrTiming: entry.asrTiming,
                            createdAt: entry.createdAt
                        )
                    }
                    let entries = limitedTranscriptHistoryArchive(cleaned, pinned: Set(pinned))
                    historyCacheLock.lock()
                    historyCache = (data, pinned, entries)
                    historyCacheLock.unlock()
                    return entries
                }
            }

            return recentTranscriptHistory.map { TranscriptHistoryEntry(text: $0) }
        }
        set {
            let cleaned = limitedTranscriptHistoryArchive(
                newValue.compactMap { entry -> TranscriptHistoryEntry? in
                    let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return TranscriptHistoryEntry(
                        text: text,
                        transcriptionDurationSeconds: entry.transcriptionDurationSeconds,
                        asrTiming: entry.asrTiming,
                        createdAt: entry.createdAt
                    )
                },
                pinned: Set(pinnedTranscripts)
            )

            guard !cleaned.isEmpty else {
                defaults.removeObject(forKey: Self.keyRecentTranscriptEntries)
                defaults.removeObject(forKey: Self.keyRecentTranscriptHistory)
                return
            }

            guard !storedHistoryIsUnreadable() else {
                log("history: the stored archive can't be read, left as it is")
                return
            }
            guard let data = try? JSONEncoder().encode(cleaned) else { return }
            defaults.set(data, forKey: Self.keyRecentTranscriptEntries)
            // Строковое зеркало архива больше не пишется. Оно дублировало
            // каждый текст вторым ключом — вдвое больше данных на запись при
            // каждой диктовке — ради версий, которые не знали архива с
            // метками времени. Оставшееся от них зеркало убирается: иначе в
            // настройках лежала бы устаревшая копия текстов.
            if defaults.object(forKey: Self.keyRecentTranscriptHistory) != nil {
                defaults.removeObject(forKey: Self.keyRecentTranscriptHistory)
            }
            // Следующее чтение увидит ровно эти байты — разбирать их заново
            // незачем: разобранный вид у нас в руках.
            let pinned = pinnedTranscripts
            historyCacheLock.lock()
            historyCache = (data, pinned, cleaned)
            historyCacheLock.unlock()
        }
    }

    /// Новая диктовка в начало архива. Возвращает архив, который теперь лежит
    /// в хранилище, или `nil`, если записать не вышло.
    ///
    /// Перекодировать ради одной записи все остальные — это десятки
    /// миллисекунд на главном потоке после каждой диктовки. Дописывается
    /// только к байтам, которые мы сами только что разобрали; во всех прочих
    /// случаях — пусто, предел достигнут, байты незнакомые или их успело
    /// сменить окно — архив пишется целиком.
    func prependTranscriptEntry(_ entry: TranscriptHistoryEntry) -> [TranscriptHistoryEntry]? {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let added = TranscriptHistoryEntry(
            text: text,
            transcriptionDurationSeconds: entry.transcriptionDurationSeconds,
            asrTiming: entry.asrTiming,
            createdAt: entry.createdAt)
        // Чтение проверяет байты и кладёт разобранный вид в кэш.
        _ = recentTranscriptEntries
        historyCacheLock.lock()
        let cached = historyCache
        historyCacheLock.unlock()
        guard let cached,
              cached.entries.count < TRANSCRIPT_HISTORY_ARCHIVE_MAX_ENTRIES,
              let data = historyArchiveData(prepending: added, to: cached.data),
              // Последняя сверка — с диска и прямо перед записью: удалённое
              // или стёртое в окне не должно вернуться.
              refreshFromDisk(), recentTranscriptEntriesStoredData == cached.data else {
            recentTranscriptEntries = [added] + recentTranscriptEntries
            return storedHistoryIsUnreadable() ? nil : recentTranscriptEntries
        }
        defaults.set(data, forKey: Self.keyRecentTranscriptEntries)
        // Как и в обычной записи: рядом с архивом строкового зеркала нет.
        if defaults.object(forKey: Self.keyRecentTranscriptHistory) != nil {
            defaults.removeObject(forKey: Self.keyRecentTranscriptHistory)
        }
        let entries = [added] + cached.entries
        historyCacheLock.lock()
        historyCache = (data, cached.pinned, entries)
        historyCacheLock.unlock()
        return entries
    }

    /// Диктовка, спасённая после сбоя, встаёт на место по времени: архив идёт
    /// от новых к старым, и утренняя запись над вечерней сбивала бы «Недавнее»
    /// и «только что». Обычной записи дату не сверяем — часы могли перевести
    /// назад, а она всё равно последняя.
    func insertRecoveredTranscriptEntry(_ entry: TranscriptHistoryEntry) -> [TranscriptHistoryEntry]? {
        let spokenAt = entry.createdAt ?? Date()
        var entries = recentTranscriptEntries
        let index = entries.firstIndex { ($0.createdAt ?? .distantPast) <= spokenAt } ?? entries.endIndex
        guard index > 0 else { return prependTranscriptEntry(entry) }
        entries.insert(entry, at: index)
        recentTranscriptEntries = entries
        return storedHistoryIsUnreadable() ? nil : recentTranscriptEntries
    }

    var dailyDictationUsage: [DailyDictationUsage] {
        get {
            guard let data = defaults.data(forKey: Self.keyDailyDictationUsage),
                  let decoded = try? JSONDecoder().decode([DailyDictationUsage].self, from: data) else {
                return []
            }
            return mergedDailyDictationUsage(decoded)
        }
        set {
            let cleaned = mergedDailyDictationUsage(newValue)
            guard !cleaned.isEmpty else {
                defaults.removeObject(forKey: Self.keyDailyDictationUsage)
                return
            }
            if let data = try? JSONEncoder().encode(cleaned) {
                defaults.set(data, forKey: Self.keyDailyDictationUsage)
            }
        }
    }

    var didImportDictationUsageLog: Bool {
        get { defaults.bool(forKey: Self.keyDidImportDictationUsageLog) }
        set { defaults.set(newValue, forKey: Self.keyDidImportDictationUsageLog) }
    }
}
