import Foundation

// Индикаторы записи сверх капсулы: свет по краям экрана (EdgeGlow.swift) и
// живой текст в капсуле (AppLiveText.swift). Оба по умолчанию выключены: у
// кого была капсула, у того она и остаётся.
extension Settings {
    static let keyEdgeGlowEnabled = "edge_glow_enabled_v1"
    static let keyEdgeGlowPalette = "edge_glow_palette_v1"
    static let keyLiveTextEnabled = "live_text_enabled_v1"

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
}
