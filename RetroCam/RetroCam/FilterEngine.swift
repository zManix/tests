import CoreImage
import UIKit

/// Core Image pipeline. Order: lens, white balance, tone, optics, texture, extras.
enum FilterEngine {

    private static let stampLock = NSLock()
    private static var stampCache: (key: String, image: CIImage)?

    /// `seed` fixes where the light leak lands, so the preview matches the saved photo
    /// and the leak does not jump around every frame.
    static func apply(_ source: CIImage, preset p: LookPreset, adj: Adjustments, date: Date,
                      seed: UInt64 = 1) -> CIImage {
        var img = source.transformed(by: CGAffineTransform(translationX: -source.extent.minX,
                                                           y: -source.extent.minY))
        if let a = p.aspect { img = crop(img, aspect: CGFloat(a)) }
        let extent = img.extent
        let scale = max(extent.width, extent.height) / 1500.0

        // Lens
        if p.fisheye > 0.01 {
            img = img.applyingFilter("CIBumpDistortion", parameters: [
                "inputCenter": CIVector(x: extent.midX, y: extent.midY),
                "inputRadius": hypot(extent.width, extent.height) * 0.5,
                "inputScale": p.fisheye
            ]).cropped(to: extent)
        }

        // White balance
        if p.warmth != 0 || p.tint != 0 {
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1 + 0.18 * p.warmth, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1 - 0.12 * p.tint, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1 - 0.18 * p.warmth, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ])
        }

        // Mono
        if p.mono {
            let luma = CIVector(x: 0.30, y: 0.59, z: 0.11, w: 0)
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": luma, "inputGVector": luma, "inputBVector": luma,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ])
        }

        // Tone
        img = img.applyingFilter("CIColorControls", parameters: [
            "inputSaturation": p.saturation,
            "inputContrast": p.contrast,
            "inputBrightness": p.brightness
        ]).cropped(to: extent)

        // Fade and split toning in one per channel curve: f(x) = fade + (1-fade)x + s(1-x)^2 + h x^2
        let fade = p.fade * adj.fade
        func curve(_ s: Double, _ h: Double) -> CIVector {
            CIVector(x: fade + s, y: (1 - fade) - 2 * s, z: s + h, w: 0)
        }
        img = img.applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients": curve(p.shadowTint[0], p.highlightTint[0]),
            "inputGreenCoefficients": curve(p.shadowTint[1], p.highlightTint[1]),
            "inputBlueCoefficients": curve(p.shadowTint[2], p.highlightTint[2]),
            "inputAlphaCoefficients": CIVector(x: 0, y: 1, z: 0, w: 0)
        ]).cropped(to: extent)

        // Optics
        if p.softness > 0.01 {
            let blurred = img.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 3.0 * Double(scale)])
                .cropped(to: extent)
            img = img.applyingFilter("CIDissolveTransition", parameters: [
                "inputTargetImage": blurred,
                "inputTime": min(1.0, p.softness)
            ])
        }
        if p.sharpen > 0.01 {
            img = img.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": p.sharpen])
        }
        let bloom = p.bloom * adj.bloom
        if bloom > 0.01 {
            img = glow(img, amount: bloom, radius: max(1.0, p.bloomRadius * Double(scale)), extent: extent)
        }
        if p.chroma > 0.01 {
            img = chromatic(img, shift: CGFloat(p.chroma) * scale, extent: extent)
        }
        let vig = p.vignette * adj.vignette
        if vig > 0.01 {
            img = img.applyingFilter("CIVignette", parameters: [
                "inputIntensity": min(1.6, vig),
                "inputRadius": 1.0
            ])
        }
        if p.scanlines > 0.01,
           let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
                "inputCenter": CIVector(x: 0, y: 0),
                "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(p.scanlines)),
                "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
                "inputWidth": max(1.0, 1.5 * Double(scale)),
                "inputSharpness": 0.8
           ])?.outputImage {
            let rotated = stripes.transformed(by: CGAffineTransform(rotationAngle: .pi / 2))
            img = rotated.cropped(to: extent).composited(over: img)
        }

        // Texture
        let grainAmount = p.grain * adj.grain
        if grainAmount > 0.005 {
            img = grain(img, amount: grainAmount, size: p.grainSize, scale: scale)
        }

        // Extras
        if p.flash > 0.01,
           let g = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: extent.height),
                "inputPoint1": CIVector(x: extent.width, y: 0),
                "inputColor0": CIColor(red: CGFloat(p.flashA[0]), green: CGFloat(p.flashA[1]),
                                       blue: CGFloat(p.flashA[2]), alpha: CGFloat(p.flash)),
                "inputColor1": CIColor(red: CGFloat(p.flashB[0]), green: CGFloat(p.flashB[1]),
                                       blue: CGFloat(p.flashB[2]), alpha: CGFloat(p.flash))
           ])?.outputImage {
            img = g.cropped(to: extent).applyingFilter("CIScreenBlendMode",
                                                       parameters: [kCIInputBackgroundImageKey: img])
        }
        let leakAmount = p.leak * adj.leak
        if leakAmount > 0.01 {
            img = leak(img, strength: leakAmount, seed: seed)
        }
        if p.stamp && adj.stamp, let s = stamp(size: extent.size, date: date) {
            img = s.composited(over: img)
        }

        img = img.cropped(to: extent)
        if p.border != .none { img = border(img, style: p.border) }
        return img
    }

    // MARK: Helpers

    /// Highlight-only glow: pulls out the brightest tones, blurs them and screens them back.
    /// Unlike CIBloom it leaves midtones and shadows alone, so skies don't blow out.
    private static func glow(_ img: CIImage, amount: Double, radius: Double, extent: CGRect) -> CIImage {
        let knee = 0.62
        let gain = amount / (1 - knee)
        let bias = -knee * gain
        let hi = img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ]).applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ]).cropped(to: extent)
        let blurred = hi.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius])
            .cropped(to: extent)
        return blurred.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: img])
            .cropped(to: extent)
    }

    private static func crop(_ img: CIImage, aspect: CGFloat) -> CIImage {
        let w = img.extent.width, h = img.extent.height
        var cw = w, ch = h
        if w / h > aspect { cw = h * aspect } else { ch = w / aspect }
        let rect = CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch)
        return img.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    private static func chromatic(_ img: CIImage, shift: CGFloat, extent: CGRect) -> CIImage {
        let src = img.clampedToExtent()
        func channel(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
            src.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ])
        }
        let red = channel(1, 0, 0).transformed(by: CGAffineTransform(translationX: shift, y: 0))
        let green = channel(0, 1, 0)
        let blue = channel(0, 0, 1).transformed(by: CGAffineTransform(translationX: -shift, y: 0))
        let rg = red.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
        return blue.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: rg])
            .cropped(to: extent)
    }

    /// Mono film grain. CIRandomGenerator has random alpha and CIColorMatrix divides RGB by
    /// alpha, so the noise is taken from the alpha channel itself (which is never divided)
    /// and written out opaque. Overlay keeps the grain strongest in the midtones like film.
    /// Midtone grain std is about 0.2 * k, so amount 0.3 gives ~3.5%.
    private static func grain(_ img: CIImage, amount: Double, size: Double, scale: CGFloat) -> CIImage {
        guard let base = CIFilter(name: "CIRandomGenerator")?.outputImage else { return img }
        let extent = img.extent
        let s = max(1, CGFloat(size) * scale)
        let k = amount * 0.6
        let off = CGPoint(x: CGFloat.random(in: 0...2000), y: CGFloat.random(in: 0...2000))
        let mid = 0.5 - k / 2
        let noise = base
            .transformed(by: CGAffineTransform(translationX: off.x, y: off.y))
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 0.35 * Double(s)])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: k),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: k),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: k),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: mid, y: mid, z: mid, w: 1)
            ])
            .cropped(to: extent)
        return noise.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: img])
            .cropped(to: extent)
    }

    private static func leak(_ img: CIImage, strength: Double, seed: UInt64) -> CIImage {
        var rng = SeededRNG(seed: seed)
        let e = img.extent
        let fromLeft = Bool.random(using: &rng)
        let cx = fromLeft ? e.minX : e.maxX
        let cy = e.minY + e.height * CGFloat.random(in: 0.15...0.9, using: &rng)
        let big = max(e.width, e.height)

        func blob(_ center: CGPoint, _ radius: CGFloat, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: Double) -> CIImage? {
            CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: center.x, y: center.y),
                "inputRadius0": 0,
                "inputRadius1": radius,
                "inputColor0": CIColor(red: r, green: g, blue: b, alpha: CGFloat(min(1, a))),
                "inputColor1": CIColor(red: r, green: g, blue: b, alpha: 0)
            ])?.outputImage
        }

        var out = img
        let layers: [(CGPoint, CGFloat, CGFloat, CGFloat, CGFloat, Double)] = [
            (CGPoint(x: cx, y: cy), big * CGFloat.random(in: 0.35...0.6, using: &rng), 1.0, 0.30, 0.05, strength * 0.8),
            (CGPoint(x: cx, y: cy + big * 0.12), big * CGFloat.random(in: 0.18...0.32, using: &rng), 1.0, 0.75, 0.10, strength * 0.6),
            (CGPoint(x: fromLeft ? e.minX : e.maxX, y: e.minY + e.height * CGFloat.random(in: 0...0.4, using: &rng)),
             big * 0.35, 0.9, 0.10, 0.20, strength * 0.35)
        ]
        for l in layers {
            if let b = blob(l.0, l.1, l.2, l.3, l.4, l.5) {
                out = b.cropped(to: e).applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: out])
            }
        }
        return out
    }

    private static func stamp(size: CGSize, date: Date) -> CIImage? {
        let f = DateFormatter()
        f.dateFormat = "''yy MM dd"
        let text = f.string(from: date)
        let key = "\(Int(size.width))x\(Int(size.height))|\(text)"

        stampLock.lock()
        if let c = stampCache, c.key == key { stampLock.unlock(); return c.image }
        stampLock.unlock()

        let fontSize = size.height * 0.03
        let color = UIColor(red: 1.0, green: 0.55, blue: 0.1, alpha: 0.95)
        let font = UIFont(name: "Menlo-Bold", size: fontSize)
            ?? UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
        let shadow = NSShadow()
        shadow.shadowColor = color.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = fontSize * 0.35
        shadow.shadowOffset = .zero
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .shadow: shadow]
        let str = NSAttributedString(string: text, attributes: attrs)
        let tsize = str.size()
        let margin = size.width * 0.05

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = false
        let ui = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            str.draw(at: CGPoint(x: size.width - tsize.width - margin,
                                 y: size.height - tsize.height - margin))
        }
        guard let ci = CIImage(image: ui) else { return nil }

        stampLock.lock()
        stampCache = (key, ci)
        stampLock.unlock()
        return ci
    }

    private static func border(_ img: CIImage, style: BorderStyle) -> CIImage {
        let w = img.extent.width, h = img.extent.height
        let side: CGFloat, top: CGFloat, bottom: CGFloat
        let color: CIColor
        switch style {
        case .thin:    side = w * 0.025; top = side; bottom = side; color = CIColor(red: 0.97, green: 0.96, blue: 0.93)
        case .instant: side = w * 0.05;  top = side; bottom = w * 0.19; color = CIColor(red: 0.97, green: 0.96, blue: 0.92)
        case .film:    side = w * 0.04;  top = side; bottom = side; color = CIColor(red: 0.04, green: 0.04, blue: 0.04)
        case .none:    return img
        }
        let canvas = CGRect(x: 0, y: 0, width: w + side * 2, height: h + top + bottom)
        let bg = CIImage(color: color).cropped(to: canvas)
        return img.transformed(by: CGAffineTransform(translationX: side, y: bottom)).composited(over: bg)
    }
}

/// Small deterministic RNG (SplitMix64) for repeatable light leaks.
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
