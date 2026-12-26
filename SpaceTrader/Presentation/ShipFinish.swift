import CoreImage
import GameContent
import GameCore
import ImageIO
import SpriteKit
import SwiftUI

/// All views of a ship use the same material and mounting point. This value
/// deliberately excludes the clock, credits, name and payload, so the dock
/// never rebuilds its textures for a market tick or a cargo sale.
struct ShipFinish: Hashable {
    let asset: String
    let design: ShipDesign
    let edition: FactoryEdition?
    let paint: ShipLivery
    let system: ShipSystem?
    let fitting: UtilityFitting?
    let cutaway: Bool

    init(asset: String, design: ShipDesign, ship: ShipState?, paint: ShipLivery? = nil, cutaway: Bool = false,
         previewEdition: FactoryEdition? = nil) {
        self.edition = previewEdition ?? ship?.record.edition
        self.asset = asset
        self.cutaway = cutaway && asset != design.mapIcon
        self.design = design
        self.paint = paint ?? ship?.livery ?? .factory
        // A separately drawn plan view has no side-on mounting point.
        self.system = asset == design.mapIcon ? nil : ship?.system
        self.fitting = asset == design.mapIcon ? nil : ship?.fitting
    }

    init(_ model: ShipHullDefinition, ship: ShipState?, paint: ShipLivery? = nil, map: Bool = false, cutaway: Bool = false,
         previewEdition: FactoryEdition? = nil) {
        self.init(asset: (map ? model.design.mapIcon : nil) ?? model.thumbnail(ship: ship),
                  design: model.design, ship: ship, paint: paint ?? ship?.livery ?? model.factoryPaint, cutaway: cutaway,
                  previewEdition: previewEdition)
    }

    @MainActor func texture(maxWidth: Int? = nil) -> SKTexture? {
        ShipPainter.image(self, maxWidth: maxWidth).map { SKTexture(cgImage: $0) }
    }
}

struct ShipPortrait: View {
    let finish: ShipFinish
    var maxWidth: Int?
    var interpolation: Image.Interpolation = .high

    var body: some View {
        let image = ShipPainter.image(finish, maxWidth: maxWidth).map {
            Image(decorative: $0, scale: 1, orientation: .up)
        } ?? Image(finish.asset)
        image.resizable().interpolation(interpolation).scaledToFit().accessibilityHidden(true)
    }
}

/// Attach directly to the scaled portrait, before padding or a fixed frame.
struct HardpointGuide: View {
    let site: ShipDesign.Hardpoint
    let plan: ShipDesign.Plan
    let color: Color

    var body: some View {
        Canvas { context, size in
            let radius = min(10, max(5, size.width / 50))
            for root in site.roots {
                let center = CGPoint(x: root.x / plan.width * size.width, y: root.y / plan.height * size.height)
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
                let path = Path(ellipseIn: rect)
                context.stroke(path, with: .color(.black.opacity(0.85)), lineWidth: 4)
                context.stroke(path, with: .color(color), lineWidth: 1.8)
                context.fill(Path(ellipseIn: CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)),
                             with: .color(color))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
        let width: Int?
        init(_ finish: ShipFinish, _ width: Int?) {
            self.finish = finish
            self.width = width
        }
        override var hash: Int {
            var hash = Hasher()
            hash.combine(finish.asset)
            hash.combine(finish.system)
            hash.combine(finish.fitting)
            hash.combine(finish.paint)
            hash.combine(finish.edition)
            hash.combine(finish.cutaway)
            hash.combine(width)
            return hash.finalize()
        }
        override func isEqual(_ other: Any?) -> Bool {
            guard let other = other as? Key else { return false }
            return width == other.width && finish == other.finish
        }
    }

    // NSCache may discard even a newly inserted frame under pressure. An
    // adjacent view can reuse the live image without extending its lifetime.
    private static var lastKey: Key?
    private static weak var lastFrame: CGImage?
    private static let cache: NSCache<Key, CGImage> = {
        let cache = NSCache<Key, CGImage>()
        cache.totalCostLimit = 64 * 1_024 * 1_024
        return cache
    }()
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private static let dimension = 24

    // Nine builds of the same hull share one paint table.
    private struct Pigment: Hashable {
        let paint: ShipLivery
        let plating: ShipDesign.Plating
    }
    private static var tables: [Pigment: Data] = [:]

    static func source(_ name: String) -> CGImage? {
        NSImage(named: name)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func plate(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The common stock path uses the named texture directly. A requested
    /// miniature is assembled at its display resolution so a comparison
    /// sheet needn't cache nine full-size ships.
    static func image(_ finish: ShipFinish, maxWidth: Int? = nil) -> CGImage? {
        let plan = finish.design.plan
        let system = finish.system.flatMap { plan?.systems[$0]?.layer }
        let utility = finish.fitting.flatMap { plan?.utilities[$0]?.layer }
        let deck = finish.cutaway ? plan?.deck : nil
        let layers = [system, utility].compactMap { $0 }
        let plates = finish.design.plates
        guard finish.edition != nil || plates != nil || finish.paint != .factory || !layers.isEmpty || deck != nil || maxWidth != nil else { return nil }
        let key = Key(finish, maxWidth)
        if let lastFrame, lastKey?.isEqual(key) == true { return lastFrame }
        if let cached = cache.object(forKey: key) {
            lastKey = key
            lastFrame = cached
            return cached
        }
        guard let base = plates.map({ plate($0.stock) }) ?? source(finish.asset) else { return nil }
        let sheet: CGImage? = layers.isEmpty && deck == nil ? nil :
            (plates.map { plate($0.sheet) } ?? plan.flatMap { source($0.sheet) })
        let width = min(base.width, max(1, maxWidth ?? base.width))
        let height = Int((Double(base.height * width) / Double(base.width)).rounded())
        var result = base
        if width != base.width || !layers.isEmpty {
            result = assemble(base, size: (width, height), sheet: sheet, layers: layers)
        }
        // Exterior plating includes newly fitted structure. Working spaces
        // are exposed after painting so the cabin lighting never changes.
        let unpainted = result
        result = painted(unpainted, finish.paint, on: finish.design.plating)
        if let edition = finish.edition {
            result = striped(result, source: unpainted, finish: finish, edition: edition)
        }
        if let deck {
            result = assemble(result, size: (width, height), sheet: sheet, layers: [deck],
                              interior: true, frame: base)
        }
        lastKey = key
        lastFrame = result
        cache.setObject(result, forKey: key, cost: result.height * result.bytesPerRow)
        return result
    }

    private static func painted(_ source: CGImage, _ paint: ShipLivery, on plating: ShipDesign.Plating) -> CGImage {
        guard paint != .factory else { return source }
        let input = CIImage(cgImage: source, options: [.colorSpace: NSNull()])
        let grade = input.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": dimension,
            "inputCubeData": colorTable(for: paint, plating: plating)
        ])
        return context.createCGImage(grade, from: input.extent, format: .RGBA8, colorSpace: space) ?? source
    }

    /// Mask two alternate paint passes into the hull. Both start from the
    /// same bare panels, so seams, glass and running lights cross the stripe.
    private static func striped(_ base: CGImage, source: CGImage, finish: ShipFinish, edition: FactoryEdition) -> CGImage {
        guard let canvas = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return base }
        let w = CGFloat(base.width), h = CGFloat(base.height)
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        canvas.draw(base, in: frame)
        canvas.setBlendMode(.copy)
        func band(_ start: CGFloat, _ end: CGFloat, _ paint: ShipLivery) {
            canvas.saveGState()
            canvas.move(to: CGPoint(x: (start - 0.075) * w, y: 0))
            canvas.addLine(to: CGPoint(x: (end - 0.075) * w, y: 0))
            canvas.addLine(to: CGPoint(x: (end + 0.075) * w, y: h))
            canvas.addLine(to: CGPoint(x: (start + 0.075) * w, y: h))
            canvas.closePath()
            canvas.clip()
            canvas.draw(painted(source, paint, on: finish.design.plating), in: frame)
            canvas.restoreGState()
        }
        let accent: ShipLivery = switch edition {
        case .slipstream: .lagoon
        case .loadstar: .solar
        case .anvil: .ember
        case .thermocline: .indigo
        }
        band(0.35, 0.418, finish.paint == accent ? .glacier : accent)
        band(0.432, 0.454, finish.paint == .graphite ? .glacier : .graphite)
        return canvas.makeImage() ?? base
    }

    private static func assemble(
        _ base: CGImage, size: (width: Int, height: Int), sheet: CGImage?,
        layers: [ShipDesign.Layer], interior: Bool = false, frame: CGImage? = nil
    ) -> CGImage {
        guard let canvas = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return base }
        let w = CGFloat((frame ?? base).width), h = CGFloat((frame ?? base).height)
        canvas.interpolationQuality = CGFloat(size.width) < w ? .high : .none
        canvas.scaleBy(x: CGFloat(size.width) / w, y: CGFloat(size.height) / h)
        canvas.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        // A structural assembly can change the silhouette. Only opening
        // the pressure wall must preserve the existing silhouette exactly.
        if interior { canvas.setBlendMode(.sourceAtop) }
        for tile in layers {
            let crop = CGRect(x: tile.left, y: tile.top, width: tile.width, height: tile.height)
            guard let part = sheet?.cropping(to: crop) else { continue }
            let destination = CGRect(x: CGFloat(tile.x), y: h - CGFloat(tile.y + tile.height),
                                     width: crop.width, height: crop.height)
            canvas.draw(part, in: destination)
        }
        return canvas.makeImage() ?? base
    }

    /// Classify the factory pigments in sRGB. The 3D lookup is interpolated
    /// by Core Image. Preserve the source highlights, recesses, windows and
    /// running lights instead of tinting the entire silhouette.
    private static func colorTable(for paint: ShipLivery, plating: ShipDesign.Plating) -> Data {
        let key = Pigment(paint: paint, plating: plating)
        if let table = tables[key] { return table }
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
        let data = values.withUnsafeBytes { Data($0) }
        tables[key] = data
        return data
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
