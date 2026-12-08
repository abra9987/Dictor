import Foundation

// Индикаторы записи сверх капсулы: свет по краям экрана (EdgeGlow.swift) со
// счётчиком в углу (CornerCounter.swift) и живой текст в капсуле
// (AppLiveText.swift) или у курсора (GhostText.swift). У кого была капсула,
// у того она и остаётся; новая установка начинает со света и черновика у
// курсора.
extension Settings {
    static let keyEdgeGlowEnabled = "edge_glow_enabled_v1"
    static let keyEdgeGlowPalette = "edge_glow_palette_v1"
    static let keyLiveTextEnabled = "live_text_enabled_v1"
    static let keyCornerCounterStyle = "corner_counter_style_v1"
    static let keyGhostTextEnabled = "ghost_text_enabled_v1"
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

    /// Черновик курсивом прямо у курсора, поверх поля, куда встанет текст.
    /// Новая установка начинает с него и света; у кого Dictor уже стоял, тот
    /// включает его сам.
    var ghostTextEnabled: Bool {
        get { defaults.bool(forKey: Self.keyGhostTextEnabled) }
        set { defaults.set(newValue, forKey: Self.keyGhostTextEnabled) }
    }

    /// Новая ли это установка. Признак — ни пройденного онбординга, ни одной
    /// диктовки в истории, ни тронутых тумблеров индикаторов. Решение
    /// принимается один раз и запоминается, поэтому позже ничего не
    /// переключит. Отсутствие ключа само по себе ничего не значит: у
    /// большинства старых пользователей тумблер капсулы ни разу не трогали.
    static func isFreshInstallForIndicators(alreadyDecided: Bool,
                                            onboardingCompleted: Bool,
                                            hasHistory: Bool,
                                            indicatorsTouched: Bool) -> Bool {
        !alreadyDecided && !onboardingCompleted && !hasHistory && !indicatorsTouched
    }

    /// Новая установка начинает со света и черновика у курсора вместо
    /// капсулы. Возвращает true, если умолчания применены сейчас.
    @discardableResult
    func applyFreshInstallIndicatorDefaults() -> Bool {
        let alreadyDecided = defaults.bool(forKey: Self.keyFreshInstallIndicatorsApplied)
        guard !alreadyDecided else { return false }
        defaults.set(true, forKey: Self.keyFreshInstallIndicatorsApplied)
        let touched = [Self.keyEdgeGlowEnabled, Self.keyGhostTextEnabled,
                       "show_recording_waveform", "show_recording_indicator"]
            .contains { defaults.object(forKey: $0) != nil }
        guard Self.isFreshInstallForIndicators(alreadyDecided: false,
                                               onboardingCompleted: onboardingCompleted,
                                               hasHistory: !recentTranscriptEntries.isEmpty,
                                               indicatorsTouched: touched) else { return false }
        edgeGlowEnabled = true
        ghostTextEnabled = true
        showRecordingWaveform = false
        return true
    }
}
