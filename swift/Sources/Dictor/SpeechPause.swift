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

    /// Громкость (RMS) целых кадров, начиная с отсчёта `start`.
    static func levels(_ samples: [Float], from start: Int = 0) -> [Float] {
        guard start >= 0, samples.count - start >= frameSamples else { return [] }
        return samples.withUnsafeBufferPointer { buffer in
            stride(from: start, through: buffer.count - frameSamples, by: frameSamples).map { offset in
                var sum: Float = 0
                for index in offset..<(offset + frameSamples) {
                    sum += buffer[index] * buffer[index]
                }
                let level = (sum / Float(frameSamples)).squareRoot()
                // Испорченный отсчёт — не тишина: сравнение с NaN всегда
                // ложно, и такой кадр сошёл бы за паузу.
                return level.isFinite ? level : .infinity
            }
        }
    }

    /// Громче этого — речь. Пять уровней шума, но не выше доли громкой речи:
    /// в записи без единой паузы «шумом» оказалась бы сама речь.
    static func threshold(levels: [Float]) -> Float {
        guard !levels.isEmpty else { return 0 }
        let sorted = levels.sorted()
        func percentile(_ fraction: Double) -> Float {
            sorted[min(sorted.count - 1, Int(fraction * Double(sorted.count)))]
        }
        return min(percentile(0.10) * 5, percentile(0.95) * 0.15)
    }

    static func containsSpeech(_ levels: ArraySlice<Float>, threshold: Float) -> Bool {
        var run = 0
        for level in levels {
            run = level >= threshold ? run + 1 : 0
            if run >= speechRunFrames { return true }
        }
        return false
    }

    /// Запись кончается паузой, и после прошлого снимка в ней говорили.
    static func endsInPause(_ samples: [Float], previousSnapshot: Int) -> Bool {
        guard samples.count >= minimumSamples else { return false }
        let levels = levels(samples)
        guard levels.count > holdFrames else { return false }
        let threshold = threshold(levels: levels)
        guard !containsSpeech(levels.suffix(holdFrames), threshold: threshold) else { return false }
        let spokenFrom = min(previousSnapshot / frameSamples, levels.count)
        return containsSpeech(levels[spokenFrom...], threshold: threshold)
    }

    /// После снимка до конца записи не сказали ничего. Порог — по снимку.
    /// Проверка начинается на два кадра раньше него: слово, начавшееся
    /// вплотную к снимку, иначе разрезалось бы границей на два коротких звука.
    static func staysQuiet(_ samples: [Float], afterSnapshot snapshot: Int) -> Bool {
        guard snapshot >= minimumSamples, snapshot <= samples.count else { return false }
        let threshold = threshold(levels: levels(Array(samples[0..<snapshot])))
        let start = max(0, snapshot - 2 * frameSamples)
        return !containsSpeech(levels(samples, from: start)[...], threshold: threshold)
    }
}
