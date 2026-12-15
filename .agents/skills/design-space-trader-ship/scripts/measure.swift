#!/usr/bin/env swift
// Measure a bay on an untrimmed PNG. Read-only. macOS with Swift.
import CoreGraphics
import Foundation
import ImageIO

let usage = """
swift measure.swift ship.png system|drive|utility "Site name" x1 y1 x2 y2 x3 y3
Mark three corners in source pixels, in this order
  top left, top right, bottom left
The fourth corner follows the panel angle. Origin is the PNG's top left.
"""

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--help"] { print(usage); exit(0) }
guard args.count == 9, ["system", "drive", "utility"].contains(args[1]),
      !args[2].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { fail(usage) }
let coordinates = args.dropFirst(3).compactMap { Double($0) }
guard coordinates.count == 6, coordinates.allSatisfy(\.isFinite) else { fail(usage) }

let path = URL(fileURLWithPath: args[0])
guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("Cannot read \(path.path)") }
guard image.alphaInfo != .none && image.alphaInfo != .noneSkipFirst && image.alphaInfo != .noneSkipLast
else { fail("Choose the original transparent sprite, including its margins.") }

let w = image.width, h = image.height
let size = SIMD2(Double(w), Double(h))
func point(_ i: Int) -> SIMD2<Double> {
    SIMD2(coordinates[i], coordinates[i + 1])
}
let a = point(0)
let right = point(2) - a
let down = point(4) - a
func inside(_ p: SIMD2<Double>) -> Bool {
    (0..<size.x).contains(p.x) && (0..<size.y).contains(p.y)
}
guard [a, a + right, a + down, a + right + down].allSatisfy(inside) else {
    fail("A corner falls outside the \(w) × \(h) source, including the inferred lower right.")
}
guard right.x >= 1, down.y >= 1, right.x * down.y > right.y * down.x else {
    fail("The face is reversed or empty. Measure top left, top right and bottom left.")
}

let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format),
      let buffer = context.data else { fail("Cannot inspect the sprite.") }
context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
let alpha = buffer.assumingMemoryBound(to: UInt8.self)
let cols = Int(ceil(max(right.x, abs(right.y))))
let rows = Int(ceil(max(down.y, abs(down.x))))
for row in 0...rows {
    for col in 0...cols {
        let p = a + right * (Double(col) / Double(cols)) + down * (Double(row) / Double(rows))
        let x = Int(p.x), y = Int(p.y)
        if alpha[(y * w + x) * 4 + 3] < 240 {
            fail("\(args[2]) crosses transparent space at (\(x), \(y)). Move the bay onto one solid face.")
        }
    }
}

func formatNumber(_ value: Double) -> String {
    String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), value)
}
let center = (a + (right + down) / 2) / size
var terms = [String(reflecting: args[2])] + [center.x, center.y, right.x / size.x, down.y / size.y].map(formatNumber)
if right.y != 0 { terms.append("drop: " + formatNumber(right.y / size.y)) }
if down.x != 0 { terms.append("lean: " + formatNumber(down.x / size.x)) }
print("\(args[1])Mount: .init(\(terms.joined(separator: ", "))),")
