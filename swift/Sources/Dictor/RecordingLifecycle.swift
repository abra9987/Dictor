import AppKit
import AVFoundation
import AudioToolbox
import Foundation
import CoreGraphics
import CryptoKit
import Darwin
import ApplicationServices
import FluidAudio
import IOKit
import QuartzCore
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Recording lifecycle decisions

enum RecordingReleaseAction: Equatable {
    case discardTooShort(duration: Double)
    case transcribe(duration: Double)
}

func recordingReleaseAction(capturedSampleCount: Int,
                                    sampleRate: Double = SAMPLE_RATE,
                                    minimumClipSeconds: Double = MIN_CLIP_SECONDS) -> RecordingReleaseAction {
    let duration = sampleRate > 0 ? Double(max(0, capturedSampleCount)) / sampleRate : 0
    return duration < minimumClipSeconds
        ? .discardTooShort(duration: duration)
        : .transcribe(duration: duration)
}

struct DictationTextProcessingResult: Equatable {
    let text: String
    let appliedCorrectionCount: Int
    let removedFillerWordCount: Int
}

func processedDictationText(rawTranscript: String,
                                    corrections: [TranscriptCorrection],
                                    removeFillerWords: Bool,
                                    language: DictationLanguage = .auto,
                                    lexicon: WordLexicon? = nil) -> DictationTextProcessingResult {
    let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    let repaired = SpeechModelTextRepair.apply(to: trimmed, language: language)
    let corrected = TranscriptCorrector.apply(to: repaired,
                                              corrections: corrections,
                                              lexicon: lexicon)

    guard removeFillerWords else {
        return DictationTextProcessingResult(text: corrected.text,
                                             appliedCorrectionCount: corrected.appliedCount,
                                             removedFillerWordCount: 0)
    }

    let stripped = FillerWordRemover.apply(to: corrected.text, language: language)
    return DictationTextProcessingResult(text: stripped.text,
                                         appliedCorrectionCount: corrected.appliedCount,
                                         removedFillerWordCount: stripped.removedCount)
}


/// Чем закончилось нестандартное завершение записи (автостоп по потолку,
/// потеря разрешения, сон): дошёл ли текст до «Истории». Вызывающий решает
/// по исходу, что сказать человеку, — молчать нельзя, вставки-то не было.
enum DictationRecoveryOutcome: Equatable {
    case noAudio
    case savedToHistory
    /// «История» выключена или не читается: единственная копия текста — в буфере обмена.
    case copiedToClipboard
    case emptyTranscription
    case failed
}

/// Куда делся распознанный текст прерванной записи. Решает ответ самой записи
/// в «Историю», а не настройка: при нечитаемом архиве «История» включена, а
/// текста в ней нет. Не взял и буфер — текста нет нигде.
func recoveredTextOutcome(stored: Bool, copy: () -> Bool) -> DictationRecoveryOutcome {
    if stored { return .savedToHistory }
    return copy() ? .copiedToClipboard : .failed
}

/// Текст капсулы после автостопа по потолку записи. Автостоп не вставляет
/// текст вовсе: забытая toggle-запись не должна выливать расшифровку комнаты
/// в поле с курсором. Значит, капсула обязана сказать, куда текст делся —
/// и не обещать «Историю», если туда ничего не легло.
func maxDurationStopMessage(outcome: DictationRecoveryOutcome,
                            limitMinutes: Int,
                            language: InterfaceLanguage) -> String {
    let stopped = localizedText("Запись остановлена: лимит \(limitMinutes) мин",
                                "Recording stopped at the \(limitMinutes)-minute limit",
                                language: language)
    switch outcome {
    case .savedToHistory:
        return stopped + localizedText(" — текст в «Истории»",
                                       " — the text is in History",
                                       language: language)
    case .copiedToClipboard:
        return stopped + localizedText(" — текст в буфере обмена",
                                       " — the text is in the clipboard",
                                       language: language)
    case .failed:
        return stopped + localizedText(" — не получилось распознать",
                                       " — transcription failed",
                                       language: language)
    case .noAudio, .emptyTranscription:
        return stopped
    }
}

/// Нужен ли текст прерванной записи. Человек отменил её сам и «Историю»
/// выключил — значит, хранить негде и незачем. Сон, потолок записи и
/// пропавшее разрешение он не выбирал: там текст уходит в буфер обмена.
func interruptedDictationIsWanted(cancelledByUser: Bool, historyOff: Bool) -> Bool {
    !(cancelledByUser && historyOff)
}

/// Сообщение о невставленном тексте: обещает «Историю», только если она есть.
func pasteNeverReadMessage(keptInClipboard: Bool, historyOff: Bool, language: InterfaceLanguage) -> String {
    switch (keptInClipboard, historyOff) {
    case (true, false):
        return localizedText("Текст не вставился — он в буфере и в «Истории»",
                             "The text never pasted — it's in the clipboard and History", language: language)
    case (true, true):
        return localizedText("Текст не вставился — он в буфере обмена",
                             "The text never pasted — it's in the clipboard", language: language)
    case (false, false):
        return localizedText("Текст не вставился — он в «Истории»",
                             "The text never pasted — it's in History", language: language)
    case (false, true):
        return localizedText("Текст не вставился", "The text never pasted", language: language)
    }
}

/// Пора ли перезапускать аудиовход из-за того, что в настройках выбрали другой
/// микрофон.
///
/// Отдельной функцией — потому что цена ошибки высокая и незаметная: таймер
/// службы тикает раз в секунду, и «перезапускать всегда» выглядело бы как
/// работающая настройка ровно до первой диктовки. Первый тик после запуска
/// тоже ничего не перезапускает: сравнивать не с чем, а вход уже открыт с той
/// самой настройкой.
func shouldRestartAudioInput(previous: String?, current: String) -> Bool {
    guard let previous else { return false }
    return previous != current
}
