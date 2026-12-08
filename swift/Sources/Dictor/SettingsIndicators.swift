import Foundation

// Индикаторы записи сверх капсулы: свет по краям экрана (EdgeGlow.swift) со
// счётчиком в углу (CornerCounter.swift) и живой текст в капсуле
// (AppLiveText.swift). У кого была капсула, у того она и остаётся; новая
// установка начинает со света и счётчика.
extension Settings {
    static let keyEdgeGlowEnabled = "edge_glow_enabled_v1"
    static let keyEdgeGlowPalette = "edge_glow_palette_v1"
    static let keyLiveTextEnabled = "live_text_enabled_v1"
    static let keyCornerCounterStyle = "corner_counter_style_v1"
    static let keyFreshInstallIndicatorsApplied = "fresh_install_indicators_v1"

    var liveTextEnabled: Bool {
        get { defaults.bool(forKey: Self.keyLiveTextEnabled) }
        set { defaults.set(newValue, forKey: Self.keyLiveTextEnabled) }
    }

    var edgeGlowEnabled: Bool {
        get { defaults.bool(forKey: Self.keyEdgeGlowEnabled) }
        set { defaults.set(newValue, forKey: Self.keyEdgeGlowEnabled) }
    }

    var edgeGlowPalette: EdgeGlowPalette {
        get {
            guard let raw = defaults.string(forKey: Self.keyEdgeGlowPalette),
                  let palette = EdgeGlowPalette(rawValue: raw) else {
                return .enamel
            }
            return palette
        }
        set { defaults.set(newValue.rawValue, forKey: Self.keyEdgeGlowPalette) }
    }

    /// Счётчик в углу экрана — спутник света: виден только вместе с ним.
    /// По умолчанию язычок у края — его выбрал владелец.
    var cornerCounterStyle: CornerCounterStyle {
        get {
            guard let raw = defaults.string(forKey: Self.keyCornerCounterStyle),
                  let style = CornerCounterStyle(rawValue: raw) else {
                return .tab
            }
            return style
        }
        set { defaults.set(newValue.rawValue, forKey: Self.keyCornerCounterStyle) }
    }

    /// Новая установка начинает со света и счётчика вместо капсулы у
    /// курсора. Кто уже пользовался Dictor, тот остаётся при своём: признак
    /// новой установки — ни пройденного онбординга, ни одной диктовки в
    /// истории, ни тронутых тумблеров капсулы и света. Решение принимается
    /// один раз и запоминается, поэтому позже оно ничего не переключит.
    @discardableResult
    func applyFreshInstallIndicatorDefaults() -> Bool {
        guard !defaults.bool(forKey: Self.keyFreshInstallIndicatorsApplied) else { return false }
        defaults.set(true, forKey: Self.keyFreshInstallIndicatorsApplied)
        let untouched = defaults.object(forKey: Self.keyEdgeGlowEnabled) == nil
            && defaults.object(forKey: "show_recording_waveform") == nil
            && defaults.object(forKey: "show_recording_indicator") == nil
        guard !onboardingCompleted, recentTranscriptEntries.isEmpty, untouched else { return false }
        edgeGlowEnabled = true
        showRecordingWaveform = false
        return true
    }
}
