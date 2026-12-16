import Foundation
import FluidAudio

#if DEBUG
// MARK: - Опыт: склейка по паузам внутри речи
//
// `Dictor --segment-stitch-check <audio> [audio…]`. Вопрос: можно ли, пока
// человек говорит, распознать всё до последней паузы, а после нажатия
// досчитать только хвост и приклеить. Для каждой записи:
//   - паузы ищет тот же SpeechPause, что и служба (опрос каждые 50 мс);
//   - разрез — на 0,15 с раньше последнего снимка, после которого ещё
//     говорили: середина найденной тишины;
//   - префикс [0, разрез) и хвост [разрез, конец) идут через путь
//     приложения, хвост — после простоя, равного речи после снимка (не
//     больше 4 с): так модель простаивает и вживую;
//   - склейка сравнивается с распознаванием целой записи.
// Строка на запись — в stdout с префиксом `ROW`, расхождения — целиком.
// Функции в приложении это не меняет.

func runSegmentStitchTool(arguments: [String]) async -> Int32 {
    guard !arguments.isEmpty else {
        fputs("usage: Dictor --segment-stitch-check <audio> [audio…]\n", stderr)
        return EXIT_FAILURE
    }
    let worker = TranscriptionWorker()
    do {
        _ = try await worker.load(profile: .productionDefault)
        _ = try await worker.warmUp()
    } catch {
        fputs("speech model failed to load: \(error.localizedDescription)\n", stderr)
        return EXIT_FAILURE
    }
    func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    let rate = Int(SAMPLE_RATE)
    let step = rate / 20
    let back = SpeechPause.frameSamples * 7
    print("ROW\tfile\taudio_s\tkind\tcut_s\ttail_s\tsnapshots\tprefix_audio_s\tfull_ms\ttail_ms\tidle_s")
    for path in arguments {
        let name = URL(fileURLWithPath: path).lastPathComponent
        do {
            let samples = try AudioConverter().resampleAudioFile(URL(fileURLWithPath: path))
            let audio = Double(samples.count) / SAMPLE_RATE
            var snapshots: [Int] = []
            var previous = 0
            for end in stride(from: step, through: samples.count, by: step)
            where SpeechPause.endsInPause(Array(samples[0..<end]), previousSnapshot: previous) {
                previous = end
                snapshots.append(end)
            }
            let fullStarted = now()
            let full = try await worker.transcribe(samples: samples, requestedAt: fullStarted)
            let fullMs = (now() - fullStarted) * 1000
            // Последний снимок, после которого ещё говорили.
            guard let snapshot = snapshots.last(where: {
                !SpeechPause.staysQuiet(samples, afterSnapshot: $0) && $0 - back > rate
            }) else {
                let kind = snapshots.last.map { SpeechPause.staysQuiet(samples, afterSnapshot: $0) } == true
                    ? "pause_at_end" : "no_pause"
                print("ROW\t\(name)\t\(String(format: "%.2f", audio))\t\(kind)\t\t\t\(snapshots.count)\t\t\(Int(fullMs))\t\t")
                continue
            }
            let cut = snapshot - back
            // Растущий префикс: при каждом снимке служба распознавала бы запись
            // с начала до него. Сумма — нагрузка на модель.
            let prefixAudio = snapshots.filter { $0 <= snapshot }.reduce(0.0) {
                $0 + Double($1 - back) / SAMPLE_RATE
            }
            let prefixStarted = now()
            let prefix = try await worker.transcribe(samples: Array(samples[0..<cut]),
                                                     requestedAt: prefixStarted)
            let prefixSeconds = now() - prefixStarted
            let tailSpeech = Double(samples.count - snapshot) / SAMPLE_RATE
            let idle = max(0, min(tailSpeech - prefixSeconds, 4))
            try await Task.sleep(nanoseconds: UInt64(idle * 1_000_000_000))
            let tailStarted = now()
            let tail = try await worker.transcribe(samples: Array(samples[cut...]),
                                                   requestedAt: tailStarted)
            let tailMs = (now() - tailStarted) * 1000
            print(String(format: "ROW\t%@\t%.2f\tstitch\t%.2f\t%.2f\t%d\t%.1f\t%d\t%d\t%.2f",
                         name, audio, Double(cut) / SAMPLE_RATE,
                         Double(samples.count - cut) / SAMPLE_RATE, snapshots.count,
                         prefixAudio, Int(fullMs), Int(tailMs), idle))
            print("FULL\t\(name)\t\(full.text)")
            print("PREFIX\t\(name)\t\(prefix.text)")
            print("TAIL\t\(name)\t\(tail.text)")
        } catch {
            print("ROW\t\(name)\t\t\tfailed: \(error.localizedDescription)")
        }
    }
    return EXIT_SUCCESS
}
#endif
