import Foundation

// Свет по краям экрана — второй индикатор записи (EdgeGlow.swift).
// По умолчанию выключен: у кого была капсула, у того она и остаётся.
extension Settings {
    static let keyEdgeGlowEnabled = "edge_glow_enabled_v1"
    static let keyEdgeGlowPalette = "edge_glow_palette_v1"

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
