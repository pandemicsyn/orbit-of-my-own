#!/usr/bin/env swift
// Run at the repository root. Only the individual portraits go into the app.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let catalog = root.appendingPathComponent("SpaceTrader/Assets.xcassets")
// Each sheet is 2 × 2: top left, top right, bottom left, bottom right.
let sheets: [(String, [String])] = [
    ("dispatches", ["dad", "kit", "rue", "ren"]),
    ("watch", ["tamsin", "del", "ada", "luz"]),
    ("yards", ["kite", "meridian", "caldera", "pelagic"])
]
let columns = 2
let side = 256

for (sheet, names) in sheets {
    let source = root.appendingPathComponent("ArtSource/Contacts/\(sheet).png")
    guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(input, 0, nil),
          names.count == columns * columns,
          image.width == image.height,
          image.width.isMultiple(of: columns)
    else { fatalError("Check the 2 × 2 portrait grid in \(sheet)") }

    // The seams fall exactly on the midlines with a one-pixel blend on
    // either side. Inset before resampling so no face picks up its neighbor.
    let cell = image.width / columns
    let inset = 3
    for (index, name) in names.enumerated() {
        let key = "character.contact." + name
        let folder = catalog.appendingPathComponent(key + ".imageset")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(key + ".png")
        let bounds = CGRect(x: index % columns * cell + inset, y: index / columns * cell + inset,
                            width: cell - 2 * inset, height: cell - 2 * inset)
        guard let tile = image.cropping(to: bounds),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("Cannot extract \(name)") }
        context.interpolationQuality = .high
        context.draw(tile, in: CGRect(x: 0, y: 0, width: side, height: side))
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
        print(key)
    }
}
