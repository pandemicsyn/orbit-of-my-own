// Run from the checkout root with swift ArtSource/PackVesta.swift.
// Export the two case sizes from the same cell used by the inspection bench.
import CoreGraphics
import Foundation
import ImageIO

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let atlas = root.appendingPathComponent("ArtSource/GeneratedSources/vesta_traffic_source.png")
guard let source = CGImageSourceCreateWithURL(atlas as CFURL, nil),
      let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil), sheet.width == 1254, sheet.height == 1254,
      let crate = sheet.cropping(to: CGRect(x: 609, y: 750, width: 645, height: 465)) else {
    fatalError("Expected the original Vesta inspection sheet")
}

func pack(_ crate: CGImage, _ id: String, width: Int, height: Int, count: Int) {
    let name = id.replacingOccurrences(of: ".", with: "_")
    let file = root.appendingPathComponent("SpaceTrader/Assets.xcassets/\(id).imageset/\(name).png")
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    let w = CGFloat(width / count)
    let h = (w * CGFloat(crate.height) / CGFloat(crate.width)).rounded()
    for column in 0..<count {
        context.draw(crate, in: CGRect(x: CGFloat(column) * w, y: ((CGFloat(height) - h) / 2).rounded(), width: w, height: h))
    }
    let writer = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(writer))
}

pack(crate, "commodity.bearings.icon", width: 32, height: 32, count: 1)
pack(crate, "port.dock.bearings", width: 720, height: 274, count: 2)

let caseFile = root.appendingPathComponent("ArtSource/GeneratedSources/charter_cargo_source.png")
guard let raw = CGImageSourceCreateWithURL(caseFile as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(raw, 0, nil), image.width == 1254, image.height == 1254,
      let insulated = image.cropping(to: CGRect(x: 0, y: 277, width: 1254, height: 760)) else {
    fatalError("Expected the sealed exchange case")
}
pack(insulated, "commodity.charter.icon", width: 32, height: 32, count: 1)
pack(insulated, "port.dock.charter", width: 720, height: 274, count: 2)
