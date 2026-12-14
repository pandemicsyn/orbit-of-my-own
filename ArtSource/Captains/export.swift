#!/usr/bin/env swift
// Run from the project root. The originals stay intact. Trim the seams
// between paintings and package the selected tiles for the asset catalog.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ExportError: Error { case badSheet(String), writeFailed(URL) }
let files = FileManager.default
let root = URL(fileURLWithPath: files.currentDirectoryPath)
let catalog = root.appendingPathComponent("SpaceTrader/Assets.xcassets")

func sheet(_ name: String, width: Int = 1_536, height: Int = 1_024) throws -> CGImage {
    let source = root.appendingPathComponent("ArtSource/Captains/\(name).png")
    guard let data = CGImageSourceCreateWithURL(source as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(data, 0, nil),
          image.width == width, image.height == height else { throw ExportError.badSheet(name) }
    return image
}

func export(_ image: CGImage, key: String, tile: CGRect, width: Int, height: Int, alpha: Bool = false) throws {
    let folder = catalog.appendingPathComponent(key + ".imageset")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(key + ".png")
    let alphaInfo: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    guard let crop = image.cropping(to: tile),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: alphaInfo.rawValue) else { throw ExportError.badSheet(key) }
    context.interpolationQuality = .high
    context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let result = context.makeImage(), let dest = CGImageDestinationCreateWithURL(
        file as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw ExportError.writeFailed(file) }
    CGImageDestinationAddImage(dest, result, nil)
    guard CGImageDestinationFinalize(dest) else { throw ExportError.writeFailed(file) }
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

for (name, prefix, indices) in [("men", "m", [0, 3, 1, 4, 2]), ("women", "f", [0, 2, 4, 1, 3])] {
    let image = try sheet(name)
    for (position, index) in indices.enumerated() {
        let tile = CGRect(x: (index % 3) * 512 + 2, y: (index / 3) * 512 + 2, width: 508, height: 508)
        try export(image, key: "character.captain.\(prefix)\(position + 1)", tile: tile, width: 256, height: 256)
    }
}

let keepsakes = try sheet("keepsakes")
for (index, name) in ["beltrat", "courier", "dockworker", "corporate", "offwatch", "ownname"].enumerated() {
    let tile = CGRect(x: (index % 2) * 768 + 6, y: (index / 2) * 341 + 5, width: 756, height: 330)
    try export(keepsakes, key: "captain.memory.\(name)", tile: tile, width: 756, height: 330)
}

let moon = try sheet("callisto", width: 1_254, height: 1_254)
try export(moon, key: "body.callisto.home", tile: CGRect(x: 53, y: 53, width: 1_148, height: 1_148),
           width: 96, height: 96, alpha: true)
