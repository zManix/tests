import CoreImage
import XCTest

/// Renders every preset onto each photo in $RENDER_IN and writes JPEGs to $RENDER_OUT.
/// Uses the same CIContext setup as the app so the output matches the device.
final class RenderTests: XCTestCase {
    func testRenderAllPresets() throws {
        let env = ProcessInfo.processInfo.environment
        guard let inDir = env["RENDER_IN"], let outDir = env["RENDER_OUT"] else {
            throw XCTSkip("RENDER_IN / RENDER_OUT not set")
        }
        let fm = FileManager.default
        try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let ctx = CIContext(options: [.workingColorSpace: NSNull()])
        let date = DateComponents(calendar: .current, year: 2005, month: 8, day: 14).date!
        let photos = try fm.contentsOfDirectory(atPath: inDir).filter { $0.hasSuffix(".jpg") }.sorted()
        XCTAssertFalse(photos.isEmpty)

        for name in photos {
            let data = try Data(contentsOf: URL(fileURLWithPath: inDir).appendingPathComponent(name))
            let src = try XCTUnwrap(CIImage(data: data, options: [.applyOrientationProperty: true]))
            let base = (name as NSString).deletingPathExtension
            for p in LookPreset.all {
                let out = FilterEngine.apply(src, preset: p, adj: Adjustments(), date: date)
                let space = src.colorSpace.flatMap({ $0.model == .rgb ? $0 : nil }) ?? CGColorSpace(name: CGColorSpace.sRGB)!
                let jpeg = try XCTUnwrap(ctx.jpegRepresentation(of: out, colorSpace: space, options: [:]))
                try jpeg.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("\(base)__\(p.id).jpg"))
            }
        }
    }
}
