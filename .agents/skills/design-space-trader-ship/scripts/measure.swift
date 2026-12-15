#!/usr/bin/env swift
// Report attachment points in the fixed frame. Read-only, macOS with Swift.
import CoreGraphics
import Foundation
import ImageIO

let usage = """
swift measure.swift ship.png key x1 y1 [x2 y2 ...]
Use the fully framed, transparent stock PNG. Mark each load-bearing
root from the top left, using the part key in fixtures.mjs. For a
hatch or fuel socket, supply just one point and use hatch or socket.
"""

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--help"] { print(usage); exit(0) }
guard args.count >= 4, args.count.isMultiple(of: 2), !args[1].isEmpty,
      args[1].allSatisfy(\.isLetter) else { fail(usage) }
let single = ["hatch", "socket"].contains(args[1])
let coordinates = args.dropFirst(2).compactMap { Int($0) }
guard coordinates.count == args.count - 2, !single || coordinates.count == 2 else { fail(usage) }

let path = URL(fileURLWithPath: args[0])
guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("Cannot read \(path.path)") }
guard image.alphaInfo != .none && image.alphaInfo != .noneSkipFirst && image.alphaInfo != .noneSkipLast
else { fail("Choose the transparent sprite, including its margins.") }

let w = image.width, h = image.height
let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format),
      let buffer = context.data else { fail("Cannot inspect the sprite.") }
context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
let alpha = buffer.assumingMemoryBound(to: UInt8.self)
var points: [String] = []
for i in stride(from: 0, to: coordinates.count, by: 2) {
    let x = coordinates[i], y = coordinates[i+1]
    guard x >= 4, y >= 4, x < w - 4, y < h - 4 else { fail("Point exceeds the \(w) × \(h) frame.") }
    for row in (y-4)...(y+4) {
        for col in (x-4)...(x+4) where alpha[(row * w + col) * 4 + 3] < 235 {
            fail("Open space at (\(col), \(row)) near (\(x), \(y)). Check the fixed structure.")
        }
    }
    points.append("[\(x),\(y)]")
}
let value = single ? points[0] : "[" + points.joined(separator: ",") + "]"
print("\(args[1]):\(value),")
