import Foundation

// Замер без микрофона и модели: сравниваем только поиск пауз и проверку
// хвоста при отпускании. Команда сборки с оптимизацией — в CONTRIBUTING.md.
@main
enum SpeechPauseBenchmark {
    static let rate = 16_000
    static let step = rate / 20

    // Две секунды тона и секунда шума. Конец последней паузы одинаков
    // у всех записей, так что видно, зависит ли проверка от длины начала.
    static func signal(seconds: Int) -> [Float] {
        (0..<(rate * seconds)).map { i in
            let noise = Float(i % 23 + 10) * (i.isMultiple(of: 2) ? 0.000002 : -0.000002)
            let speaking = i % (3 * rate) < 2 * rate
            return noise + (speaking ? 0.005 * sin(Float(i) / 5) : 0)
        }
    }

    static func fullScan(_ samples: [Float]) -> [Int] {
        var hits: [Int] = []
        for end in stride(from: step, through: samples.count, by: step)
        where SpeechPause.endsInPause(Array(samples[..<end]), previousSnapshot: hits.last ?? 0) {
            hits.append(end)
        }
        return hits
    }

    // Проверяем каждый результат, чтобы более быстрый пропуск работы
    // или сдвиг границы не сошёл за ускорение.
    static func medianMS<T: Equatable>(_ repeats: Int, expecting expected: T, _ run: () -> T) -> Double {
        var times: [Double] = []
        for _ in 0..<7 {
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<repeats { precondition(run() == expected) }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            times.append(Double(elapsed) / Double(repeats) / 1e6)
        }
        return times.sorted()[times.count / 2]
    }

    static func main() {
        print("audio_s\thits\tfull_ms\tscan_ms\tscan_x\trecheck_ms\tcached_ms\trelease_x")
        for seconds in [3, 12, 30] {
            let samples = signal(seconds: seconds)
            let hits = fullScan(samples)
            let snapshots = SpeechPause.snapshots(in: samples, step: step)
            precondition(hits.count == seconds / 3 && snapshots.map(\.sampleCount) == hits)
            let last = snapshots.last!
            let full = medianMS(1, expecting: hits) { fullScan(samples) }
            let scan = medianMS(300 / seconds, expecting: hits) {
                SpeechPause.snapshots(in: samples, step: step).map(\.sampleCount)
            }
            let recheck = medianMS(150 / seconds, expecting: true) {
                SpeechPause.staysQuiet(samples, afterSnapshot: last.sampleCount)
            }
            let cached = medianMS(500, expecting: true) { last.staysQuiet(in: samples) }
            print(String(format: "%d\t%d\t%.3f\t%.3f\t%.1f\t%.4f\t%.4f\t%.1f",
                         seconds, hits.count, full, scan, full / scan, recheck, cached, recheck / cached))
        }
    }
}
