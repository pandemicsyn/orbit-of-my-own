#!/usr/bin/env swift

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct AssetJob {
    let source: String
    let destination: String
    let width: Int
    let height: Int
    let removeGreen: Bool
}

enum ProcessingError: Error {
    case unreadable(String)
    case context(String)
    case output(String)
}

let jobs = [
    AssetJob(
        source: "ArtSource/NewDestinations/port_mercury_helios_background_source.png",
        destination: "SpaceTrader/Assets.xcassets/port.mercury.helios.background.imageset/port_mercury_helios_background.png",
        width: 1536,
        height: 864,
        removeGreen: false
    ),
    AssetJob(
        source: "ArtSource/NewDestinations/port_venus_aerostat_background_source.png",
        destination: "SpaceTrader/Assets.xcassets/port.venus.aerostat.background.imageset/port_venus_aerostat_background.png",
        width: 1536,
        height: 864,
        removeGreen: false
    ),
    AssetJob(
        source: "ArtSource/NewDestinations/port_callisto_freeport_background_source.png",
        destination: "SpaceTrader/Assets.xcassets/port.callisto.freeport.background.imageset/port_callisto_freeport_background.png",
        width: 1536,
        height: 864,
        removeGreen: false
    ),
    AssetJob(
        source: "ArtSource/NewDestinations/body_mercury_surface_chroma.png",
        destination: "SpaceTrader/Assets.xcassets/body.mercury.surface.imageset/body_mercury_surface.png",
        width: 64,
        height: 64,
        removeGreen: true
    ),
    AssetJob(
        source: "ArtSource/NewDestinations/body_venus_surface_chroma.png",
        destination: "SpaceTrader/Assets.xcassets/body.venus.surface.imageset/body_venus_surface.png",
        width: 64,
        height: 64,
        removeGreen: true
    ),
    AssetJob(
        source: "ArtSource/NewDestinations/body_jupiter_surface_chroma.png",
        destination: "SpaceTrader/Assets.xcassets/body.jupiter.surface.imageset/body_jupiter_surface.png",
        width: 96,
        height: 96,
        removeGreen: true
    ),
]

func decodedRGBA(_ image: CGImage) throws -> (pixels: [UInt8], width: Int, height: Int) {
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw ProcessingError.context("Could not decode source image")
    }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return (pixels, width, height)
}

func removingGreenKey(_ input: [UInt8]) -> [UInt8] {
    var output = input

    for index in stride(from: 0, to: output.count, by: 4) {
        var red = Double(output[index])
        var green = Double(output[index + 1])
        var blue = Double(output[index + 2])
        let strongestNonGreen = max(red, blue)
        let isKeyOrFringe = green > 48 && green > strongestNonGreen + 8
        let alphaFraction = isKeyOrFringe ? 0.0 : 1.0

        if isKeyOrFringe {
            red = 0
            green = 0
            blue = 0
        }
        output[index] = UInt8(max(0, min(255, red.rounded())))
        output[index + 1] = UInt8(max(0, min(255, green.rounded())))
        output[index + 2] = UInt8(max(0, min(255, blue.rounded())))
        output[index + 3] = UInt8(max(0, min(255, (255 * alphaFraction).rounded())))
    }
    return output
}

func image(from pixels: inout [UInt8], width: Int, height: Int) throws -> CGImage {
    guard let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let image = context.makeImage() else {
        throw ProcessingError.context("Could not create processed image")
    }
    return image
}

func scaled(_ source: CGImage, width: Int, height: Int) throws -> CGImage {
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw ProcessingError.context("Could not create destination canvas")
    }
    context.interpolationQuality = .none
    context.setShouldAntialias(false)
    context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let result = context.makeImage() else {
        throw ProcessingError.context("Could not create scaled image")
    }
    return result
}

func writePNG(_ image: CGImage, to path: String) throws {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let destination = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
        throw ProcessingError.output(path)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw ProcessingError.output(path)
    }
}

for job in jobs {
    let sourceURL = URL(fileURLWithPath: job.source) as CFURL
    guard let source = CGImageSourceCreateWithURL(sourceURL, nil),
          let sourceImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ProcessingError.unreadable(job.source)
    }

    let processed: CGImage
    if job.removeGreen {
        let decoded = try decodedRGBA(sourceImage)
        var keyedPixels = removingGreenKey(decoded.pixels)
        processed = try image(from: &keyedPixels, width: decoded.width, height: decoded.height)
    } else {
        processed = sourceImage
    }

    try writePNG(try scaled(processed, width: job.width, height: job.height), to: job.destination)
    guard let outputSource = CGImageSourceCreateWithURL(URL(fileURLWithPath: job.destination) as CFURL, nil),
          let outputImage = CGImageSourceCreateImageAtIndex(outputSource, 0, nil) else {
        throw ProcessingError.unreadable(job.destination)
    }
    let output = try decodedRGBA(outputImage)
    let alphas = stride(from: 3, to: output.pixels.count, by: 4).map { output.pixels[$0] }
    let transparentPixels = alphas.filter { $0 == 0 }.count
    let opaquePixels = alphas.filter { $0 == 255 }.count
    let cornerIndices = [
        3,
        (job.width - 1) * 4 + 3,
        (job.height - 1) * job.width * 4 + 3,
        ((job.height * job.width) - 1) * 4 + 3,
    ]
    let corners = cornerIndices.map { output.pixels[$0] }

    let transparentPercent = Double(transparentPixels) / Double(alphas.count) * 100
    print(
        "Validated \(job.destination): \(job.width)x\(job.height), " +
        "transparent=\(String(format: "%.1f", transparentPercent))%, " +
        "opaque=\(opaquePixels), corners=\(corners)"
    )
    if job.removeGreen {
        guard transparentPixels > 0, opaquePixels > 0, corners.allSatisfy({ $0 == 0 }) else {
            throw ProcessingError.output("Alpha validation failed for \(job.destination)")
        }
    }
}
