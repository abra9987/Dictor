import Foundation
import FluidAudio

#if DEBUG
// MARK: - Проверка живого текста на настоящей модели
//
// `Dictor --live-text-race <audio> [audio…]`: для каждой записи
// разыгрывается зажатая клавиша — черновики по растущему хвосту с паузой
// LiveTextTiming, — а в момент «отпускания» чистовик запускается, пока
// черновик ещё на модели. Чистовик обязан дождаться черновика (а не упасть
// на защите от повторного входа) и дать тот же текст, что и без черновиков.
// Самотестом это не сделать: нужна загруженная модель.

func runLiveTextRaceTool(arguments: [String]) async -> Int32 {
    guard !arguments.isEmpty else {
        fputs("usage: Dictor --live-text-race <audio> [audio…]\n", stderr)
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
    var failed = false
    for path in arguments {
        do {
            let samples = try AudioConverter().resampleAudioFile(URL(fileURLWithPath: path))
            let plainStartedAt = ProcessInfo.processInfo.systemUptime
            let plain = try await worker.transcribe(samples: samples, requestedAt: plainStartedAt)
            let plainSeconds = ProcessInfo.processInfo.systemUptime - plainStartedAt
            // Удержание: черновики по хвосту записи, как в AppLiveText.
            let rate = Int(SAMPLE_RATE)
            var position = Int(LiveTextTiming.hiddenLeadSeconds * Double(rate))
            var drafts = 0
            var lastDraft = ""
            while position < samples.count {
                let window = Int(LiveTextTiming.windowSeconds * Double(rate))
                let slice = Array(samples[max(0, position - window)..<position])
                let started = ProcessInfo.processInfo.systemUptime
                if let text = await worker.transcribeDraft(samples: slice) {
                    drafts += 1
                    lastDraft = text
                }
                let pass = ProcessInfo.processInfo.systemUptime - started
                position += Int(LiveTextTiming.interval(afterPassSeconds: pass) * Double(rate))
            }
            // Отпускание посреди черновика: чистовик стартует сразу за ним.
            let tail = Array(samples.suffix(Int(LiveTextTiming.windowSeconds * Double(rate))))
            let draftTask = Task { await worker.transcribeDraft(samples: tail) }
            try await Task.sleep(nanoseconds: 5_000_000)
            let releasedAt = ProcessInfo.processInfo.systemUptime
            let final = try await worker.transcribe(samples: samples, requestedAt: releasedAt)
            let releaseWait = ProcessInfo.processInfo.systemUptime - releasedAt
            // Черновик обязан был успеть на модель раньше чистовика — иначе
            // гонка не разыграна и «совпадает» ничего не доказывает.
            let racedDraft = await draftTask.value
            let raced = racedDraft != nil
            let same = final.text == plain.text
            if !same || !raced { failed = true }
            print("== \(URL(fileURLWithPath: path).lastPathComponent)")
            print(String(format: "   audio %.1f s · drafts %d · plain final %.2f s · release→final with a draft in flight %.2f s · race %@ · final %@",
                         Double(samples.count) / Double(rate), drafts, plainSeconds, releaseWait,
                         raced ? "played" : "NOT PLAYED", same ? "matches" : "DIFFERS"))
            print("   draft: \(lastDraft)")
            print("   final: \(final.text)")
        } catch {
            failed = true
            print("== \(path): FAILED \(error.localizedDescription)")
        }
    }
    return failed ? EXIT_FAILURE : EXIT_SUCCESS
}
#endif
