import Foundation
import FluidAudio

#if DEBUG
// MARK: - Проверка распознавания на паузе на настоящей модели
//
// `Dictor --early-transcription-check <audio> [audio…]`: каждая запись
// проигрывается без ожиданий, паузы ищет тот же SpeechPause, что и служба.
// Для последнего годного снимка проверяется:
//   - текст снимка против чистовика целой записи (расхождения печатаются);
//   - чистовик, запущенный посреди раннего прохода, дожидается его, а не
//     падает на защите от повторного входа, и даёт прежний текст;
//   - занятая модель отвечает раннему проходу nil — запись пойдёт обычным
//     путём.
// Расхождение текста — не провал, а материал для решения; провал — гонка.

func runEarlyTranscriptionTool(arguments: [String]) async -> Int32 {
    guard !arguments.isEmpty else {
        fputs("usage: Dictor --early-transcription-check <audio> [audio…]\n", stderr)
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
    var usable = 0, differing = 0, races = 0, failures = 0
    for path in arguments {
        let name = URL(fileURLWithPath: path).lastPathComponent
        do {
            let samples = try AudioConverter().resampleAudioFile(URL(fileURLWithPath: path))
            let limit = min(samples.count, Int(EarlyTranscriptionTiming.maximumSeconds * SAMPLE_RATE))
            let step = Int(SAMPLE_RATE) / 20
            var snapshot = 0
            for end in stride(from: step, through: limit, by: step)
            where SpeechPause.endsInPause(Array(samples[0..<end]), previousSnapshot: snapshot) {
                snapshot = end
            }
            guard snapshot > 0, SpeechPause.staysQuiet(samples, afterSnapshot: snapshot) else { continue }
            usable += 1
            let full = try await worker.transcribe(samples: samples, requestedAt: now())
            let prefix = Array(samples[0..<snapshot])
            let earlyTask = Task {
                await worker.transcribeEarly(samples: prefix, language: .auto, requestedAt: now())
            }
            try await Task.sleep(nanoseconds: 5_000_000)
            let refused = await worker.transcribeEarly(samples: prefix, language: .auto,
                                                       requestedAt: now())
            let releasedAt = now()
            let raced = try await worker.transcribe(samples: samples, requestedAt: now())
            let waited = now() - releasedAt - raced.fluidCallSeconds
            guard let early = await earlyTask.value, refused == nil, raced.text == full.text else {
                failures += 1
                print("== \(name): RACE FAILED")
                continue
            }
            // Ждал ли чистовик: иначе гонка не разыграна.
            if waited > 0.01 { races += 1 }
            if early.text != full.text {
                differing += 1
                print("== \(name)\n   full:  \(full.text)\n   early: \(early.text)")
            }
        } catch {
            failures += 1
            print("== \(name): FAILED \(error.localizedDescription)")
        }
    }
    print("recordings \(arguments.count) · usable early \(usable) · text differs \(differing) · "
        + "final waited for an early pass \(races) · failures \(failures)")
    return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE
}
#endif
