#!/usr/bin/env swift

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct PortraitJob {
    let source: String
    let destination: String
}

let jobs = [
    PortraitJob(
        source: "ArtSource/Authorities/character_mars_trade_authority_source.png",
        destination: "SpaceTrader/Assets.xcassets/character.mars.trade-authority.imageset/character_mars_trade_authority.png"
    ),
    PortraitJob(
        source: "ArtSource/Authorities/character_earth_luna_trade_authority_source.png",
        destination: "SpaceTrader/Assets.xcassets/character.earth-luna.trade-authority.imageset/character_earth_luna_trade_authority.png"
    ),
    PortraitJob(
        source: "ArtSource/Authorities/character_mercury_trade_authority_source.png",
        destination: "SpaceTrader/Assets.xcassets/character.mercury.trade-authority.imageset/character_mercury_trade_authority.png"
    ),
    PortraitJob(
        source: "ArtSource/Authorities/character_venus_trade_authority_source.png",
        destination: "SpaceTrader/Assets.xcassets/character.venus.trade-authority.imageset/character_venus_trade_authority.png"
    ),
    PortraitJob(
        source: "ArtSource/Authorities/character_callisto_trade_authority_source.png",
        destination: "SpaceTrader/Assets.xcassets/character.callisto.trade-authority.imageset/character_callisto_trade_authority.png"
    ),
]

enum ProcessingError: Error {
    case unreadable(String)
    case context(String)
    case output(String)
}

func scaled(_ source: CGImage, side: Int) throws -> CGImage {
    guard let context = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: side * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw ProcessingError.context("Could not create portrait canvas")
    }
    context.interpolationQuality = .none
    context.setShouldAntialias(false)
    context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
    guard let result = context.makeImage() else {
        throw ProcessingError.context("Could not create scaled portrait")
    }
    return result
}

func writePNG(_ image: CGImage, to path: String) throws {
    guard let destination = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: path) as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw ProcessingError.output(path)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw ProcessingError.output(path)
    }
}

for job in jobs {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: job.source) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ProcessingError.unreadable(job.source)
    }
    try writePNG(try scaled(image, side: 256), to: job.destination)
    print("Wrote 256x256 portrait: \(job.destination)")
}
