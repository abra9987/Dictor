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
//   - отменённый проход освобождает модель, и чистовик после него даёт
//     прежний текст (печатается, сколько пришлось ждать);
//   - модель, занятая другим ранним проходом, отвечает nil — запись пойдёт
//     обычным путём; занятую черновиком проход дожидается.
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
    var fullWaits: [Double] = [], cancelledWaits: [Double] = []
    var usable = 0, differing = 0, races = 0, failures = 0
    for path in arguments {
        let name = URL(fileURLWithPath: path).lastPathComponent
        do {
            let samples = try AudioConverter().resampleAudioFile(URL(fileURLWithPath: path))
            let snapshots = SpeechPause.snapshots(in: samples, step: EarlyTranscriptionTiming.pollSamples,
                                                  limit: EarlyTranscriptionTiming.maximumSamples)
            guard let snapshot = snapshots.last, snapshot.staysQuiet(in: samples) else { continue }
            usable += 1
            let full = try await worker.transcribe(samples: samples, requestedAt: now())
            let prefix = Array(samples.prefix(snapshot.sampleCount))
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
            let staleTask = Task {
                await worker.transcribeEarly(samples: prefix, language: .auto, requestedAt: now())
            }
            try await Task.sleep(nanoseconds: 5_000_000)
            let cancelledAt = now()
            staleTask.cancel()
            let afterCancel = try await worker.transcribe(samples: samples, requestedAt: now())
            let cancelledWait = now() - cancelledAt - afterCancel.fluidCallSeconds
            _ = await staleTask.value
            guard afterCancel.text == full.text else {
                failures += 1
                print("== \(name): TEXT CHANGED AFTER A CANCELLED PASS")
                continue
            }
            // Пауза застала модель за черновиком: проход ждёт его и даёт тот
            // же текст, а отменённый за это время уходит, не заняв модель.
            let draftTask = Task { await worker.transcribeDraft(samples: samples) }
            try await Task.sleep(nanoseconds: 5_000_000)
            let droppedTask = Task {
                await worker.transcribeEarly(samples: prefix, language: .auto, requestedAt: now())
            }
            let queuedTask = Task {
                await worker.transcribeEarly(samples: prefix, language: .auto, requestedAt: now())
            }
            droppedTask.cancel()
            let queued = await queuedTask.value, dropped = await droppedTask.value
            guard await draftTask.value != nil, dropped == nil, queued?.text == early.text else {
                failures += 1
                print("== \(name): A PASS BEHIND A DRAFT FAILED")
                continue
            }
            fullWaits.append(waited)
            cancelledWaits.append(cancelledWait)
            if early.text != full.text {
                differing += 1
                print("== \(name)\n   full:  \(full.text)\n   early: \(early.text)")
            }
        } catch {
            failures += 1
            print("== \(name): FAILED \(error.localizedDescription)")
        }
    }
    func median(_ values: [Double]) -> Int {
        values.isEmpty ? 0 : Int(values.sorted()[values.count / 2] * 1000)
    }
    print("wait for an early pass, median/max ms: finished \(median(fullWaits))/\(Int((fullWaits.max() ?? 0) * 1000))"
        + " · cancelled \(median(cancelledWaits))/\(Int((cancelledWaits.max() ?? 0) * 1000))")
    print("recordings \(arguments.count) · usable early \(usable) · text differs \(differing) · "
        + "final waited for an early pass \(races) · failures \(failures)")
    return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE
}
#endif
