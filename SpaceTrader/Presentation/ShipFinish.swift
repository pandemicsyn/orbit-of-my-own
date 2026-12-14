import CoreImage
import GameContent
import GameCore
import SpriteKit
import SwiftUI

/// All views of a ship use the same material and mounting point. This value
/// deliberately excludes the clock, credits, name and payload, so the dock
/// never rebuilds its textures for a market tick or a cargo sale.
struct ShipFinish: Hashable {
    let asset: String
    let design: ShipDesign
    let paint: ShipLivery
    let system: ShipSystem?
    let fitting: UtilityFitting?

    init(asset: String, design: ShipDesign, ship: ShipState?, paint: ShipLivery? = nil) {
        self.asset = asset
        self.design = design
        self.paint = paint ?? ship?.livery ?? .factory
        // A separately drawn plan view has no side-on mounting point.
        self.system = asset == design.mapIcon ? nil : ship?.system
        self.fitting = asset == design.mapIcon ? nil : ship?.fitting
    }

    init(_ model: ShipHullDefinition, ship: ShipState?, paint: ShipLivery? = nil, map: Bool = false) {
        self.init(asset: map ? model.mapAsset : model.thumbnail(ship: ship),
                  design: model.design, ship: ship, paint: paint)
    }

    @MainActor var texture: SKTexture? { ShipPainter.image(self).map { SKTexture(cgImage: $0) } }
}

struct ShipPortrait: View {
    let finish: ShipFinish

    var body: some View {
        let image = ShipPainter.image(finish).map {
            Image(decorative: $0, scale: 1, orientation: .up)
        } ?? Image(finish.asset)
        image.resizable().interpolation(.high).scaledToFit().accessibilityHidden(true)
    }
}

extension ShipLivery {
    fileprivate var pigment: SIMD3<Float> {
        let rgb: SIMD3<Float> = switch self {
        case .factory: [151, 163, 177]
        case .ember: [235, 68, 45]
        case .lagoon: [29, 187, 159]
        case .solar: [255, 178, 27]
        case .indigo: [66, 119, 247]
        case .orchid: [184, 93, 219]
        case .glacier: [202, 230, 237]
        case .graphite: [60, 69, 83]
        }
        return rgb / 255
    }

    var swatch: Color {
        let p = pigment
        return Color(red: Double(p.x), green: Double(p.y), blue: Double(p.z))
    }
}

@MainActor
enum ShipPainter {
    // Keep the complete value as the key. A future design field then
    // participates in caching automatically, without formatting coordinates.
    private final class Key: NSObject {
        let finish: ShipFinish
        init(_ finish: ShipFinish) { self.finish = finish }
        override var hash: Int { finish.hashValue }
        override func isEqual(_ other: Any?) -> Bool { finish == (other as? Key)?.finish }
    }

    private static let cache: NSCache<Key, CGImage> = {
        let cache = NSCache<Key, CGImage>()
        cache.totalCostLimit = 64 * 1_024 * 1_024
        return cache
    }()
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private static let dimension = 24

    private static func source(_ name: String) -> CGImage? {
        #if os(macOS)
        NSImage(named: name)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        UIImage(named: name)?.cgImage
        #endif
    }

    /// Factory ships use the original texture directly. Repaint only when
    /// the chosen finish changes, never inside the SpriteKit render loop.
    static func image(_ finish: ShipFinish) -> CGImage? {
        guard finish.paint != .factory || finish.system != nil || finish.fitting != nil else { return nil }
        let mount = finish.system.map { finish.design.placement(for: $0) }
        let key = Key(finish)
        if let cached = cache.object(forKey: key) { return cached }
        guard let original = source(finish.asset) else { return nil }
        var output = original
        if finish.paint != .factory {
            let input = CIImage(cgImage: original, options: [.colorSpace: NSNull()])
            var grade = input.applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": dimension,
                "inputCubeData": colorTable(for: finish.paint, plating: finish.design.plating)
            ])
            if finish.design.rig == .packetHatch {
                // Exposed outriggers are bare metal below the chassis.
                let lower = CGRect(x: 0, y: 0, width: input.extent.width, height: input.extent.height * 0.214)
                grade = input.cropped(to: lower).composited(over: grade)
            }
            output = context.createCGImage(grade, from: input.extent, format: .RGBA8, colorSpace: space) ?? original
        }
        if let part = finish.system, let mount, let module = source(part.asset) {
            output = mounted(module, on: output, at: mount)
        }
        if let fitting = finish.fitting, let module = source(fitting.rawValue) {
            output = mounted(module, on: output, at: finish.design.utilityMount)
        }
        cache.setObject(output, forKey: key, cost: output.height * output.bytesPerRow)
        return output
    }

    private static func mounted(_ module: CGImage, on hull: CGImage, at mount: ShipDesign.Mount) -> CGImage {
        guard let canvas = CGContext(data: nil, width: hull.width, height: hull.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return hull }
        let w = CGFloat(hull.width), h = CGFloat(hull.height)
        let width = w * mount.width, height = width * CGFloat(module.height) / CGFloat(module.width)
        canvas.draw(hull, in: CGRect(x: 0, y: 0, width: w, height: h))
        canvas.interpolationQuality = .high
        canvas.setShadow(offset: CGSize(width: width * 0.015, height: -width * 0.04),
                         blur: width * 0.035, color: CGColor(gray: 0, alpha: 0.85))
        canvas.draw(module, in: CGRect(x: w * mount.x - width / 2, y: h * (1 - mount.y) - height / 2,
                                       width: width, height: height))
        return canvas.makeImage() ?? hull
    }

    /// Classify the factory pigments in sRGB. The 3D lookup is interpolated
    /// by Core Image. Preserve the source highlights, recesses, windows and
    /// running lights instead of tinting the entire silhouette.
    private static func colorTable(for paint: ShipLivery, plating: ShipDesign.Plating) -> Data {
        var values: [SIMD4<Float>] = []
        values.reserveCapacity(dimension * dimension * dimension)
        let pigment = paint.pigment
        for b in 0..<dimension {
            for g in 0..<dimension {
                for r in 0..<dimension {
                    let rgb = SIMD3<Float>(Float(r), Float(g), Float(b)) / Float(dimension - 1)
                    let color = shade(rgb, pigment, plating)
                    values.append(SIMD4<Float>(color.x, color.y, color.z, 1))
                }
            }
        }
        return values.withUnsafeBytes { Data($0) }
    }

    private static func shade(_ rgb: SIMD3<Float>, _ pigment: SIMD3<Float>, _ material: ShipDesign.Plating) -> SIMD3<Float> {
        func ramp(_ n: Float, _ lo: Float, _ hi: Float) -> Float { min(1, max(0, (n - lo) / (hi - lo))) }
        let r = rgb.x, g = rgb.y, b = rgb.z
        let light = 0.26 * r + 0.6 * g + 0.14 * b
        let neutral = 1 - ramp(max(r, g, b) - min(r, g, b), 0.12, 0.29)
        let steel = neutral * ramp(light, 0.1, 0.25) * (1 - ramp(light, 0.48, 0.70))
        let enamel = neutral * ramp(light, 0.42, 0.62)
        let strength: Float
        let reference: Float
        switch material {
        case .alloy:
            strength = max(steel * ramp(b - r, -0.04, 0.045), 0.12 * enamel)
            reference = 0.42
        case .cobalt:
            strength = max(steel * 0.25, ramp(b - r, 0.07, 0.19) * ramp(b - g, 0.035, 0.13))
            reference = 0.42
        case .ceramic:
            strength = max(enamel, ramp(r - g, 0.15, 0.38) * (1 - ramp(g, 0.34, 0.46)))
            reference = 0.72
        case .enamel:
            let teal = ramp(g - r, 0.02, 0.15) * (1 - ramp(abs(g - b), 0.09, 0.2))
            strength = max(0.60 * enamel, teal) * (1 - ramp(g - r, 0.38, 0.65))
            reference = 0.68
        case .industrial:
            let oxide = ramp(r - b, 0.13, 0.31) * ramp(g, 0.19, 0.33)
            strength = max(0.13 * steel, oxide)
            reference = 0.57
        }
        let mask = strength * ramp(light, 0.09, 0.19) * (1 - ramp(light, 0.82, 0.98))
        let highlights = ramp(light, reference, 1)
        let shaded = pigment * min(1, light / reference)
        let finish = shaded + (SIMD3<Float>(repeating: 1) - shaded) * highlights
        return rgb + (finish - rgb) * (0.92 * mask)
    }
}
