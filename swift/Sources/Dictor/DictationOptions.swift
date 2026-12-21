import Foundation

enum PasteSuffix: String { case appendSpace = "space", none, appendNewline = "newline" }
let PASTE_SUFFIX_DISPLAY: [PasteSuffix: String] = [
    .appendSpace: "Append space",
    .none: "No suffix",
    .appendNewline: "Append newline",
]

enum SpeechModelProfile: String, CaseIterable {
    case multilingualUltra = "multilingual_ultra"
    // Прежние варианты. Оставлены только затем, чтобы сохранённая настройка
    // читалась и переезжала на поддерживаемую модель: v3 был моделью по
    // умолчанию до перехода на Ultra, Unified — ещё раньше.
    case multilingualV3 = "multilingual_v3"
    case englishUnified = "english_unified"

    static let productionDefault: SpeechModelProfile = .multilingualUltra

    var isProductionSupported: Bool {
        self == .multilingualUltra
    }

    var productionProfile: SpeechModelProfile {
        isProductionSupported ? self : Self.productionDefault
    }

    var displayName: String {
        switch self {
        case .multilingualUltra:
            return "Multilingual (Parakeet Ultra)"
        case .multilingualV3:
            return "Multilingual (Parakeet TDT v3, deprecated)"
        case .englishUnified:
            return "English optimized (Parakeet Unified, deprecated)"
        }
    }

    var shortName: String {
        switch self {
        case .multilingualUltra:
            return "Parakeet Ultra"
        case .multilingualV3:
            return "Parakeet TDT v3"
        case .englishUnified:
            return "Parakeet Unified"
        }
    }

    var aboutModelText: String {
        switch self {
        case .multilingualUltra:
            return "FluidAudio · Parakeet Ultra multilingual (CoreML / ANE)"
        case .multilingualV3:
            return "FluidAudio · Parakeet TDT v3 multilingual (deprecated)"
        case .englishUnified:
            return "FluidAudio · Parakeet Unified English (deprecated)"
        }
    }

    /// Загружается всегда поддерживаемая модель, какой бы профиль ни был
    /// сохранён, поэтому и сбрасывается её кеш, а не кеш названного профиля.
    var cacheResetDetail: String {
        "Dictor will delete the local \(Self.productionDefault.shortName) model cache, unload the current speech model, and download a fresh verified copy. Dictation is unavailable until then — unless the previous model is still on this Mac, in which case it carries on with that one."
    }

    /// Реальная модель на диске — 632 МБ (603 МиБ): энкодер Ultra хранится в
    /// int8, а не в 6-битной палитре, как у v3, у которой было 461 МиБ.
    /// Оценка, текст и строка Needed: под ним обязаны называть одно и то же
    /// число — однажды они расходились втрое.
    var estimatedDownloadBytes: Int64 {
        603 * 1024 * 1024
    }

    var downloadSizeText: String {
        "about 630 MB"
    }
}

func productionSpeechModelProfile(rawValue: String?) -> SpeechModelProfile {
    guard let rawValue,
          let profile = SpeechModelProfile(rawValue: rawValue),
          profile.isProductionSupported else {
        return .productionDefault
    }
    return profile
}
