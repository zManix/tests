import Foundation
import CoreGraphics

enum BorderStyle: Equatable {
    case none, thin, instant, film
}

/// One camera look. All values are original recipes, tuned by eye.
struct LookPreset: Identifiable, Equatable {
    let id: String
    var name: String
    var blurb: String = ""

    // Color
    var warmth: Double = 0          // -1 cool ... +1 warm
    var tint: Double = 0            // -1 green ... +1 magenta
    var saturation: Double = 1
    var contrast: Double = 1
    var brightness: Double = 0
    var fade: Double = 0            // lifted blacks, 0...0.3
    var shadowTint: [Double] = [0, 0, 0]     // rgb added to shadows
    var highlightTint: [Double] = [0, 0, 0]  // rgb added to highlights
    var mono: Bool = false

    // Optics
    var bloom: Double = 0
    var bloomRadius: Double = 12
    var softness: Double = 0
    var sharpen: Double = 0
    var chroma: Double = 0          // chromatic aberration in px (at 1500px)
    var vignette: Double = 0
    var fisheye: Double = 0
    var scanlines: Double = 0

    // Texture and extras
    var grain: Double = 0
    var grainSize: Double = 1
    var leak: Double = 0
    var flash: Double = 0
    var flashA: [Double] = [1.0, 0.25, 0.6]
    var flashB: [Double] = [0.1, 0.7, 1.0]
    var stamp: Bool = false
    var border: BorderStyle = .none
    var aspect: Double? = nil       // width / height, nil keeps the sensor frame
}

extension LookPreset {
    private static func make(_ id: String, _ name: String, _ blurb: String, _ f: (inout LookPreset) -> Void) -> LookPreset {
        var p = LookPreset(id: id, name: name)
        p.blurb = blurb
        f(&p)
        return p
    }

    static let all: [LookPreset] = [
        make("pure", "Pure", "No look, just the camera") { _ in },

        make("ccd", "CCD 05", "Early digicam: cool shadows, glowing highlights, date stamp") {
            $0.warmth = -0.12; $0.tint = 0.05; $0.saturation = 1.15; $0.contrast = 1.1
            $0.brightness = 0.02; $0.fade = 0.03
            $0.shadowTint = [0.0, 0.02, 0.05]; $0.highlightTint = [0.03, 0.01, -0.01]
            $0.bloom = 0.45; $0.bloomRadius = 10; $0.chroma = 1.0; $0.sharpen = 0.5
            $0.vignette = 0.35; $0.grain = 0.15; $0.stamp = true
        },

        make("disposable", "Disposable", "Warm flash, hard contrast, heavy grain") {
            $0.warmth = 0.18; $0.tint = -0.08; $0.saturation = 1.1; $0.contrast = 1.18
            $0.brightness = 0.02; $0.fade = 0.05; $0.shadowTint = [0.0, 0.02, 0.0]
            $0.vignette = 0.7; $0.grain = 0.3; $0.grainSize = 1.4; $0.bloom = 0.25
            $0.leak = 0.25; $0.stamp = true
        },

        make("greenflash", "Green Flash", "Green cast disposable") {
            $0.tint = -0.6; $0.saturation = 1.0; $0.contrast = 1.15
            $0.fade = 0.05; $0.shadowTint = [0.0, 0.05, 0.02]; $0.highlightTint = [-0.01, 0.02, -0.02]
            $0.vignette = 0.7; $0.grain = 0.3; $0.grainSize = 1.3; $0.leak = 0.12; $0.stamp = true
        },

        make("instant", "Instant SQ", "Square instant film with white border") {
            $0.warmth = 0.12; $0.saturation = 0.9; $0.contrast = 0.98; $0.brightness = 0.03
            $0.fade = 0.08; $0.shadowTint = [0.03, 0.02, 0.0]; $0.highlightTint = [0.02, 0.015, -0.02]
            $0.bloom = 0.2; $0.grain = 0.15; $0.vignette = 0.35; $0.border = .instant; $0.aspect = 1.0
        },

        make("polaroid", "Faded Print", "Soft, lifted, creamy") {
            $0.warmth = 0.08; $0.saturation = 0.85; $0.contrast = 0.95; $0.brightness = 0.03
            $0.fade = 0.12; $0.highlightTint = [0.03, 0.02, -0.02]; $0.shadowTint = [0.01, 0.03, 0.05]
            $0.softness = 0.2; $0.bloom = 0.35; $0.grain = 0.15; $0.vignette = 0.35
            $0.border = .instant; $0.aspect = 0.9
        },

        make("compact", "Pocket", "Clean compact camera punch") {
            $0.warmth = 0.04; $0.saturation = 1.15; $0.contrast = 1.1; $0.sharpen = 0.6
            $0.bloom = 0.2; $0.vignette = 0.25; $0.grain = 0.1; $0.stamp = true
        },

        make("film400", "Film 400", "Everyday negative stock feel") {
            $0.warmth = 0.08; $0.saturation = 0.95; $0.contrast = 1.06; $0.fade = 0.05
            $0.shadowTint = [0.0, 0.015, 0.03]; $0.highlightTint = [0.02, 0.01, -0.01]
            $0.grain = 0.3; $0.grainSize = 1.2; $0.bloom = 0.15; $0.vignette = 0.25
        },

        make("warm80s", "Warm 80s", "Sun soaked family album") {
            $0.warmth = 0.25; $0.saturation = 1.05; $0.contrast = 1.05; $0.fade = 0.08
            $0.shadowTint = [0.04, 0.02, 0.0]; $0.highlightTint = [0.03, 0.01, -0.02]
            $0.leak = 0.22; $0.grain = 0.25; $0.vignette = 0.4; $0.stamp = true
        },

        make("slide", "Slide Pop", "Saturated slide film") {
            $0.warmth = -0.03; $0.saturation = 1.3; $0.contrast = 1.2; $0.brightness = 0.01
            $0.shadowTint = [0.0, 0.01, 0.03]; $0.sharpen = 0.3; $0.vignette = 0.3; $0.grain = 0.1
        },

        make("cross", "Cross Process", "Split toned, green shadows and warm highs") {
            $0.saturation = 1.2; $0.contrast = 1.15
            $0.shadowTint = [0.0, 0.04, 0.08]; $0.highlightTint = [0.08, 0.06, -0.08]
            $0.grain = 0.18; $0.vignette = 0.35
        },

        make("teal", "Cine Teal", "Teal shadows, orange highs") {
            $0.saturation = 1.0; $0.contrast = 1.1
            $0.shadowTint = [-0.02, 0.025, 0.05]; $0.highlightTint = [0.06, 0.025, -0.05]
            $0.grain = 0.15; $0.vignette = 0.4; $0.bloom = 0.25
        },

        make("mono", "Mono Grit", "Contrasty black and white") {
            $0.mono = true; $0.contrast = 1.3; $0.fade = 0.05
            $0.grain = 0.35; $0.grainSize = 1.3; $0.vignette = 0.5
        },

        make("black", "Black Cam", "Crushed, moody mono") {
            $0.mono = true; $0.contrast = 1.45; $0.brightness = -0.03
            $0.grain = 0.45; $0.grainSize = 1.4; $0.vignette = 0.7; $0.bloom = 0.3
        },

        make("vhs", "Night VHS", "Soft tape look with scanlines") {
            $0.saturation = 1.1; $0.warmth = -0.05; $0.fade = 0.04; $0.softness = 0.45; $0.chroma = 2.5
            $0.scanlines = 0.18; $0.grain = 0.3; $0.vignette = 0.45; $0.stamp = true
        },

        make("dream", "Soft Dream", "Hazy glow") {
            $0.warmth = 0.08; $0.saturation = 0.95; $0.brightness = 0.02; $0.fade = 0.06
            $0.highlightTint = [0.02, 0.01, 0.02]
            $0.softness = 0.45; $0.bloom = 0.9; $0.bloomRadius = 24; $0.grain = 0.12
        },

        make("fisheye", "Fisheye", "Wide bulge lens approximation") {
            $0.fisheye = 0.35; $0.vignette = 1.0; $0.grain = 0.2; $0.contrast = 1.1; $0.saturation = 1.1
        },

        make("flashcolor", "Color Flash", "Pink and cyan flash wash") {
            $0.saturation = 1.1; $0.contrast = 1.1; $0.flash = 0.4
            $0.bloom = 0.3; $0.grain = 0.2; $0.vignette = 0.4
        }
    ]
}

/// User tunable multipliers applied on top of every preset.
struct Adjustments: Equatable {
    var grain: Double = 1
    var bloom: Double = 1
    var vignette: Double = 1
    var leak: Double = 1
    var fade: Double = 1
    var stamp: Bool = true
}
