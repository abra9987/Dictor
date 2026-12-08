import Foundation

// Индикаторы записи сверх капсулы: свет по краям экрана (EdgeGlow.swift) со
// счётчиком в углу (CornerCounter.swift) и живой текст в капсуле
// (AppLiveText.swift) или у курсора (GhostText.swift). Всё новое по
// умолчанию выключено: у кого была капсула, у того она и остаётся.
extension Settings {
    static let keyEdgeGlowEnabled = "edge_glow_enabled_v1"
    static let keyEdgeGlowPalette = "edge_glow_palette_v1"
    static let keyLiveTextEnabled = "live_text_enabled_v1"
    static let keyCornerCounterStyle = "corner_counter_style_v1"
    static let keyGhostTextEnabled = "ghost_text_enabled_v1"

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
    /// Пока опыт: по умолчанию выключен.
    var ghostTextEnabled: Bool {
        get { defaults.bool(forKey: Self.keyGhostTextEnabled) }
        set { defaults.set(newValue, forKey: Self.keyGhostTextEnabled) }
    }
}
