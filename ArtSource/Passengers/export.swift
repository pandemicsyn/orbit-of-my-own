#!/usr/bin/env swift
// Run at the repository root. Only the individual portraits go into the app.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let catalog = root.appendingPathComponent("SpaceTrader/Assets.xcassets")
// A nil cell is a retired study. The replacement has its own square source.
let sheets: [(String, Int, [String?])] = [
    ("charters", 4, [
        "jo-ibarra", nil, "tess-lin", "jules-ortiz",
        "sora-nadir", "mira-sen", "dev-park", "ari-bell"
    ]),
    ("departures", 3, [
        "ines-batra", nil, "kofi-mensah",
        nil, "ivo-novak", "emil-voss"
    ]),
    ("lale-okafor", 1, ["lale-okafor"]),
    ("rafi-haddad", 1, ["rafi-haddad"]),
    ("nell-ward", 1, ["nell-ward"])
]

for (sheet, columns, names) in sheets {
    let source = root.appendingPathComponent("ArtSource/Passengers/\(sheet).png")
    guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(input, 0, nil),
          names.count.isMultiple(of: columns),
          image.width * (names.count / columns) == image.height * columns
    else { fatalError("Check the portrait grid in \(sheet)") }

    // The first sheet has half-pixel boundaries. Inset before resampling
    // so a face never picks up the color of its neighbor.
    let cell = CGFloat(image.width) / CGFloat(columns)
    let inset: CGFloat = names.count == 1 ? 0 : 3
    for (index, name) in names.enumerated() {
        guard let name else { continue }
        let key = "character.passenger." + name
        let folder = catalog.appendingPathComponent(key + ".imageset")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(key + ".png")
        let bounds = CGRect(x: CGFloat(index % columns) * cell, y: CGFloat(index / columns) * cell,
                            width: cell, height: cell).insetBy(dx: inset, dy: inset)
        guard let tile = image.cropping(to: bounds.integral),
              let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("Cannot extract \(name)") }
        context.interpolationQuality = .high
        context.draw(tile, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        guard let portrait = context.makeImage() else { fatalError("Cannot render \(name)") }
        CGImageDestinationAddImage(output, portrait, nil)
        guard CGImageDestinationFinalize(output) else { fatalError("Cannot write \(name)") }
        let contents = """
        {
          "images" : [
            { "filename" : "\(file.lastPathComponent)", "idiom" : "universal", "scale" : "1x" }
          ],
          "info" : { "author" : "xcode", "version" : 1 }
        }

        """
        try contents.write(to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
    }
}
