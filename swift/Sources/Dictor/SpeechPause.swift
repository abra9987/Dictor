import Foundation

// MARK: - Пауза в речи
//
// Решает, замолчал ли человек, по самому звуку записи. Нужна распознаванию
// на паузе (EarlyTranscription.swift): готовый текст можно вставить, только
// если после снимка действительно ничего не сказали.
//
// Порог считается от шума этой записи, а не берётся постоянным. Постоянный
// (0,003) на тихом микрофоне принимал за тишину негромкую речь, и пропадали
// целые концы фраз. Числа подобраны на 100
// записях владельца (14 декабря 2026). Повтор тех же записей этим кодом с
// тремя сдвигами опроса: 127 срабатываний, в трёх слова отличались от
// обычного распознавания, ни в одном слов не стало меньше.

enum SpeechPause {
    /// 20 мс при 16 кГц.
    static let frameSamples = 320
    /// Сколько тишины считается паузой: 15 кадров — 0,3 с.
    static let holdFrames = 15
    /// Речь — не меньше трёх громких кадров подряд. Щелчок клавиши, который
    /// есть в конце почти каждой записи, короче.
    static let speechRunFrames = 3
    /// Раньше полусекунды звука шум записи ещё не по чему оценивать.
    static let minimumSamples = 8_000

    /// Считаем RMS только до первого признака речи: после снимка может
    /// остаться ещё несколько минут, а для отказа хватит трёх кадров.
    private static func levels(_ samples: ArraySlice<Float>) -> some Sequence<Float> {
        stride(from: samples.startIndex, through: samples.endIndex - frameSamples,
               by: frameSamples).lazy.map { offset in
            var sum: Float = 0
            for index in offset..<(offset + frameSamples) {
                sum += samples[index] * samples[index]
            }
            let level = (sum / Float(frameSamples)).squareRoot()
            // Испорченный отсчёт — не тишина: сравнение с NaN всегда
            // ложно, и такой кадр сошёл бы за паузу.
            return level.isFinite ? level : .infinity
        }
    }

    /// Громче этого — речь. Пять уровней шума, но не выше доли громкой речи:
    /// в записи без единой паузы «шумом» оказалась бы сама речь.
    private static func threshold(sorted: [Float]) -> Float {
        guard !sorted.isEmpty else { return 0 }
        func percentile(_ fraction: Double) -> Float {
            sorted[min(sorted.count - 1, Int(fraction * Double(sorted.count)))]
        }
        return min(percentile(0.10) * 5, percentile(0.95) * 0.15)
    }

    private static func containsSpeech(_ levels: some Sequence<Float>, threshold: Float) -> Bool {
        var run = 0
        for level in levels {
            run = level >= threshold ? run + 1 : 0
            if run >= speechRunFrames { return true }
        }
        return false
    }

    /// Запись кончается паузой, и после прошлого снимка в ней говорили.
    private static func endsInPause(levels: [Float], threshold: Float, previousSnapshot: Int) -> Bool {
        guard levels.count > holdFrames else { return false }
        guard !containsSpeech(levels.suffix(holdFrames), threshold: threshold) else { return false }
        let spokenFrom = min(previousSnapshot / frameSamples, levels.count)
        return containsSpeech(levels[spokenFrom...], threshold: threshold)
    }

    /// Порог относится именно к звуку, ушедшему в модель. Сохраняем его
    /// вместе с границей: на отпускании пересчитывать весь префикс незачем,
    /// а порог по всей записи может заглушить тихое продолжение.
    struct Snapshot: Equatable, Sendable {
        let sampleCount: Int
        fileprivate let threshold: Float

        func staysQuiet(in samples: [Float]) -> Bool {
            guard sampleCount >= minimumSamples, sampleCount <= samples.count else { return false }
            // Слово на границе иначе разрезалось бы на два коротких звука.
            let start = sampleCount - (speechRunFrames - 1) * frameSamples
            return !containsSpeech(levels(samples[start...]), threshold: threshold)
        }
    }

    /// Один экземпляр на запись. Кадры уже не меняются, но порог зависит
    /// от всей записи, поэтому пересчитываем его при каждом опросе.
    struct Scanner {
        private(set) var segmentCount = 0
        private(set) var samples: [Float] = []
        private var frames: [Float] = []
        private var sorted: [Float] = []
        private var previousSnapshot = 0

        mutating func poll(_ segments: [[Float]]) -> Snapshot? {
            for segment in segments { samples.append(contentsOf: segment) }
            segmentCount += segments.count
            return scan(samples, end: samples.count)
        }

        fileprivate mutating func scan(_ samples: [Float], end: Int) -> Snapshot? {
            guard end >= minimumSamples, end / frameSamples > frames.count else { return nil }
            // Неполный кадр останется до следующего опроса.
            for level in levels(samples[(frames.count * frameSamples)..<end]) {
                frames.append(level)
                var low = 0, high = sorted.count
                while low < high {
                    let mid = (low + high) / 2
                    if sorted[mid] < level { low = mid + 1 } else { high = mid }
                }
                sorted.insert(level, at: low)
            }
            let cutoff = threshold(sorted: sorted)
            guard endsInPause(levels: frames, threshold: cutoff, previousSnapshot: previousSnapshot)
            else { return nil }
            previousSnapshot = end
            return Snapshot(sampleCount: end, threshold: cutoff)
        }
    }

    #if DEBUG
    /// В файле весь звук уже подряд: сдвигаем только границу опроса,
    /// не собирая для каждого шага новую копию начала записи.
    static func snapshots(in samples: [Float], step: Int, limit: Int? = nil) -> [Snapshot] {
        var scanner = Scanner()
        let last = min(limit ?? samples.count, samples.count)
        return stride(from: step, through: last, by: step).compactMap { end in
            scanner.scan(samples, end: end)
        }
    }

    /// Полный пересчёт оставлен для сверки с поэтапным в самотестах.
    static func endsInPause(_ samples: [Float], previousSnapshot: Int) -> Bool {
        guard samples.count >= minimumSamples else { return false }
        let frames = Array(levels(samples[...]))
        return endsInPause(levels: frames, threshold: threshold(sorted: frames.sorted()),
                           previousSnapshot: previousSnapshot)
    }

    static func staysQuiet(_ samples: [Float], afterSnapshot snapshot: Int) -> Bool {
        guard snapshot >= minimumSamples, snapshot <= samples.count else { return false }
        let cutoff = threshold(sorted: levels(samples[..<snapshot]).sorted())
        return Snapshot(sampleCount: snapshot, threshold: cutoff).staysQuiet(in: samples)
    }
    #endif
}
