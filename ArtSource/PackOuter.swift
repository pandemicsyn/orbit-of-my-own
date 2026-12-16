// Run with swift ArtSource/PackOuter.swift from the project root.
// The game reads prepacked textures. The full-size drawings stay outside the bundle.
import CoreGraphics
import Foundation
import ImageIO

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let atlas = root.appendingPathComponent("SpaceTrader/Assets.xcassets")
let drawings = root.appendingPathComponent("ArtSource/GeneratedSources")

func read(_ file: URL) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fatalError("Missing drawing \(file.lastPathComponent)")
    }
    return image
}

func export(_ name: String, source: URL? = nil, image: CGImage? = nil,
            width: Int, height: Int, fill: Bool = false, padding: CGFloat = 0) throws {
    let folder = atlas.appendingPathComponent("\(name).imageset")
    let file = name.replacingOccurrences(of: ".", with: "_").replacingOccurrences(of: "-", with: "_") + ".png"
    let target = folder.appendingPathComponent(file)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if let source {
        let drawing = read(source)
        precondition(drawing.width == width && drawing.height == height)
        try Data(contentsOf: source).write(to: target, options: .atomic)
    } else if let image {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale = min((CGFloat(width) - 2 * padding) / CGFloat(image.width),
                        (CGFloat(height) - 2 * padding) / CGFloat(image.height))
        let w = fill ? CGFloat(width) : (scale * CGFloat(image.width)).rounded()
        let h = fill ? CGFloat(height) : (scale * CGFloat(image.height)).rounded()
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: ((CGFloat(width) - w) / 2).rounded(),
                                       y: ((CGFloat(height) - h) / 2).rounded(), width: w, height: h))
        let destination = CGImageDestinationCreateWithURL(target as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
    }
    let manifest = """
    {
      "images": [
        { "filename": "\(file)", "idiom": "universal", "scale": "1x" }
      ],
      "info": { "author": "xcode", "version": 1 }
    }

    """
    try manifest.write(to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
    print(name, "\(width) × \(height)")
}

for (region, yard) in [("titan", "stillwater"), ("neptune", "far-sound")] {
    func drawing(_ layer: String) -> URL { drawings.appendingPathComponent("\(region)_\(layer)_source.png") }
    let prefix = "port.\(region).\(yard)."
    try export(prefix + "apron", source: drawing("apron"), width: 1942, height: 809)
    try export(prefix + "wings", source: drawing("wings"), width: 1774, height: 887)
    let crop = region == "titan" ? CGRect(x: 174, y: 186, width: 1712, height: 388)
                                 : CGRect(x: 110, y: 245, width: 1848, height: 330)
    let moving = read(drawing("traffic")).cropping(to: crop)!
    try export(prefix + "traffic", image: moving, width: Int(crop.width / 2), height: Int(crop.height / 2))
    let window = read(drawing("apron")).cropping(to: CGRect(x: 259, y: 4, width: 1424, height: 801))!
    try export(prefix + "background", image: window, width: 1536, height: 864)
    try export("character.\(region).trade-authority", image: read(drawing("portrait")), width: 256, height: 256)
}

// One retail symbol and a full dock pallet, kept in the load rig's aspect.
let cargo = read(drawings.appendingPathComponent("outer_cargo_source.png"))
let pallets = read(drawings.appendingPathComponent("outer_pallets_source.png"))
let frames = [(71, 313), (410, 316), (753, 313), (1091, 324)]
for (index, key) in ["methane", "helium", "film", "pumps"].enumerated() {
    let x = (index % 2) * 627, y = (index / 2) * 627
    let cell = cargo.cropping(to: CGRect(x: x, y: y, width: 627, height: 627))!
    try export("commodity.\(key).icon", image: cell, width: 128, height: 128)
    // Keep each foot within the three-point overlap on a 39-point stack.
    let (yOrigin, height) = frames[index]
    let rack = pallets.cropping(to: CGRect(x: 43, y: yOrigin, width: 1000, height: height))!
    try export("port.dock.\(key)", image: rack, width: 720, height: 274, fill: true)
}

// Match the original cells sampled at full resolution in BridgeScene.
let worlds = read(atlas.appendingPathComponent("deck.worlds.imageset/deck_worlds.png"))
for (body, crop) in [("saturn", CGRect(x: 396, y: 832, width: 448, height: 410)),
                     ("neptune", CGRect(x: 845, y: 844, width: 375, height: 375))] {
    try export("body.\(body).surface", image: worlds.cropping(to: crop)!, width: 96, height: 96, padding: 2)
}
